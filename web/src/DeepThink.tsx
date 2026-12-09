// Deep think: one conversation about a project, a task, a stuck task or the day, with the plan it
// builds beside it. A drawer on the right of a wide window; full screen with a Conversation and Plan
// switch below 900 px. docs/deep-think-ui.md is the shared design.
import React, { useEffect, useLayoutEffect, useRef, useState } from "react";
import {
  ArrowUp,
  Check,
  Copy,
  Flag,
  LoaderCircle,
  Mic,
  Signpost,
  Square,
  Target,
  Undo2,
  X,
} from "lucide-react";
import { agentAvailability } from "./AgentPanel";
import {
  api,
  spaceNames,
  type APIError,
  type Project,
  type Space,
} from "./api";
import {
  addCount,
  applyBody,
  draftKey,
  effortLabel,
  included,
  isEdited,
  isThinking,
  keepEdits,
  keptEdits,
  latestAsk,
  planSections,
  STAGES,
  startBody,
  startingEdits,
  trackConversation,
  type Conversation,
  type ItemEdits,
  type Message,
  type PlanDraft,
  type PlanItem,
  type ThinkTarget,
} from "./deepThinkApi";
import * as S from "./store";
import { recordingName, recordingType, voiceError } from "./voice";

const NOT_SET_UP = "Deep think needs the assistant set up on the server.";

/** A goal that already has an open final task keeps it. */
function hasOpenFinal(projectId: string | null) {
  if (!projectId) return false;
  const { projects, tasks } = S.getState();
  const final = projects.find((p) => p.id === projectId)?.final_task_id;
  return !!final && tasks.some((t) => t.id === final && !t.completed);
}

export function DeepThink({
  target,
  name,
  space,
  full,
  close,
  notify,
  openProject,
}: {
  target: ThinkTarget;
  /** The project, task or check-in, shown until the conversation has its own title. */
  name: string;
  space: Space | null;
  /** Full screen with the Conversation and Plan switch: under 900 px, and on phones. */
  full: boolean;
  close: () => void;
  notify: (text: string) => void;
  openProject: (id: string) => void;
}) {
  const [conv, setConv] = useState<Conversation | null>(null);
  const [setUp, setSetUp] = useState<boolean | null>(null);
  const [error, setError] = useState("");
  const [draft, setDraft] = useState<PlanDraft | null>(null);
  const [edits, setEdits] = useState<ItemEdits>({});
  const [tab, setTab] = useState<"conversation" | "plan">("conversation");
  const [planDot, setPlanDot] = useState(false);
  const [applying, setApplying] = useState(false);
  const [applied, setApplied] = useState<string | null>(null);
  const seenDraft = useRef("");
  const panel = useRef<HTMLDivElement>(null);

  // Open or resume the conversation for this target.
  useEffect(() => {
    let alive = true;
    agentAvailability()
      .then(async ({ available }) => {
        if (!alive) return;
        setSetUp(available);
        if (!available) return;
        const c = await api<Conversation>(
          "/conversations",
          "POST",
          startBody(target),
        );
        if (alive) {
          setConv(c);
          trackConversation(c);
        }
      })
      .catch((e) => {
        if (!alive) return;
        // 503: the assistant is not set up. A server from before conversations has no route for them.
        if ([404, 405, 503].includes((e as APIError).status)) setSetUp(false);
        else setError((e as Error).message);
      });
    return () => {
      alive = false;
    };
  }, [target.kind, target.project_id, target.task_id]);

  // While the assistant works, ask about once a second: the next ask only after an answer, so answers
  // never arrive out of order. Not while a message is still being sent, whose answer says thinking.
  const [sending, setSending] = useState(false);
  const thinking = isThinking(conv);
  useEffect(() => {
    if (!thinking || sending || !conv) return;
    let alive = true;
    let failures = 0;
    let timer: ReturnType<typeof setTimeout>;
    const poll = async () => {
      try {
        const next = await api<Conversation>(`/conversations/${conv.id}`);
        if (!alive) return;
        failures = 0;
        setError("");
        setConv(next);
        if (next.status !== "thinking") {
          trackConversation(next);
          // A direct change shows in the lists at once.
          if (next.messages.some((m) => m.changes?.length)) S.refreshSoon();
          return;
        }
      } catch (e) {
        if (!alive) return;
        // Gone, or a few failures in a row: stop asking and say why.
        if ((e as APIError).status === 404 || ++failures >= 5) {
          setError((e as Error).message);
          return;
        }
      }
      timer = setTimeout(poll, 1000);
    };
    timer = setTimeout(poll, 1000);
    return () => {
      alive = false;
      clearTimeout(timer);
    };
  }, [thinking, sending, conv?.id]);

  // The Plan column follows the draft the conversation keeps up to date. Edits made here are kept per
  // draft, so closing and reopening the drawer keeps them.
  useEffect(() => {
    if (!conv?.draft_id) return;
    api<PlanDraft>(`/plans/${conv.draft_id}`).then(
      (next) => {
        setDraft(next);
        setEdits((current) => {
          const base =
            draftIdRef.current === next.id
              ? current
              : (keptEdits(next.id) ??
                startingEdits(next, hasOpenFinal(next.project_id)));
          draftIdRef.current = next.id;
          // Edits to items that are gone no longer matter.
          return Object.fromEntries(
            Object.entries(base).filter(([id]) =>
              next.items.some((i) => i.id === id),
            ),
          );
        });
      },
      (e) => setError((e as Error).message),
    );
  }, [conv?.draft_id, conv?.updated_at]);
  const draftIdRef = useRef<string | null>(null);
  useEffect(() => {
    if (draft) keepEdits(draft.id, edits);
  }, [draft?.id, edits]);
  useEffect(() => {
    const key = draftKey(draft);
    if (key && key !== seenDraft.current && seenDraft.current && tab !== "plan")
      setPlanDot(true);
    seenDraft.current = key;
  }, [draft, tab]);

  useEffect(() => {
    const keys = (e: KeyboardEvent) => {
      if (e.key === "Escape" && !e.defaultPrevented && !e.isComposing) {
        e.preventDefault();
        close();
      }
    };
    window.addEventListener("keydown", keys);
    return () => window.removeEventListener("keydown", keys);
  }, [close]);

  async function send(text: string) {
    if (!conv || !text.trim()) return false;
    setError("");
    const mine: Message = {
      id: "pending",
      role: "you",
      text: text.trim(),
      created_at: new Date().toISOString(),
    };
    // Shown at once, with the typing indicator, while the server takes it.
    setSending(true);
    setConv({
      ...conv,
      status: "thinking",
      messages: [...conv.messages, mine],
    });
    try {
      setConv(
        await api<Conversation>(`/conversations/${conv.id}/messages`, "POST", {
          text: text.trim(),
        }),
      );
      return true;
    } catch (e) {
      setConv(conv);
      if ((e as APIError).status === 503) setSetUp(false);
      else setError((e as Error).message);
      return false;
    } finally {
      setSending(false);
    }
  }
  async function undo(changeId: string) {
    if (!conv) return;
    setError("");
    try {
      setConv(
        await api<Conversation>(
          `/conversations/${conv.id}/changes/${changeId}/undo`,
          "POST",
        ),
      );
      S.refreshSoon();
    } catch (e) {
      setError((e as Error).message);
    }
  }
  async function apply() {
    if (!draft || !conv) return;
    setApplying(true);
    setError("");
    try {
      const result = await api<{
        /** None only when a split of an Inbox task stays in the Inbox. */
        project: Project | null;
        created: { id: string; title: string }[];
        next_task_id: string | null;
      }>(`/plans/${draft.id}/apply`, "POST", applyBody(draft, edits));
      const next = result.created.find((t) => t.id === result.next_task_id);
      const count = result.created.length;
      notify(
        result.project
          ? next
            ? `${result.project.name}: goal set. Next: ${next.title}`
            : `${result.project.name}: goal set`
          : `${count} ${count === 1 ? "task" : "tasks"} added to Inbox`,
      );
      setApplied(result.project?.id ?? null);
      setEdits({});
      await S.refresh();
      setDraft(await api<PlanDraft>(`/plans/${draft.id}`));
      // The conversation stays open; the server adds its short closing message.
      const latest = await api<Conversation>(`/conversations/${conv.id}`).catch(
        () => null,
      );
      if (latest) setConv(latest);
      setTab("conversation");
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setApplying(false);
    }
  }

  const title = conv?.title || name;
  const hasPlan = target.kind === "plan" || !!conv?.draft_id;
  const where = draft
    ? draft.project_id
      ? `Adds to ${S.getState().projects.find((p) => p.id === draft.project_id)?.name ?? title}`
      : `New goal in ${spaceNames[draft.space]}`
    : "";
  const planColumn = hasPlan && (
    <PlanColumn
      draft={draft}
      edits={edits}
      setEdits={setEdits}
      where={where}
      applying={applying}
      apply={apply}
    />
  );
  const conversationColumn = (
    <ConversationColumn
      conv={conv}
      setUp={setUp}
      error={error}
      send={send}
      undo={undo}
      applied={applied}
      openProject={openProject}
    />
  );
  const spaceShown = target.kind !== "checkin" && (conv?.space ?? space);

  return (
    <div
      className={`think-backdrop${full ? " is-full" : ""}`}
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) close();
      }}
    >
      <div
        ref={panel}
        className={`think-panel${hasPlan ? " has-plan" : ""}`}
        role="dialog"
        aria-modal="true"
        aria-label="Deep think"
      >
        <header className="think-head">
          <div className="think-title">
            <Target size={16} aria-hidden="true" />
            <h2>
              <span className="think-kind">Deep think:</span>{" "}
              <span className="think-target">{title}</span>
            </h2>
            {spaceShown && (
              <span className="think-space">{spaceNames[spaceShown]}</span>
            )}
          </div>
          <button
            className="icon-button"
            aria-label="Close deep think"
            onClick={close}
          >
            <X size={18} />
          </button>
        </header>
        {(target.kind === "plan" || conv?.kind === "plan") && (
          <StageLine stage={conv?.stage ?? null} />
        )}
        {full && hasPlan && (
          <div className="think-switch" role="tablist" aria-label="View">
            <button
              role="tab"
              aria-selected={tab === "conversation"}
              onClick={() => setTab("conversation")}
            >
              Conversation
            </button>
            <button
              role="tab"
              aria-selected={tab === "plan"}
              onClick={() => {
                setTab("plan");
                setPlanDot(false);
              }}
            >
              Plan ({draft ? addCount(draft, edits) : 0})
              {planDot && <span className="think-dot" aria-label="Changed" />}
            </button>
          </div>
        )}
        <div className="think-body">
          {full && hasPlan ? (
            tab === "plan" ? (
              planColumn
            ) : (
              conversationColumn
            )
          ) : (
            <>
              {conversationColumn}
              {planColumn}
            </>
          )}
        </div>
      </div>
    </div>
  );
}

function StageLine({ stage }: { stage: Conversation["stage"] }) {
  return (
    <ol className="think-stages" aria-label="Stage">
      {STAGES.map((s) => (
        <li
          key={s.stage}
          className={s.stage === stage ? "is-current" : ""}
          aria-current={s.stage === stage ? "step" : undefined}
        >
          {s.label}
        </li>
      ))}
    </ol>
  );
}

function ConversationColumn({
  conv,
  setUp,
  error,
  send,
  undo,
  applied,
  openProject,
}: {
  conv: Conversation | null;
  setUp: boolean | null;
  error: string;
  send: (text: string) => Promise<boolean>;
  undo: (changeId: string) => void;
  applied: string | null;
  openProject: (id: string) => void;
}) {
  const [text, setText] = useState("");
  const [micProblem, setMicProblem] = useState("");
  const log = useRef<HTMLDivElement>(null);
  const field = useRef<HTMLTextAreaElement>(null);
  const ask = latestAsk(conv);
  const thinking = isThinking(conv);
  const closed = conv?.status === "closed";
  const canSend = !!conv && !thinking && !closed && !!text.trim();

  // Keep the latest message in view.
  useLayoutEffect(() => {
    const el = log.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [conv?.messages.length, thinking, conv?.status]);
  useEffect(() => {
    if (conv && setUp) field.current?.focus({ preventScroll: true });
  }, [!!conv, setUp]);
  // The field grows with what is typed, up to a few lines.
  useLayoutEffect(() => {
    const el = field.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = Math.min(el.scrollHeight, 160) + "px";
  }, [text]);

  async function submit(value = text) {
    if (!conv || thinking || closed || !value.trim()) return;
    const typed = value === text;
    if (typed) setText("");
    if (!(await send(value)) && typed) setText(value);
  }

  if (setUp === false)
    return (
      <section className="think-conversation" aria-label="Conversation">
        <div className="think-log">
          <p className="think-note" role="status">
            {NOT_SET_UP}
          </p>
        </div>
      </section>
    );

  return (
    <section className="think-conversation" aria-label="Conversation">
      <div className="think-log" ref={log} aria-live="polite">
        {!conv && !error && (
          <div className="think-typing" aria-label="Loading">
            <span />
            <span />
            <span />
          </div>
        )}
        {conv?.messages.map((m) => (
          <MessageView
            key={m.id}
            message={m}
            ask={ask?.id === m.id}
            send={(value) => submit(value)}
            undo={undo}
          />
        ))}
        {thinking && (
          <div className="think-typing" aria-label="Thinking">
            <span />
            <span />
            <span />
          </div>
        )}
        {conv?.status === "failed" && (
          <p className="error-text" role="alert">
            {conv.error || "The assistant had a problem. Send again to retry."}
          </p>
        )}
        {applied && (
          <p className="think-note">
            Added to the list.{" "}
            <button className="think-link" onClick={() => openProject(applied)}>
              Open the goal
            </button>
          </p>
        )}
        {(error || micProblem) && (
          <p className="error-text" role="alert">
            {error || micProblem}
          </p>
        )}
      </div>
      {closed ? (
        <p className="think-closed">This conversation is closed.</p>
      ) : (
        <form
          className="think-input"
          onSubmit={(e) => {
            e.preventDefault();
            submit();
          }}
        >
          <textarea
            ref={field}
            rows={1}
            aria-label="Message"
            placeholder="Reply"
            value={text}
            maxLength={4000}
            disabled={!conv}
            onChange={(e) => setText(e.target.value)}
            onKeyDown={(e) => {
              if (
                e.key === "Enter" &&
                !e.shiftKey &&
                !e.nativeEvent.isComposing
              ) {
                e.preventDefault();
                submit();
              }
            }}
          />
          <MicButton
            fail={setMicProblem}
            disabled={!conv}
            heard={(words) =>
              setText((current) =>
                current.trim() ? `${current.trim()} ${words}` : words,
              )
            }
          />
          <button
            type="submit"
            className="think-send"
            aria-label="Send"
            disabled={!canSend}
          >
            <ArrowUp size={16} strokeWidth={2.5} />
          </button>
        </form>
      )}
    </section>
  );
}

function MessageView({
  message,
  ask,
  send,
  undo,
}: {
  message: Message;
  /** The latest assistant message while it waits: its quick replies and scale show. */
  ask: boolean;
  send: (text: string) => void;
  undo: (changeId: string) => void;
}) {
  const [copied, setCopied] = useState(false);
  const mine = message.role === "you";
  return (
    <div className={`think-message ${mine ? "is-you" : "is-assistant"}`}>
      {message.text && <p className="think-text">{message.text}</p>}
      {message.copy_text && (
        <figure className="think-quote">
          <blockquote>{message.copy_text}</blockquote>
          <button
            type="button"
            className="secondary think-copy"
            onClick={() =>
              navigator.clipboard?.writeText(message.copy_text!).then(
                () => {
                  setCopied(true);
                  setTimeout(() => setCopied(false), 1600);
                },
                () => {},
              )
            }
          >
            {copied ? <Check size={14} /> : <Copy size={14} />}
            {copied ? "Copied" : "Copy"}
          </button>
        </figure>
      )}
      {message.changes?.map((c) => (
        <p key={c.id} className={`think-change${c.undone ? " is-undone" : ""}`}>
          <span>
            {/^changed:/i.test(c.summary) ? c.summary : `Changed: ${c.summary}`}
          </span>
          {c.undone ? (
            <span className="think-undone">Undone</span>
          ) : (
            <button className="think-link" onClick={() => undo(c.id)}>
              <Undo2 size={12} /> Undo
            </button>
          )}
        </p>
      ))}
      {ask && message.scale && (
        <div className="think-scale" role="group" aria-label="Confidence">
          {Array.from(
            { length: message.scale.max - message.scale.min + 1 },
            (_, i) => message.scale!.min + i,
          ).map((n) => (
            <button key={n} type="button" onClick={() => send(String(n))}>
              {n}
            </button>
          ))}
        </div>
      )}
      {ask && !message.scale && !!message.choices?.length && (
        <div className="think-choices" role="group" aria-label="Quick replies">
          {message.choices.slice(0, 4).map((choice) => (
            <button key={choice} type="button" onClick={() => send(choice)}>
              {choice}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

/** Records, transcribes on the server and fills the field. Nothing is sent until Send. */
function MicButton({
  disabled,
  heard,
  fail,
}: {
  disabled: boolean;
  heard: (text: string) => void;
  /** Says why nothing was heard; "" clears it. */
  fail: (problem: string) => void;
}) {
  const voice = S.useStore((s) => s.voice);
  const [state, setState] = useState<"idle" | "recording" | "working">("idle");
  const recorder = useRef<MediaRecorder | null>(null);
  const stream = useRef<MediaStream | null>(null);
  const stopTracks = () => {
    stream.current?.getTracks().forEach((t) => t.stop());
    stream.current = null;
  };
  useEffect(
    () => () => {
      if (recorder.current?.state === "recording") {
        recorder.current.onstop = null;
        recorder.current.stop();
      }
      stopTracks();
    },
    [],
  );
  const supported =
    !!voice?.transcription &&
    !!navigator.mediaDevices?.getUserMedia &&
    typeof MediaRecorder !== "undefined";
  if (!supported) return null;

  async function start() {
    fail("");
    try {
      const media = await navigator.mediaDevices.getUserMedia({ audio: true });
      stream.current = media;
      const type = recordingType((t) => MediaRecorder.isTypeSupported(t));
      const rec = new MediaRecorder(media, type ? { mimeType: type } : {});
      const chunks: Blob[] = [];
      rec.ondataavailable = (e) => {
        if (e.data.size) chunks.push(e.data);
      };
      rec.onstop = async () => {
        stopTracks();
        recorder.current = null;
        setState("working");
        const blob = new Blob(chunks, {
          type: rec.mimeType || type || "audio/webm",
        });
        try {
          const form = new FormData();
          form.append("audio", blob, recordingName(blob.type));
          const { text } = await api<{ text: string }>(
            "/voice/transcribe",
            "POST",
            form,
          );
          if (text.trim()) heard(text.trim());
          else fail("Nothing was heard.");
        } catch (e) {
          fail(voiceError(e));
        } finally {
          setState("idle");
        }
      };
      recorder.current = rec;
      rec.start(1000);
      setState("recording");
    } catch (e) {
      stopTracks();
      fail(voiceError(e));
      setState("idle");
    }
  }
  return (
    <>
      <button
        type="button"
        className={`think-mic${state === "recording" ? " is-recording" : ""}`}
        aria-label={state === "recording" ? "Stop recording" : "Speak"}
        title={state === "recording" ? "Stop" : "Speak"}
        disabled={disabled || state === "working"}
        onClick={() =>
          state === "recording" ? recorder.current?.stop() : start()
        }
      >
        {state === "working" ? (
          <LoaderCircle size={16} className="spin" />
        ) : state === "recording" ? (
          <Square size={12} fill="currentColor" />
        ) : (
          <Mic size={16} />
        )}
      </button>
    </>
  );
}

function PlanColumn({
  draft,
  edits,
  setEdits,
  where,
  applying,
  apply,
}: {
  draft: PlanDraft | null;
  edits: ItemEdits;
  setEdits: React.Dispatch<React.SetStateAction<ItemEdits>>;
  where: string;
  applying: boolean;
  apply: () => void;
}) {
  if (!draft)
    return (
      <aside className="think-plan" aria-label="Plan">
        <div className="think-plan-scroll">
          <p className="think-plan-empty">The plan appears here as you talk.</p>
        </div>
      </aside>
    );
  const { final, next, later, nextId } = planSections(draft, edits);
  const count = addCount(draft, edits);
  const edit = (id: string, change: Partial<ItemEdits[string]>) =>
    setEdits((current) => ({
      ...current,
      [id]: { ...current[id], ...change },
    }));
  const row = (item: PlanItem, extra?: React.ReactNode) => (
    <PlanRow
      key={item.id}
      item={item}
      edits={edits}
      next={item.id === nextId}
      edit={(change) => edit(item.id, change)}
      extra={extra}
    />
  );
  const empty = !final && !next.length && !later.length;
  return (
    <aside className="think-plan" aria-label="Plan">
      <div className="think-plan-scroll">
        {empty && (
          <p className="think-plan-empty">The plan appears here as you talk.</p>
        )}
        {final && (
          <section className="think-plan-section">
            <h3>Done when</h3>
            {row(
              final,
              <Flag size={13} className="think-flag" aria-label="Final task" />,
            )}
          </section>
        )}
        {next.length > 0 && (
          <section className="think-plan-section">
            <h3>Next steps</h3>
            {next.map((item) => row(item))}
          </section>
        )}
        {later.length > 0 && (
          <section className="think-plan-section is-later">
            <h3>Later</h3>
            {later.map((item) => row(item))}
          </section>
        )}
      </div>
      <footer className="think-plan-foot">
        <span className="think-where">{where}</span>
        <button
          className="primary"
          disabled={!count || applying}
          onClick={apply}
        >
          {applying
            ? "Adding…"
            : `Add ${count} ${count === 1 ? "task" : "tasks"}`}
        </button>
      </footer>
    </aside>
  );
}

function PlanRow({
  item,
  edits,
  next,
  edit,
  extra,
}: {
  item: PlanItem;
  edits: ItemEdits;
  next: boolean;
  edit: (change: {
    include?: boolean;
    removed?: boolean;
    title?: string;
  }) => void;
  extra?: React.ReactNode;
}) {
  const added = !!item.task_id;
  const on = added || included(item, edits);
  const title = edits[item.id]?.title ?? item.title;
  const effort = item.kind === "step" ? effortLabel(item.effort_minutes) : null;
  return (
    <div
      className={`think-item${on ? "" : " is-off"}${added ? " is-added" : ""}`}
    >
      <label className="think-include">
        <input
          type="checkbox"
          aria-label={`Include ${title}`}
          checked={on}
          disabled={added}
          onChange={(e) => edit({ include: e.target.checked })}
        />
      </label>
      <div className="think-item-main">
        <div className="think-item-title">
          {extra}
          <TitleField
            value={title}
            readOnly={added}
            change={(value) => edit({ title: value })}
            done={(value) => {
              const clean = value.replace(/\s+/g, " ").trim();
              // An emptied title goes back to the proposed one.
              edit({ title: clean || item.title });
            }}
          />
          {next && !added && <span className="think-next">Next</span>}
          {added && <span className="think-added">Added</span>}
          {isEdited(item, edits) && !added && (
            <span className="think-edited">Edited</span>
          )}
        </div>
        {item.kind === "step" && (item.cue || effort) && (
          <p className="think-item-meta">
            {item.cue && (
              <span>
                <Signpost size={12} /> {item.cue}
              </span>
            )}
            {effort && <span>{effort}</span>}
          </p>
        )}
      </div>
      {!added && (
        <button
          className="icon-button think-remove"
          aria-label={`Remove ${title}`}
          title="Remove"
          onClick={() => edit({ removed: true })}
        >
          <X size={14} />
        </button>
      )}
    </div>
  );
}

/** A plan item's title: reads as text, wraps, and is edited in place. Enter finishes. */
function TitleField({
  value,
  readOnly,
  change,
  done,
}: {
  value: string;
  readOnly: boolean;
  change: (value: string) => void;
  done: (value: string) => void;
}) {
  const field = useRef<HTMLTextAreaElement>(null);
  useLayoutEffect(() => {
    const el = field.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = el.scrollHeight + "px";
  }, [value]);
  return (
    <textarea
      ref={field}
      rows={1}
      aria-label="Title"
      value={value}
      maxLength={500}
      readOnly={readOnly}
      onChange={(e) => change(e.target.value.replace(/\n/g, " "))}
      onBlur={(e) => done(e.target.value)}
      onKeyDown={(e) => {
        // Enter and Escape finish the edit; Escape does not close the drawer here.
        if (e.key === "Enter" || e.key === "Escape") {
          e.preventDefault();
          e.currentTarget.blur();
        }
      }}
    />
  );
}
