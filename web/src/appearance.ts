// Appearance: follow the system, or keep the app light or dark. Saved per browser.
// In the shell the shell's theme wins, so the saved choice only applies when the app runs on its own.
import { applyTheme as glassiveApplyTheme } from "@awestley/glassive";

export type Appearance = "system" | "light" | "dark";
const KEY = "tasks.appearance";

export function appearance(): Appearance {
  try {
    const v = localStorage.getItem(KEY);
    return v === "light" || v === "dark" ? v : "system";
  } catch {
    return "system";
  }
}

type Theme = Parameters<typeof glassiveApplyTheme>[0];
let last: { theme: Theme; root?: HTMLElement; win?: Window } | null = null;

const hosted = (win: Window) => {
  try {
    return win.parent !== win;
  } catch {
    return true;
  }
};

/** Glassive's applyTheme, with the saved appearance in place of the mode when standalone. */
export function applyTheme(theme: Theme, root?: HTMLElement, win?: Window) {
  last = { theme, root, win };
  const w = win ?? window;
  const choice = appearance();
  const forced = !hosted(w) && choice !== "system";
  const applied = glassiveApplyTheme(
    forced ? { ...theme, mode: choice } : theme,
    root,
    win,
  );
  syncThemeColor(w.document, forced ? choice : null);
  return applied;
}

// The browser bar color. index.html gives one per system appearance; a forced choice uses its own.
const BAR = { light: "#ffffff", dark: "#1e1e1e" };
function syncThemeColor(doc: Document, forced: "light" | "dark" | null) {
  doc
    .querySelectorAll<HTMLMetaElement>('meta[name="theme-color"]')
    .forEach((meta) => {
      const own = meta.media.includes("dark") ? BAR.dark : BAR.light;
      meta.content = forced ? BAR[forced] : own;
    });
}

export function setAppearance(next: Appearance) {
  try {
    if (next === "system") localStorage.removeItem(KEY);
    else localStorage.setItem(KEY, next);
  } catch {
    /* storage blocked: applies for this page only */
  }
  if (last) applyTheme(last.theme, last.root, last.win);
  else applyTheme({ mode: "system" });
}
