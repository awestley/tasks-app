import { test } from "node:test";
import assert from "node:assert/strict";
import {
  assetPath,
  assetsInHtml,
  IDLE_MS,
  isNewBuild,
  reloadsOnItsOwn,
} from "../../src/appUpdate.ts";
import { throttle } from "../../src/native.ts";

const page = (script: string, style: string) => `<!doctype html>
<html><head>
  <!-- <script type="module" src="./assets/old-zzz.js"></script> -->
  <link rel="icon" href="./favicon.svg">
  <link rel="modulepreload" href="./assets/vendor-aaa.js">
  <script type="module" crossorigin src="./assets/${script}"></script>
  <link rel="stylesheet" crossorigin href="./assets/${style}">
</head><body><div id="root"></div></body></html>`;

test("names build files by their path under assets/", () => {
  assert.equal(assetPath("./assets/index-abc.js"), "assets/index-abc.js");
  assert.equal(
    assetPath("https://tasks.example.com/apps/tasks/assets/index-abc.css?v=1"),
    "assets/index-abc.css",
  );
  assert.equal(assetPath("./favicon.svg"), null);
  assert.equal(assetPath("/src/main.tsx"), null);
});

test("lists the scripts and stylesheets a page loads, ignoring comments and preloads", () => {
  assert.deepEqual(assetsInHtml(page("index-abc.js", "index-def.css")), [
    "assets/index-abc.js",
    "assets/index-def.css",
  ]);
  // The Vite development server loads sources, not build files.
  assert.deepEqual(
    assetsInHtml('<script type="module" src="/src/main.tsx"></script>'),
    [],
  );
});

test("a different script or stylesheet is a new build", () => {
  const current = assetsInHtml(page("index-abc.js", "index-def.css"));
  assert.equal(isNewBuild(current, assetsInHtml(page("index-abc.js", "index-def.css"))), false);
  assert.equal(isNewBuild(current, assetsInHtml(page("index-xyz.js", "index-def.css"))), true);
  assert.equal(isNewBuild(current, assetsInHtml(page("index-abc.js", "index-new.css"))), true);
  // A page with no build files (an error page, the development server) says nothing.
  assert.equal(isNewBuild(current, []), false);
  assert.equal(isNewBuild([], current), false);
});

test("reloads by itself only when that interrupts nobody", () => {
  const idle = { hidden: false, idleMs: IDLE_MS, editing: false, dialogOpen: false };
  assert.equal(reloadsOnItsOwn(idle), true);
  assert.equal(reloadsOnItsOwn({ ...idle, idleMs: IDLE_MS - 1 }), false);
  assert.equal(reloadsOnItsOwn({ ...idle, editing: true }), false);
  assert.equal(reloadsOnItsOwn({ ...idle, dialogOpen: true }), false);
  // A page nobody can see reloads even mid-edit: the outbox keeps the changes.
  assert.equal(
    reloadsOnItsOwn({ hidden: true, idleMs: 0, editing: true, dialogOpen: true }),
    true,
  );
});

test("tells the app about changes at most once per interval", async () => {
  let now = 0;
  let calls = 0;
  const changed = throttle(() => calls++, 50, () => now);
  changed();
  assert.equal(calls, 1);
  changed();
  changed();
  assert.equal(calls, 1);
  now = 50;
  await new Promise((resolve) => setTimeout(resolve, 70));
  assert.equal(calls, 2);
});
