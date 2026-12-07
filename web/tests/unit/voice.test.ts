import { test } from "node:test";
import assert from "node:assert/strict";
import {
  draftFields,
  elapsedLabel,
  recordingName,
  recordingType,
  voiceAvailable,
  voiceError,
  type TaskDraft,
} from "../../src/voice.ts";

const browser = { mediaDevices: true, mediaRecorder: true };

test("voice shows only when the server parses and transcribes, and the browser records", () => {
  assert.equal(
    voiceAvailable({ parse: true, transcription: "openai" }, browser),
    true,
  );
  assert.equal(voiceAvailable(null, browser), false);
  assert.equal(
    voiceAvailable({ parse: true, transcription: null }, browser),
    false,
  );
  assert.equal(
    voiceAvailable({ parse: false, transcription: "elevenlabs" }, browser),
    false,
  );
  assert.equal(
    voiceAvailable(
      { parse: true, transcription: "elevenlabs" },
      { mediaDevices: false, mediaRecorder: true },
    ),
    false,
  );
});

test("recording format: Opus in WebM first, MP4 on Safari, else the browser's choice", () => {
  assert.equal(
    recordingType(() => true),
    "audio/webm;codecs=opus",
  );
  assert.equal(
    recordingType((t) => t === "audio/mp4"),
    "audio/mp4",
  );
  assert.equal(
    recordingType(() => false),
    "",
  );
  assert.equal(recordingName("audio/webm;codecs=opus"), "recording.webm");
  assert.equal(recordingName("audio/mp4"), "recording.m4a");
  assert.equal(recordingName(""), "recording.webm");
});

test("elapsed time reads as minutes and seconds", () => {
  assert.equal(elapsedLabel(0), "0:00");
  assert.equal(elapsedLabel(7.9), "0:07");
  assert.equal(elapsedLabel(83), "1:23");
  assert.equal(elapsedLabel(600), "10:00");
  assert.equal(elapsedLabel(-3), "0:00");
});

test("errors read as short messages", () => {
  assert.match(
    voiceError(Object.assign(new Error("x"), { name: "NotAllowedError" })),
    /Microphone access is off/,
  );
  assert.match(voiceError({ status: 503, message: "x" }), /not set up/);
  assert.match(voiceError({ status: 502, message: "x" }), /did not respond/);
  assert.match(voiceError(new TypeError("fetch failed")), /reach the server/);
  assert.equal(voiceError({ status: 422, message: "Too long" }), "Too long");
});

const draft = (over: Partial<TaskDraft> = {}): TaskDraft => ({
  title: " Call the dentist ",
  description: "",
  project_id: null,
  space: "personal",
  due_date: null,
  due_time: null,
  time_zone: "America/New_York",
  reminder_minutes: null,
  recurrence: null,
  priority: 4,
  labels: [],
  checklist: [],
  ...over,
});
let n = 0;
const options = {
  projects: [{ id: "p1", space: "work" as const }],
  space: "personal" as const,
  autoReminder: 0,
  newId: () => `id${++n}`,
};

test("a plain draft becomes an Inbox task in its space", () => {
  const fields = draftFields(draft(), options);
  assert.equal(fields.title, "Call the dentist");
  assert.equal(fields.project_id, null);
  assert.equal(fields.space, "personal");
  assert.equal(fields.reminder_minutes, null);
  assert.equal(fields.time_zone, "America/New_York");
});

test("a project decides the space; an unknown project falls back to the Inbox", () => {
  assert.equal(draftFields(draft({ project_id: "p1" }), options).space, "work");
  const gone = draftFields(draft({ project_id: "missing" }), options);
  assert.equal(gone.project_id, null);
  assert.equal(gone.space, "personal");
});

test("a time gets the default reminder unless the draft has one; no date drops time and repeat", () => {
  const timed = draftFields(
    draft({ due_date: "2026-12-05", due_time: "09:00" }),
    options,
  );
  assert.equal(timed.reminder_minutes, 0);
  assert.equal(
    draftFields(
      draft({
        due_date: "2026-12-05",
        due_time: "09:00",
        reminder_minutes: 30,
      }),
      options,
    ).reminder_minutes,
    30,
  );
  const undated = draftFields(
    draft({ due_time: "09:00", recurrence: "daily", reminder_minutes: 10 }),
    options,
  );
  assert.equal(undated.due_time, null);
  assert.equal(undated.recurrence, null);
  assert.equal(undated.reminder_minutes, null);
});

test("checklist items get ids, empty ones and duplicate labels are dropped", () => {
  const fields = draftFields(
    draft({
      checklist: [
        { title: "Find the number", completed: false },
        { title: "  ", completed: false },
      ],
      labels: ["health", "health", " "],
      priority: 9,
    }),
    options,
  );
  assert.equal(fields.checklist.length, 1);
  assert.match(fields.checklist[0].id, /^id\d+$/);
  assert.deepEqual(fields.labels, ["health"]);
  assert.equal(fields.priority, 4);
});
