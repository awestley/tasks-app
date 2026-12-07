// Add tasks by speaking, like Todoist's Ramble: record, the server transcribes and reads the tasks
// out of what was said, and the drafts show here to check before they are added. The transcript can
// be edited and read again, so typed or pasted text works too. Nothing is saved until "Add".
import { useEffect, useRef, useState } from "react";
import {
  CircleAlert,
  Inbox,
  ListChecks,
  LoaderCircle,
  Mic,
  Repeat2,
  Square,
  Tag,
  X,
} from "lucide-react";
import { api, type Project, type Space } from "./api";
import { Modal } from "./dialogs";
import { autoReminder } from "./reminders";
import { dueLabel, dueTone, PriorityFlag, recurrenceLabel } from "./ui";
import {
  draftFields,
  elapsedLabel,
  recordingName,
  recordingType,
  voiceError,
  type TaskDraft,
} from "./voice";

/** Long enough for a ramble, well under the server's 25 MB. */
const MAX_SECONDS = 10 * 60;

type Phase = "starting" | "recording" | "transcribing" | "parsing" | "review";
type Draft = TaskDraft & { key: string; keep: boolean };
export type VoiceFields = ReturnType<typeof draftFields>;

export function VoiceCapture({
  projects,
  space,
  close,
  add,
  sheet = false,
}: {
  projects: Project[];
  space: Space;
  close: () => void;
  add: (tasks: VoiceFields[]) => void;
  sheet?: boolean;
}) {
  const [phase, setPhase] = useState<Phase>("starting");
  const [transcript, setTranscript] = useState("");
  const [drafts, setDrafts] = useState<Draft[]>([]);
  const [note, setNote] = useState("");
  const [error, setError] = useState("");
  const [started, setStarted] = useState(0);
  const [now, setNow] = useState(Date.now());
  const [showTranscript, setShowTranscript] = useState(false);
  const recorder = useRef<MediaRecorder | null>(null);
  const stream = useRef<MediaStream | null>(null);
  const cancelled = useRef(false);
  const alive = useRef(true);
  /** Changes when the dialog closes, so a microphone that opens after that is stopped at once. */
  const session = useRef(0);
  /** The last recording, kept until it is transcribed so a failure can be sent again. */
  const audio = useRef<Blob | null>(null);
  const transcriptRef = useRef("");
  transcriptRef.current = transcript;

  const stopTracks = () => {
    stream.current?.getTracks().forEach((t) => t.stop());
    stream.current = null;
  };

  async function record() {
    setError("");
    setPhase("starting");
    cancelled.current = false;
    const id = session.current;
    try {
      const media = await navigator.mediaDevices.getUserMedia({ audio: true });
      if (id !== session.current) {
        media.getTracks().forEach((t) => t.stop());
        return;
      }
      stream.current = media;
      const type = recordingType((t) => MediaRecorder.isTypeSupported(t));
      const rec = new MediaRecorder(media, type ? { mimeType: type } : {});
      const chunks: Blob[] = [];
      rec.ondataavailable = (e) => {
        if (e.data.size) chunks.push(e.data);
      };
      rec.onstop = () => {
        stopTracks();
        recorder.current = null;
        if (cancelled.current || !alive.current) return;
        const blob = new Blob(chunks, {
          type: rec.mimeType || type || "audio/webm",
        });
        audio.current = blob;
        transcribe(blob);
      };
      recorder.current = rec;
      rec.start(1000);
      setStarted(Date.now());
      setNow(Date.now());
      setPhase("recording");
    } catch (e) {
      stopTracks();
      if (!alive.current) return;
      setError(voiceError(e));
      setShowTranscript(true);
      setPhase("review");
    }
  }
  const stop = () => {
    if (recorder.current?.state === "recording") recorder.current.stop();
  };
  const cancel = () => {
    cancelled.current = true;
    if (recorder.current?.state === "recording") recorder.current.stop();
    stopTracks();
    close();
  };

  async function transcribe(blob: Blob) {
    setPhase("transcribing");
    try {
      const form = new FormData();
      form.append("audio", blob, recordingName(blob.type));
      const { text } = await api<{ text: string }>(
        "/voice/transcribe",
        "POST",
        form,
      );
      if (!alive.current) return;
      audio.current = null;
      const heard = text.trim();
      if (!heard) {
        setError("Nothing was heard. Record again or type below.");
        setShowTranscript(true);
        setPhase("review");
        return;
      }
      const before = transcriptRef.current.trim();
      const combined = before ? `${before}\n${heard}` : heard;
      setTranscript(combined);
      await parse(combined);
    } catch (e) {
      if (!alive.current) return;
      setError(voiceError(e));
      setShowTranscript(true);
      setPhase("review");
    }
  }

  async function parse(text = transcript) {
    if (!text.trim()) return;
    setError("");
    setPhase("parsing");
    try {
      const result = await api<{ tasks: TaskDraft[]; note: string }>(
        "/voice/parse",
        "POST",
        {
          transcript: text.trim(),
          time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
          space,
        },
      );
      if (!alive.current) return;
      setDrafts(
        result.tasks.map((d) => ({
          ...d,
          key: crypto.randomUUID(),
          keep: true,
        })),
      );
      setNote(result.note || "");
      if (!result.tasks.length) setShowTranscript(true);
    } catch (e) {
      if (!alive.current) return;
      setError(voiceError(e));
      setShowTranscript(true);
    }
    setPhase("review");
  }

  // Start listening as soon as the dialog opens; stop the microphone whenever it closes.
  useEffect(() => {
    alive.current = true;
    record();
    return () => {
      session.current++;
      alive.current = false;
      cancelled.current = true;
      if (recorder.current?.state === "recording") recorder.current.stop();
      stopTracks();
    };
  }, []);

  useEffect(() => {
    if (phase !== "recording") return;
    const timer = setInterval(() => {
      setNow(Date.now());
      if (Date.now() - started >= MAX_SECONDS * 1000) stop();
    }, 250);
    return () => clearInterval(timer);
  }, [phase, started]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== "Escape" || e.defaultPrevented) return;
      e.preventDefault();
      if (phase === "recording" || phase === "starting") cancel();
      else close();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [phase]);

  const kept = drafts.filter((d) => d.keep && d.title.trim());
  const busy = phase === "transcribing" || phase === "parsing";
  function save() {
    if (!kept.length) return;
    const reminder = autoReminder();
    add(
      kept.map((d) =>
        draftFields(d, {
          projects,
          space,
          autoReminder: reminder,
          newId: () => crypto.randomUUID(),
        }),
      ),
    );
    close();
  }
  const change = (key: string, patch: Partial<Draft>) =>
    setDrafts((list) =>
      list.map((d) => (d.key === key ? { ...d, ...patch } : d)),
    );

  const recording = phase === "recording" || phase === "starting";
  const heading = recording
    ? "Listening"
    : busy
      ? phase === "transcribing"
        ? "Transcribing"
        : "Finding tasks"
      : "Add tasks";

  return (
    <Modal
      close={recording ? cancel : close}
      label="Add tasks by voice"
      className={`is-voice${sheet ? " is-sheet" : ""}`}
    >
      <div className="modal-heading">
        <h2>{heading}</h2>
        <button
          type="button"
          className="icon-button"
          onClick={recording ? cancel : close}
          aria-label="Close"
        >
          <X />
        </button>
      </div>

      {recording && (
        <div className="voice-recording" role="status">
          <span
            className={`voice-dot${phase === "recording" ? " is-live" : ""}`}
          />
          <span className="voice-time" aria-label="Recording time">
            {elapsedLabel(phase === "recording" ? (now - started) / 1000 : 0)}
          </span>
          <span className="muted">
            Say one task or several.{" "}
            <span className="voice-esc">
              <kbd>esc</kbd> cancels.
            </span>
          </span>
        </div>
      )}

      {busy && (
        <div className="voice-working" role="status">
          <LoaderCircle size={18} className="spin" />
          <span>
            {phase === "transcribing" ? "Transcribing…" : "Finding tasks…"}
          </span>
        </div>
      )}

      {!recording && error && (
        <div className="error" role="alert">
          <CircleAlert size={16} className="error-icon" />
          <span>{error}</span>
          {audio.current && !busy && (
            <button
              type="button"
              className="voice-retry"
              onClick={() => audio.current && transcribe(audio.current)}
            >
              Try again
            </button>
          )}
        </div>
      )}

      {phase === "review" && note && <p className="muted voice-note">{note}</p>}

      {phase === "review" && drafts.length > 0 && (
        <ul className="voice-drafts" aria-label="Tasks to add">
          {drafts.map((d) => (
            <DraftRow
              key={d.key}
              draft={d}
              projects={projects}
              change={(patch) => change(d.key, patch)}
            />
          ))}
        </ul>
      )}

      {!recording && (
        <div className="voice-transcript">
          <button
            type="button"
            className="voice-transcript-toggle"
            aria-expanded={showTranscript}
            onClick={() => setShowTranscript((v) => !v)}
          >
            {showTranscript ? "Hide transcript" : "Show transcript"}
          </button>
          {showTranscript && (
            <>
              <textarea
                aria-label="Transcript"
                placeholder="Type or paste what you want to do"
                maxLength={20000}
                value={transcript}
                disabled={busy}
                onChange={(e) => setTranscript(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) {
                    e.preventDefault();
                    parse();
                  }
                }}
              />
              <div className="voice-transcript-actions">
                <button
                  type="button"
                  className="secondary"
                  disabled={busy || !transcript.trim()}
                  onClick={() => parse()}
                >
                  Find tasks again
                </button>
              </div>
            </>
          )}
        </div>
      )}

      <div className="modal-actions">
        {recording ? (
          <>
            <span />
            <button type="button" className="secondary" onClick={cancel}>
              Cancel
            </button>
            <button
              type="button"
              className="primary voice-stop"
              disabled={phase !== "recording"}
              onClick={stop}
            >
              <Square size={14} fill="currentColor" /> Stop
            </button>
          </>
        ) : (
          <>
            <button
              type="button"
              className="secondary voice-record"
              disabled={busy}
              onClick={record}
              aria-label="Record again"
              title="Record again"
            >
              <Mic size={16} />
            </button>
            <span />
            <button type="button" className="secondary" onClick={close}>
              Cancel
            </button>
            <button
              type="button"
              className="primary"
              disabled={busy || !kept.length}
              onClick={save}
            >
              {kept.length === 1 ? "Add task" : `Add ${kept.length} tasks`}
            </button>
          </>
        )}
      </div>
    </Modal>
  );
}

function DraftRow({
  draft,
  projects,
  change,
}: {
  draft: Draft;
  projects: Project[];
  change: (patch: Partial<Draft>) => void;
}) {
  const project = projects.find((p) => p.id === draft.project_id);
  const due = draft.due_date ? dueLabel(draft.due_date, draft.due_time) : "";
  return (
    <li className={`voice-draft${draft.keep ? "" : " is-dropped"}`}>
      <input
        type="checkbox"
        checked={draft.keep}
        aria-label={`Add ${draft.title || "task"}`}
        onChange={(e) => change({ keep: e.target.checked })}
      />
      <div className="voice-draft-body">
        <input
          className="voice-draft-title"
          aria-label="Task name"
          maxLength={500}
          value={draft.title}
          onChange={(e) => change({ title: e.target.value })}
        />
        {draft.description && (
          <p className="voice-draft-description">{draft.description}</p>
        )}
        <div className="voice-draft-chips">
          {due && (
            <span className={`voice-chip ${dueTone(draft.due_date)}`}>
              {due}
              {draft.recurrence && (
                <Repeat2
                  size={12}
                  aria-label={recurrenceLabel[draft.recurrence]}
                />
              )}
            </span>
          )}
          {draft.priority < 4 && (
            <span className="voice-chip">
              <PriorityFlag priority={draft.priority} size={12} />P
              {draft.priority}
            </span>
          )}
          <span className="voice-chip">
            {project ? (
              <span className="project-hash" style={{ color: project.color }}>
                #
              </span>
            ) : (
              <Inbox size={12} />
            )}
            {project?.name || "Inbox"}
          </span>
          {draft.labels.map((l) => (
            <span key={l} className="voice-chip">
              <Tag size={12} />
              {l}
            </span>
          ))}
          {draft.checklist.length > 0 && (
            <span className="voice-chip">
              <ListChecks size={12} />
              {draft.checklist.length}
            </span>
          )}
        </div>
      </div>
    </li>
  );
}
