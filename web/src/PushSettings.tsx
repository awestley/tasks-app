import { useEffect, useState } from "react";
import { api, localDate, type Task } from "./api";
import { isWaiting } from "./goals";

type Device = { id: string; kind: string; name: string };
type Config = { web_enabled: boolean; vapid_public_key: string | null };
type FollowUpKind = "start" | "stuck" | "almost" | "checkin";
type FollowUpState = { on: boolean; paused: boolean; paused_at: string | null };
type Preferences = {
  summary_time: string | null;
  summary_zone: string;
  overdue_minutes: number | null;
  time_sensitive_priority: number;
  checkin_time: string | null;
  followups: Partial<Record<FollowUpKind, FollowUpState>>;
  /** Read-only: follow-ups are sent from planning phase 3. */
  followups_active: boolean;
};
/** What a save may change. Follow-up kinds take only on, and paused: false to resume. */
type PreferencesChange = Partial<
  Pick<
    Preferences,
    | "summary_time"
    | "overdue_minutes"
    | "time_sensitive_priority"
    | "checkin_time"
  >
> & {
  followups?: Partial<Record<FollowUpKind, { on: boolean; paused?: false }>>;
};
const FOLLOWUP_KINDS: { kind: FollowUpKind; label: string }[] = [
  { kind: "start", label: "Start checks" },
  { kind: "stuck", label: "Stuck tasks" },
  { kind: "almost", label: "Almost done" },
];

/** What was last sent to the service worker, so an unchanged list sends nothing. */
let lastSent = "";

/** Removes this browser's notifications for tasks that are no longer open, and updates the app badge.
 * Only where this browser may show notifications; otherwise there is nothing to remove. */
export function clearStaleNotifications(tasks: Task[], planning = false) {
  if (!("serviceWorker" in navigator) || !("Notification" in window)) return;
  if (Notification.permission !== "granted") return;
  const open = tasks.filter((t) => !t.completed);
  const today = localDate();
  const message = {
    type: "open-tasks",
    ids: open.map((t) => t.id),
    // Like Today's count: with plans shown, waiting tasks stay out of it.
    badge: open.filter(
      (t) => t.due_date && t.due_date <= today && !(planning && isWaiting(t)),
    ).length,
  };
  const key = JSON.stringify(message);
  const worker = navigator.serviceWorker.controller;
  if (!worker || key === lastSent) return;
  lastSent = key;
  worker.postMessage(message);
}

export function NotificationPreferences() {
  const [value, setValue] = useState<Preferences>();
  const [error, setError] = useState("");
  useEffect(() => {
    api<Preferences>("/notifications/settings")
      .then(setValue)
      .catch((e) => setError(e.message));
  }, []);
  const save = (change: PreferencesChange) => {
    if (!value) return;
    const summary_zone = Intl.DateTimeFormat().resolvedOptions().timeZone;
    const followups = { ...value.followups };
    for (const [name, state] of Object.entries(change.followups ?? {})) {
      const kind = name as FollowUpKind;
      const resume = state.paused === false;
      followups[kind] = {
        on: state.on,
        paused: !resume && !!followups[kind]?.paused,
        paused_at: resume ? null : (followups[kind]?.paused_at ?? null),
      };
    }
    setValue({ ...value, ...change, summary_zone, followups });
    setError("");
    // Check-in time and follow-ups keep their saved values when left out, so only changes are sent.
    // followups_active is read-only, and the server refuses fields it does not take.
    api<Preferences>("/notifications/settings", "PUT", {
      summary_time: value.summary_time,
      overdue_minutes: value.overdue_minutes,
      time_sensitive_priority: value.time_sensitive_priority,
      ...change,
      summary_zone,
    })
      .then(setValue)
      .catch((e) => setError(e.message));
  };
  if (!value) return error ? <p className="error-text">{error}</p> : null;
  const followups = value.followups ?? {};
  const checkinOn =
    (followups.checkin?.on ?? true) && value.checkin_time !== null;
  const paused = (kind: FollowUpKind) =>
    followups[kind]?.paused && (
      <p className="muted followup-paused">
        Paused after 3 unanswered{" "}
        <button
          type="button"
          className="secondary"
          onClick={() =>
            save({ followups: { [kind]: { on: true, paused: false } } })
          }
        >
          Resume
        </button>
      </p>
    );
  return (
    <div className="notification-preferences">
      <label className="check">
        <input
          type="checkbox"
          checked={value.summary_time !== null}
          onChange={(e) =>
            save({ summary_time: e.target.checked ? "08:00" : null })
          }
        />
        Morning summary
      </label>
      {value.summary_time !== null && (
        <label>
          Summary time
          <input
            type="time"
            aria-label="Summary time"
            value={value.summary_time}
            onChange={(e) =>
              e.target.value && save({ summary_time: e.target.value })
            }
          />
        </label>
      )}
      <label>
        Overdue follow-up
        <select
          aria-label="Overdue follow-up"
          value={value.overdue_minutes ?? ""}
          onChange={(e) =>
            save({
              overdue_minutes: e.target.value ? Number(e.target.value) : null,
            })
          }
        >
          <option value="">Off</option>
          <option value="30">30 minutes after</option>
          <option value="60">1 hour after</option>
          <option value="120">2 hours after</option>
          <option value="240">4 hours after</option>
        </select>
      </label>
      <label>
        Time Sensitive on Apple devices
        <select
          aria-label="Time Sensitive"
          value={value.time_sensitive_priority}
          onChange={(e) =>
            save({ time_sensitive_priority: Number(e.target.value) })
          }
        >
          <option value="1">Urgent</option>
          <option value="2">Urgent and high</option>
          <option value="0">Off</option>
        </select>
      </label>
      <p className="muted">
        The summary lists tasks due today and overdue, and is not sent when
        there are none. Follow-ups apply to tasks with a reminder. Settings
        apply to every device.
      </p>
      <fieldset className="followup-preferences">
        <legend>Follow-ups</legend>
        {!value.followups_active && (
          <p className="muted">Follow-ups start in planning phase 3.</p>
        )}
        <label className="check">
          <input
            type="checkbox"
            checked={checkinOn}
            onChange={(e) =>
              save(
                e.target.checked
                  ? {
                      checkin_time: value.checkin_time ?? "17:00",
                      followups: { checkin: { on: true } },
                    }
                  : {
                      checkin_time: null,
                      followups: { checkin: { on: false } },
                    },
              )
            }
          />
          Daily check-in
        </label>
        {checkinOn && (
          <label>
            Check-in time
            <input
              type="time"
              aria-label="Check-in time"
              value={value.checkin_time ?? ""}
              onChange={(e) =>
                e.target.value && save({ checkin_time: e.target.value })
              }
            />
          </label>
        )}
        {checkinOn && paused("checkin")}
        {FOLLOWUP_KINDS.map(({ kind, label }) => (
          <div className="followup-kind" key={kind}>
            <label className="check">
              <input
                type="checkbox"
                checked={followups[kind]?.on ?? true}
                onChange={(e) =>
                  save({ followups: { [kind]: { on: e.target.checked } } })
                }
              />
              {label}
            </label>
            {(followups[kind]?.on ?? true) && paused(kind)}
          </div>
        ))}
      </fieldset>
      {error && (
        <p role="alert" className="error-text">
          {error}
        </p>
      )}
    </div>
  );
}

export async function disableBrowserPush() {
  const id = localStorage.getItem("tasks-push-id");
  if (id) {
    try {
      await api("/push/subscriptions/" + id, "DELETE");
    } catch (error) {
      // 404: already removed. 401: the session ended, and unsubscribing below still retires this endpoint.
      const status = (error as { status?: number }).status;
      if (status !== 404 && status !== 401) throw error;
    }
  }
  if ("serviceWorker" in navigator) {
    const registration = await navigator.serviceWorker.getRegistration("./");
    await (await registration?.pushManager.getSubscription())?.unsubscribe();
  }
  localStorage.removeItem("tasks-push-id");
}

export function PushSettings() {
  const [config, setConfig] = useState<Config>();
  const [devices, setDevices] = useState<Device[]>([]);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const supported =
    "serviceWorker" in navigator &&
    "PushManager" in window &&
    "Notification" in window;
  const load = async () => {
    const [nextConfig, nextDevices] = await Promise.all([
      api<Config>("/push/config"),
      api<Device[]>("/push/subscriptions"),
    ]);
    setConfig(nextConfig);
    setDevices(nextDevices);
  };
  useEffect(() => {
    load().catch((e) => setError(e.message));
  }, []);
  const perform = async (action: () => Promise<void>) => {
    setBusy(true);
    setError("");
    try {
      await action();
      await load();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(false);
    }
  };
  const enable = async () => {
    // Permission is requested only from the user's button press.
    if ((await Notification.requestPermission()) !== "granted")
      throw new Error(
        "Notifications are blocked. Allow them in browser settings to receive reminders.",
      );
    await navigator.serviceWorker.register("./sw.js");
    const registration = await navigator.serviceWorker.ready;
    const key = config!.vapid_public_key!.replace(/-/g, "+").replace(/_/g, "/");
    const bytes = Uint8Array.from(
      atob(key.padEnd(Math.ceil(key.length / 4) * 4, "=")),
      (c) => c.charCodeAt(0),
    );
    const subscription =
      (await registration.pushManager.getSubscription()) ||
      (await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: bytes,
      }));
    const data = subscription.toJSON();
    const result = await api<Device>("/push/subscriptions", "POST", {
      kind: "web",
      name: "This browser",
      endpoint: data.endpoint,
      ...data.keys,
    });
    localStorage.setItem("tasks-push-id", result.id);
  };
  return (
    <section className="push-settings">
      <h3>Reminders & notifications</h3>
      <p className="muted">
        Choose a due time and reminder when editing a task. Enable notifications
        on each device that should receive them.
      </p>
      {!supported ? (
        <p className="muted">
          This browser does not expose push notifications. On iPhone, add this
          app to your Home Screen and open it there.
        </p>
      ) : !config?.web_enabled ? (
        <p className="muted">
          Browser push needs to be configured on the server.
        </p>
      ) : (
        <button
          className="secondary"
          disabled={busy || Notification.permission === "denied"}
          onClick={() => perform(enable)}
        >
          Enable on this browser
        </button>
      )}
      {supported && Notification.permission === "denied" && (
        <p className="muted">Notifications are blocked in browser settings.</p>
      )}
      <NotificationPreferences />
      {devices.map((device) => (
        <div className="push-device" key={device.id}>
          <span>
            {device.name} ({device.kind === "web" ? "browser" : "Apple"})
          </span>
          <button
            className="secondary"
            disabled={busy}
            onClick={() =>
              perform(async () => {
                if (device.id === localStorage.getItem("tasks-push-id"))
                  await disableBrowserPush();
                else await api("/push/subscriptions/" + device.id, "DELETE");
              })
            }
          >
            Disable
          </button>
        </div>
      ))}
      {error && (
        <p role="alert" className="error-text">
          {error}
        </p>
      )}
    </section>
  );
}
