// Voice capture helpers: what the server offers, the recording format, and turning the server's
// draft tasks into the fields the store creates. No browser APIs here, so the unit tests can run them.
import type { ChecklistItem, Project, Space } from "./api";

/** GET /voice: whether this server can parse transcripts and which service transcribes audio. */
export type VoiceConfig = {
  parse: boolean;
  transcription: "elevenlabs" | "openai" | null;
};

/** One proposed task from POST /voice/parse. Nothing is saved until it is created. */
export type TaskDraft = {
  title: string;
  description: string;
  project_id: string | null;
  space: Space;
  due_date: string | null;
  due_time: string | null;
  time_zone: string;
  reminder_minutes: number | null;
  recurrence: string | null;
  priority: number;
  labels: string[];
  checklist: { title: string; completed: boolean }[];
};

/** The web app records in the browser and sends the audio, so it needs both parts. */
export function voiceAvailable(
  config: VoiceConfig | null,
  browser: { mediaDevices: boolean; mediaRecorder: boolean },
) {
  return (
    !!config?.parse &&
    !!config.transcription &&
    browser.mediaDevices &&
    browser.mediaRecorder
  );
}

/** Opus in WebM where the browser records it (Chrome, Firefox), else MP4 (Safari). "" lets the browser pick. */
export function recordingType(isSupported: (type: string) => boolean) {
  return (
    ["audio/webm;codecs=opus", "audio/webm", "audio/mp4"].find(isSupported) ??
    ""
  );
}

/** A file name the transcription service recognises, from the recorded type. */
export function recordingName(type: string) {
  const base = type.split(";")[0];
  if (base === "audio/mp4") return "recording.m4a";
  if (base === "audio/ogg") return "recording.ogg";
  if (base === "audio/wav") return "recording.wav";
  return "recording.webm";
}

/** 0:07, 1:23, 12:00 */
export function elapsedLabel(seconds: number) {
  const s = Math.max(0, Math.floor(seconds));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

/** Short messages for what went wrong, by the server's status or the browser's error name. */
export function voiceError(e: unknown): string {
  const name = (e as { name?: string })?.name;
  if (name === "NotAllowedError" || name === "SecurityError")
    return "Microphone access is off. Allow it in the browser, or type below.";
  if (name === "NotFoundError" || name === "OverconstrainedError")
    return "No microphone found. Type below instead.";
  if (name === "NotReadableError")
    return "The microphone is in use by another app.";
  if (e instanceof TypeError) return "Can’t reach the server. Try again.";
  const status = (e as { status?: number })?.status;
  if (status === 503) return "Voice is not set up on this server.";
  if (status === 502 || status === 504)
    return "The voice service did not respond. Try again.";
  if (status === 413) return "The recording is too long.";
  const message = (e as Error)?.message;
  return message || "Something went wrong. Try again.";
}

/**
 * The fields to create a task from a draft. A project that no longer exists here leaves the task in the
 * Inbox, and a project decides the task's space. A time gets the reminder the person set for new tasks
 * when the draft has none, as quick add does.
 */
export function draftFields(
  draft: TaskDraft,
  {
    projects,
    space,
    autoReminder,
    newId,
  }: {
    projects: Pick<Project, "id" | "space">[];
    space: Space;
    autoReminder: number | null;
    newId: () => string;
  },
) {
  const project = projects.find((p) => p.id === draft.project_id) ?? null;
  const due_date = draft.due_date || null;
  const due_time = due_date ? draft.due_time || null : null;
  const checklist: ChecklistItem[] = (draft.checklist || [])
    .filter((item) => item.title.trim())
    .map((item) => ({
      id: newId(),
      title: item.title.trim(),
      completed: !!item.completed,
    }));
  return {
    title: draft.title.trim(),
    description: (draft.description || "").trim(),
    project_id: project?.id ?? null,
    space: project?.space ?? draft.space ?? space,
    due_date,
    due_time,
    ...(draft.time_zone ? { time_zone: draft.time_zone } : {}),
    reminder_minutes: due_time
      ? (draft.reminder_minutes ?? autoReminder)
      : null,
    recurrence: due_date ? draft.recurrence || null : null,
    priority: [1, 2, 3, 4].includes(draft.priority) ? draft.priority : 4,
    labels: [
      ...new Set((draft.labels || []).map((l) => l.trim()).filter(Boolean)),
    ],
    checklist,
  };
}
