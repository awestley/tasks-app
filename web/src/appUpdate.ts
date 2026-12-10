// Notices a new deploy of the web app and moves the page onto it. Vite names every built file in assets/
// by its content, so the scripts and styles index.html loads identify the build. The page compares the
// list it was loaded with against the one the server sends now, and reloads when nobody is using it.
// The iPhone and Mac apps load this web app, so a deploy updates them the same way.

/** No pointer or key input for this long counts as nobody using the page. */
export const IDLE_MS = 60_000;
const FIRST_CHECK_MS = 15_000;
const CHECK_EVERY_MS = 2 * 60_000;
/** Coming back to the page checks again, but not more often than this. */
const RECHECK_MS = 30_000;

/** The build file a URL names, as "assets/<file>", or null for anything outside assets/. */
export function assetPath(url: string): string | null {
  const match = /(?:^|\/)(assets\/[^?#]+)/.exec(url);
  return match ? match[1] : null;
}

const sorted = (paths: (string | null)[]) =>
  Array.from(new Set(paths.filter((p): p is string => !!p))).sort();

function attributes(tag: string): Record<string, string> {
  const result: Record<string, string> = {};
  const pattern =
    /([^\s=/>"']+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?/g;
  for (const m of tag.matchAll(pattern))
    result[m[1].toLowerCase()] = m[2] ?? m[3] ?? m[4] ?? "";
  return result;
}

/** The module scripts and stylesheets under assets/ that an HTML document loads, sorted. */
export function assetsInHtml(html: string): string[] {
  const found: (string | null)[] = [];
  for (const m of html
    .replace(/<!--[\s\S]*?-->/g, "")
    .matchAll(/<(script|link)\b([^>]*)>/gi)) {
    const attrs = attributes(m[2]);
    if (m[1].toLowerCase() === "script") {
      if (attrs.type === "module" && attrs.src) found.push(assetPath(attrs.src));
    } else if (
      attrs.href &&
      (attrs.rel ?? "").toLowerCase().split(/\s+/).includes("stylesheet")
    )
      found.push(assetPath(attrs.href));
  }
  return sorted(found);
}

/** The same list for the document this page was loaded as. Read it at startup, before code adds styles. */
export function assetsInDocument(doc: Document): string[] {
  const scripts = Array.from(
    doc.querySelectorAll<HTMLScriptElement>('script[type="module"][src]'),
    (s) => assetPath(s.getAttribute("src") ?? ""),
  );
  const styles = Array.from(
    doc.querySelectorAll<HTMLLinkElement>('link[rel~="stylesheet"][href]'),
    (l) => assetPath(l.getAttribute("href") ?? ""),
  );
  return sorted([...scripts, ...styles]);
}

/** Whether the server's page is a different build. A page without build files says nothing. */
export function isNewBuild(current: string[], served: string[]): boolean {
  if (!current.length || !served.length) return false;
  return (
    current.length !== served.length || current.some((p, i) => p !== served[i])
  );
}

export type Activity = {
  /** The page is not on screen. */
  hidden: boolean;
  /** Time since the last pointer or key input. */
  idleMs: number;
  /** A text field or editable element has focus. */
  editing: boolean;
  /** A dialog, menu or sheet is open. */
  dialogOpen: boolean;
};

/** Reload on its own only when that interrupts nobody; otherwise offer it. */
export function reloadsOnItsOwn(activity: Activity): boolean {
  if (activity.hidden) return true;
  return (
    activity.idleMs >= IDLE_MS && !activity.editing && !activity.dialogOpen
  );
}

const NOT_TYPING = new Set([
  "button",
  "checkbox",
  "color",
  "file",
  "image",
  "radio",
  "range",
  "reset",
  "submit",
]);
function editing(element: Element | null): boolean {
  if (!element) return false;
  if (element instanceof HTMLTextAreaElement) return true;
  if (element instanceof HTMLInputElement)
    return !NOT_TYPING.has(element.type);
  return element instanceof HTMLElement && element.isContentEditable;
}
const OPEN_DIALOGS =
  'dialog[open], [role="dialog"], [role="menu"], [aria-modal="true"], .modal-backdrop, .quick-add-box.is-sheet, .app-shell.has-detail';

/* ---------- running it ---------- */

let ready = false;
let dismissed = false;
let reloading = false;
let lastInput = Date.now();
let beforeReload: () => boolean | Promise<boolean> = () => true;
const listeners = new Set<() => void>();
const changed = () => listeners.forEach((fn) => fn());

export const subscribeUpdate = (fn: () => void) => {
  listeners.add(fn);
  return () => {
    listeners.delete(fn);
  };
};
/** Whether to show the update notice: an update is ready and the notice was not dismissed. */
export const updateNotice = () => ready && !dismissed;
export function dismissUpdate() {
  dismissed = true;
  changed();
}

/** Loads the new build, once anything not yet saved is safe. */
export async function applyUpdate() {
  if (reloading) return;
  reloading = true;
  try {
    if (await beforeReload()) {
      location.reload();
      return;
    }
  } catch {
    /* not safe to reload */
  }
  reloading = false;
}

function activity(): Activity {
  return {
    hidden: document.visibilityState === "hidden",
    idleMs: Date.now() - lastInput,
    editing: editing(document.activeElement),
    dialogOpen: !!document.querySelector(OPEN_DIALOGS),
  };
}

function consider() {
  if (!ready) return;
  if (reloadsOnItsOwn(activity())) applyUpdate();
  else changed();
}

/**
 * Starts watching for new deploys. Does nothing without built files (the Vite development server).
 * beforeReload makes unsent changes safe and says whether reloading would lose any.
 */
export function startAppUpdate(options: {
  beforeReload?: () => boolean | Promise<boolean>;
} = {}) {
  const current = assetsInDocument(document);
  if (!current.length) return;
  if (options.beforeReload) beforeReload = options.beforeReload;
  let lastCheck = 0;
  let checking = false;
  const check = async () => {
    if (ready) return consider();
    if (checking) return;
    checking = true;
    lastCheck = Date.now();
    try {
      // The 503 sent while a new server takes over, or an offline copy, is not an answer.
      const response = await fetch("./", {
        cache: "no-store",
        credentials: "same-origin",
      });
      if (response.status !== 200) return;
      if (isNewBuild(current, assetsInHtml(await response.text()))) {
        ready = true;
        consider();
      }
    } catch {
      /* offline: try again later */
    } finally {
      checking = false;
    }
  };
  const input = () => {
    lastInput = Date.now();
  };
  for (const type of ["pointerdown", "pointermove", "keydown", "wheel"])
    addEventListener(type, input, { capture: true, passive: true });
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") {
      if (ready) applyUpdate();
    } else if (Date.now() - lastCheck >= RECHECK_MS) check();
  });
  addEventListener("online", () => check());
  setTimeout(check, FIRST_CHECK_MS);
  setInterval(check, CHECK_EVERY_MS);
}
