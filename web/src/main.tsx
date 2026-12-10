// Entry for the full app (index.html). The companion box uses companion-main.tsx with the same App.
import React from "react";
import { createRoot } from "react-dom/client";
import "@awestley/glassive/tokens.css";
import "@awestley/glassive/accent.css";
import "@awestley/glassive/glassive.css";
import "./glassive-app.css";
import "./clean.css";
import "./clean-bridge.css";
import "./style.css";
import "./phone.css";
import "./native.css";
import { applyTheme } from "./appearance";
import { PcProvider } from "@awestley/pc-runtime/react";
import { App } from "./App";
import * as S from "./store";
import { startAppUpdate } from "./appUpdate";
import { CHANGED_EVERY_MS, native, tell, throttle } from "./native";

// Before anything renders, while the document still lists only the build's own files.
startAppUpdate({
  beforeReload: async () => {
    if (S.persistOutbox()) return true;
    await S.settled();
    return S.persistOutbox();
  },
});
if (native) {
  // The app refreshes Spotlight, the badge and alarms from the server when tasks change.
  const changed = throttle(() => tell("changed"), CHANGED_EVERY_MS);
  let seen = S.getState();
  S.watch(() => {
    const next = S.getState();
    if (next.tasks === seen.tasks && next.projects === seen.projects) return;
    seen = next;
    if (next.user) changed();
  });
}

createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <PcProvider app="tasks" applyTheme={applyTheme}>
      <App />
    </PcProvider>
  </React.StrictMode>,
);
