// The iPhone and Mac apps show this web app in a web view (apple/Tasks/Shell.swift). Before any page script
// runs they add window.tasksNative; this module then marks <html> with native-app and native-<platform> and
// sets --native-top, the height the title bar or status bar covers. Each call returns a promise of the app's
// reply, or rejects with an Error whose message can be shown as it is.

export type NativeOp =
  | "signIn"
  | "signedOut"
  | "changed"
  | "pushState"
  | "enablePush"
  | "disablePush";

/** This device's notifications, as the app sees them. status is short text to show. */
export type NativePushState = {
  available: boolean;
  enabled: boolean;
  status: string;
};

export type TasksNative = {
  platform: "ios" | "macos";
  appVersion: string;
  /** CSS length the Mac title bar or the iPad status bar covers, such as "28px". */
  top: string;
  call: (op: NativeOp, body?: Record<string, unknown>) => Promise<unknown>;
};

declare global {
  interface Window {
    tasksNative?: TasksNative;
  }
}

export const native: TasksNative | null =
  typeof window === "undefined" ? null : (window.tasksNative ?? null);

if (native) {
  const root = document.documentElement;
  root.classList.add("native-app", `native-${native.platform}`);
  root.style.setProperty("--native-top", native.top || "0px");
}

/** Calls the app and ignores failures, for messages that only inform it. */
export function tell(op: NativeOp, body?: Record<string, unknown>) {
  if (!native) return;
  try {
    native.call(op, body).catch(() => {});
  } catch {
    /* the app went away */
  }
}

/** The page came back from a failed handoff (/auth/web-handoff redirects to ?auth_error=1). Read before
 * boot() takes it out of the address. Asking again by itself could loop, so the page waits for a tap. */
export const handoffFailed =
  !!native && new URLSearchParams(location.search).has("auth_error");

let askedToSignIn = false;
/** Signed out in this page on purpose; the app shows its own sign-in, so the page does not ask for one. */
let signedOutHere = false;

/** Asks the app to sign this page in, once per page load. Rejects with the app's message. */
export async function nativeSignIn(again = false): Promise<void> {
  if (!native || signedOutHere || (askedToSignIn && !again)) return;
  askedToSignIn = true;
  await native.call("signIn");
}

/** After signing out or deleting the account here, so the app signs out too. */
export function nativeSignedOut() {
  if (!native) return;
  signedOutHere = true;
  tell("signedOut");
}

/**
 * Runs fn at most once every interval: at once when the last run is long enough ago, otherwise once at
 * the end of the interval for all calls made meanwhile.
 */
export function throttle(
  fn: () => void,
  interval: number,
  clock: () => number = Date.now,
) {
  let last = -Infinity;
  let timer: ReturnType<typeof setTimeout> | undefined;
  return () => {
    if (timer !== undefined) return;
    const wait = last + interval - clock();
    if (wait <= 0) {
      last = clock();
      fn();
      return;
    }
    timer = setTimeout(() => {
      timer = undefined;
      last = clock();
      fn();
    }, wait);
  };
}

export const CHANGED_EVERY_MS = 5000;
