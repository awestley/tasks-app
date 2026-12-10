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
  | "disablePush"
  | "dragWindow"
  | "zoomWindow";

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
  if (native.platform === "macos") followTitleBar();
}

/** Controls take their own clicks; everything else in the title bar moves the window. */
const CONTROLS =
  'button, a[href], input, textarea, select, label, summary, [contenteditable=""], [contenteditable="true"], ' +
  '[role="button"], [role="radio"], [role="checkbox"], [role="switch"], [role="tab"], [role="menuitem"], ' +
  '[role="option"], [role="slider"], [role="textbox"], [role="combobox"], [role="dialog"], [role="menu"]';

/**
 * Whether a press here should move the Mac window, as a title bar does: the strip under the traffic
 * lights (the top `top` pixels) and the bars that line up with it, but never a control in them. The
 * Mac app has no title bar of its own over the page, so a control anywhere keeps working.
 */
export function movesWindow(target: Element | null, y: number, top: number) {
  if (!target || target.closest(CONTROLS)) return false;
  return y < top || !!target.closest(".topbar, .sidebar-top");
}

function followTitleBar() {
  const top = () =>
    parseFloat(
      getComputedStyle(document.documentElement).getPropertyValue(
        "--native-top",
      ),
    ) || 0;
  // Capture, so a handler that stops the event cannot leave the window stuck.
  window.addEventListener(
    "mousedown",
    (e) => {
      if (e.button !== 0 || e.detail > 1) return;
      if (movesWindow(e.target as Element, e.clientY, top()))
        tell("dragWindow");
    },
    true,
  );
  window.addEventListener(
    "dblclick",
    (e) => {
      if (movesWindow(e.target as Element, e.clientY, top()))
        tell("zoomWindow");
    },
    true,
  );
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
