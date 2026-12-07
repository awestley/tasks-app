// Stuck: for a task pushed back three or more times. Asks the server's agent for one of three ways
// forward (split it, draft the message, set a time limit) and shows its proposal, which changes
// nothing until it is accepted.
import { useEffect, useState, type ReactNode } from "react";
import { LifeBuoy, MessageSquareText, Scissors, Timer } from "lucide-react";
import { api, type APIError, type Task } from "./api";
import {
  agentAvailability,
  type AgentRun,
  type StuckMode,
  type StuckProposal,
} from "./AgentPanel";
import { refresh } from "./store";

const modes: { mode: StuckMode; label: string; icon: ReactNode }[] = [
  { mode: "split", label: "Split it", icon: <Scissors size={15} /> },
  {
    mode: "draft",
    label: "Draft the message",
    icon: <MessageSquareText size={15} />,
  },
  { mode: "time_limit", label: "Set a time limit", icon: <Timer size={15} /> },
];
const isStuckRun = (r: AgentRun) =>
  r.mode === "split" || r.mode === "draft" || r.mode === "time_limit";

export function StuckPanel({ task }: { task: Task }) {
  const [available, setAvailable] = useState<boolean | null>(null);
  const [run, setRun] = useState<AgentRun | null>(null);
  const [edit, setEdit] = useState<StuckProposal | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const active = run?.status === "queued" || run?.status === "running";
  const pending = run?.status === "done" && run.proposal_status === "pending";

  useEffect(() => {
    setRun(null);
    setEdit(null);
    setError("");
    agentAvailability()
      .then((value) => {
        setAvailable(value.available);
        if (!value.available) return;
        // Pick up a proposal still waiting from an earlier visit.
        return api<AgentRun[]>(`/tasks/${task.id}/agent-runs`).then((runs) => {
          const last = runs.find(isStuckRun);
          if (
            last &&
            (last.status === "queued" ||
              last.status === "running" ||
              last.proposal_status === "pending" ||
              last.proposal_status === "accepting")
          )
            setRun(last);
        });
      })
      .catch((e) => setError((e as Error).message));
  }, [task.id]);

  useEffect(() => {
    if (!active || !run) return;
    const timer = setInterval(async () => {
      try {
        setRun(await api<AgentRun>(`/agent-runs/${run.id}`));
      } catch (e) {
        setError((e as Error).message);
      }
    }, 2000);
    return () => clearInterval(timer);
  }, [active, run]);

  useEffect(() => {
    if (pending && run?.proposal) setEdit(structuredClone(run.proposal));
  }, [pending, run?.id, run?.proposal]);

  async function start(mode: StuckMode) {
    setError("");
    setEdit(null);
    try {
      setRun(
        await api<AgentRun>(`/tasks/${task.id}/agent-runs`, "POST", {
          mode,
          instruction: "",
        }),
      );
    } catch (e) {
      setError((e as Error).message);
    }
  }
  async function answer(accept: boolean) {
    if (!run) return;
    setBusy(true);
    setError("");
    try {
      if (accept) {
        const steps = edit?.steps?.filter((s) => s.title.trim());
        await api(`/agent-runs/${run.id}/accept`, "POST", {
          ...edit,
          ...(steps ? { steps } : {}),
          cue: edit?.cue?.trim() || null,
        });
        await refresh();
      } else await api(`/agent-runs/${run.id}/reject`, "POST");
      setRun(null);
      setEdit(null);
    } catch (e) {
      setError((e as Error).message);
      // The task was deleted or done meanwhile: the server closed the proposal.
      if ((e as APIError).status === 409) {
        setRun(null);
        setEdit(null);
      }
    } finally {
      setBusy(false);
    }
  }

  const pushes = task.push_count ?? 0;
  return (
    <section
      className="checklist-editor agent-panel stuck-panel"
      aria-label="Stuck"
    >
      <div className="checklist-heading">
        <h3>Stuck</h3>
        <span>Pushed back {pushes} times</span>
      </div>
      {available === false && (
        <p className="muted">The agent is not set up on this server.</p>
      )}
      {available && !pending && (
        <div className="stuck-actions">
          {modes.map(({ mode, label, icon }) => (
            <button
              key={mode}
              type="button"
              className="secondary"
              disabled={active}
              onClick={() => start(mode)}
            >
              {icon}
              {active && run?.mode === mode ? "Working..." : label}
            </button>
          ))}
        </div>
      )}
      {run?.status === "failed" && (
        <p className="error-text" role="alert">
          {run.error}
        </p>
      )}
      {pending && edit && (
        <div className="stuck-proposal" role="group" aria-label="Proposal">
          {edit.hard_part && (
            <p className="agent-summary">
              <LifeBuoy size={14} /> {edit.hard_part}
            </p>
          )}
          {run.mode === "split" && edit.steps && (
            <ol className="stuck-steps">
              {edit.steps.map((step, i) => (
                <li key={i}>
                  <input
                    type="text"
                    aria-label={`Step ${i + 1}`}
                    value={step.title}
                    maxLength={500}
                    onChange={(e) =>
                      setEdit({
                        ...edit,
                        steps: edit.steps!.map((s, j) =>
                          j === i ? { ...s, title: e.target.value } : s,
                        ),
                      })
                    }
                  />
                  {step.effort_minutes ? (
                    <span className="muted">
                      about {step.effort_minutes} min
                    </span>
                  ) : null}
                </li>
              ))}
            </ol>
          )}
          {run.mode === "draft" && (
            <textarea
              aria-label="Draft"
              rows={5}
              value={edit.draft ?? ""}
              onChange={(e) => setEdit({ ...edit, draft: e.target.value })}
            />
          )}
          {run.mode === "time_limit" && (
            <label className="stuck-field">
              Time limit
              <input
                type="number"
                aria-label="Minutes"
                min={1}
                max={1440}
                value={edit.minutes ?? ""}
                onChange={(e) =>
                  setEdit({
                    ...edit,
                    minutes: e.target.value ? Number(e.target.value) : null,
                  })
                }
              />
              minutes
            </label>
          )}
          <label className="stuck-field">
            Cue
            <input
              type="text"
              aria-label="Cue"
              placeholder="After lunch, I start it"
              value={edit.cue ?? ""}
              maxLength={300}
              onChange={(e) => setEdit({ ...edit, cue: e.target.value })}
            />
          </label>
          <div className="stuck-answer">
            <button
              type="button"
              className="secondary"
              disabled={busy}
              onClick={() => answer(false)}
            >
              Discard
            </button>
            <button
              type="button"
              className="primary"
              disabled={busy}
              onClick={() => answer(true)}
            >
              Accept
            </button>
          </div>
        </div>
      )}
      {error && (
        <p className="error-text" role="alert">
          {error}
        </p>
      )}
    </section>
  );
}
