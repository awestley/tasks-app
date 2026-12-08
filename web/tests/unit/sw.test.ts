// Runs the service worker's fetch handling against fake caches and a fake network.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const ORIGIN = "https://example.test";
const SCOPE = ORIGIN + "/apps/tasks/";
const source = readFileSync(
  new URL("../../public/sw.js", import.meta.url),
  "utf8",
);

type Request = {
  url: string;
  method: string;
  headers: Record<string, string>;
  body?: string;
};

function worker(
  network: (url: string, init?: RequestInit) => Response | null,
  scope = SCOPE,
) {
  const stored = new Map<string, Response>();
  const key = (r: string | { url: string }) =>
    typeof r === "string" ? r : r.url;
  const cache = {
    put: async (r: string | { url: string }, res: Response) => {
      stored.delete(key(r));
      stored.set(key(r), res);
    },
    keys: async () => [...stored.keys()].map((url) => ({ url })),
    delete: async (r: { url: string }) => stored.delete(r.url),
    addAll: async () => {},
  };
  const handlers: Record<string, (event: unknown) => void> = {};
  const shown: { title: string; options: Record<string, any> }[] = [];
  const requests: Request[] = [];
  const messages: unknown[] = [];
  const opened: string[] = [];
  // One open window of the app: opening a URL navigates it.
  const window = {
    url: ORIGIN + "/",
    frameType: "top-level",
    postMessage: (m: unknown) => messages.push(m),
    navigate: async (url: string) => opened.push(url),
    focus: async () => {},
  };
  const clients = {
    matchAll: async () => [window],
    openWindow: async (url: string) => opened.push(url),
  };
  vm.runInNewContext(source, {
    self: {
      addEventListener: (type: string, fn: (event: unknown) => void) =>
        (handlers[type] = fn),
      registration: {
        scope,
        showNotification: async (title: string, options: Record<string, any>) =>
          shown.push({ title, options }),
      },
      location: { origin: ORIGIN },
      clients,
    },
    clients,
    caches: {
      open: async () => cache,
      match: async (r: string | { url: string }) => stored.get(key(r))?.clone(),
    },
    fetch: async (request: string | { url: string }, init?: RequestInit) => {
      const url = typeof request === "string" ? request : request.url;
      if (init?.method && init.method !== "GET")
        requests.push({
          url,
          method: init.method,
          headers: { ...(init.headers as Record<string, string>) },
          body: init.body as string | undefined,
        });
      const response = network(url, init);
      if (!response) throw new TypeError("offline");
      return response;
    },
    Response,
    URL,
    Promise,
    JSON,
  });
  /** Runs an event handler and waits for the work it hands to waitUntil. */
  const dispatch = async (type: string, event: Record<string, unknown>) => {
    const waits: Promise<unknown>[] = [];
    handlers[type]({
      ...event,
      waitUntil: (p: Promise<unknown>) => waits.push(p),
    });
    await Promise.all(waits);
  };
  const push = (data: unknown) =>
    dispatch("push", { data: { json: () => data } });
  const click = (data: unknown, action = "") =>
    dispatch("notificationclick", {
      action,
      notification: { data, close: () => {} },
    });
  /** What the page receives for a request; undefined when the worker leaves it to the browser. */
  const get = async (path: string) => {
    let answer: Promise<Response> | undefined;
    const waits: Promise<unknown>[] = [];
    handlers.fetch({
      request: { url: scope + path, method: "GET", mode: "cors" },
      respondWith: (p: Promise<Response>) => (answer = p),
      waitUntil: (p: Promise<unknown>) => waits.push(p),
    });
    const response = await answer;
    await new Promise((resolve) => setTimeout(resolve));
    await Promise.all(waits);
    return response && (await response.clone().text());
  };
  return { get, stored, push, click, shown, requests, messages, opened };
}

test("embed.js comes from the network, with the cache as the offline copy", async () => {
  let body: string | null = "first deploy";
  const { get } = worker(() => (body ? new Response(body) : null));
  assert.equal(await get("embed.js"), "first deploy");
  body = "second deploy";
  assert.equal(await get("embed.js"), "second deploy");
  body = null;
  assert.equal(await get("embed.js"), "second deploy");
});

test("hashed files come from the cache once they are stored", async () => {
  let fetches = 0;
  const { get } = worker(() => {
    fetches++;
    return new Response("code");
  });
  assert.equal(await get("assets/App-abc.js"), "code");
  assert.equal(await get("assets/App-abc.js"), "code");
  assert.equal(fetches, 1);
});

test("old hashed files make way, and other files stay", async () => {
  const { get, stored } = worker(() => new Response("code"));
  await get("embed.js");
  for (let i = 0; i < 65; i++) await get(`assets/App-${i}.js`);
  const assets = [...stored.keys()].filter((u) => u.includes("/assets/"));
  assert.equal(assets.length, 60);
  assert.ok(assets.includes(SCOPE + "assets/App-64.js"));
  assert.ok(!assets.includes(SCOPE + "assets/App-0.js"));
  assert.ok(stored.has(SCOPE + "embed.js"));
});

test("task data is never cached", async () => {
  const { get, stored } = worker(() => new Response("[]"));
  assert.equal(await get("api/v1/tasks"), undefined);
  assert.equal(stored.size, 0);
});

/** Values made inside the worker's context have its prototypes; compare them as plain data. */
const plain = (value: unknown) => JSON.parse(JSON.stringify(value));

const startCheck = {
  title: "Start: Write the outline",
  body: "Your next step is due now.",
  task_id: "t1",
  kind: "start",
  tag: "followup-f1",
  url: "/?task=t1",
  actions: false,
  category: "FOLLOWUP_START",
  followup_id: "f1",
};

test("a start check offers Done, Not today and Started", async () => {
  const { push, shown } = worker(() => new Response("{}"));
  await push(startCheck);
  assert.equal(shown.length, 1);
  const { options } = shown[0];
  assert.deepEqual(
    plain(options.actions).map((a: { action: string; title: string }) => [
      a.action,
      a.title,
    ]),
    [
      ["done", "Done"],
      ["not_today", "Not today"],
      ["started", "Started"],
    ],
  );
  assert.equal(options.data.followup_id, "f1");
  assert.equal(options.data.task_id, "t1");
  assert.equal(options.data.kind, "start");
});

test("other follow-ups and summaries show no actions", async () => {
  const { push, shown } = worker(() => new Response("{}"));
  await push({ ...startCheck, kind: "stuck", category: "FOLLOWUP_OPEN" });
  await push({
    title: "Today",
    kind: "summary",
    task_id: null,
    actions: false,
    category: "TASK_SUMMARY",
  });
  assert.equal(shown[0].options.actions, undefined);
  assert.equal(shown[1].options.actions, undefined);
});

test("reminders keep Complete and Snooze", async () => {
  const { push, shown } = worker(() => new Response("{}"));
  await push({
    title: "Call",
    task_id: "t2",
    kind: "reminder",
    actions: true,
    category: "TASK_REMINDER",
  });
  assert.deepEqual(
    plain(shown[0].options.actions).map((a: { action: string }) => a.action),
    ["complete", "snooze"],
  );
  assert.equal(shown[0].options.data.followup_id, null);
});

test("Done answers the follow-up and tells the app", async () => {
  const { click, requests, messages, opened } = worker(
    () => new Response("{}"),
  );
  await click({ task_id: "t1", followup_id: "f1", kind: "start" }, "done");
  assert.equal(requests.length, 1);
  assert.equal(requests[0].url, SCOPE + "api/v1/followups/f1/answer");
  assert.equal(requests[0].method, "POST");
  assert.equal(requests[0].headers["X-Tasks-Client"], "web");
  assert.deepEqual(JSON.parse(requests[0].body!), { answer: "done" });
  assert.deepEqual(plain(messages), [{ type: "tasks-changed" }]);
  assert.deepEqual(opened, []);
});

test("an answer that fails opens the task", async () => {
  const { click, messages, opened } = worker(
    () => new Response("{}", { status: 401 }),
  );
  await click({ task_id: "t1", followup_id: "f1", kind: "start" }, "not_today");
  assert.deepEqual(plain(messages), []);
  assert.deepEqual(opened, [
    ORIGIN + "/?open=" + encodeURIComponent("pc://tasks/task/t1"),
  ]);
});

test("clicking a check-in records it as opened and opens Today", async () => {
  const { click, requests, opened } = worker(() => new Response("{}"));
  await click({
    task_id: null,
    followup_id: "c1",
    kind: "checkin",
    url: "/?view=today&checkin=c1",
  });
  assert.equal(requests.length, 1);
  assert.equal(requests[0].url, SCOPE + "api/v1/followups/c1/answer");
  assert.deepEqual(JSON.parse(requests[0].body!), { answer: "opened" });
  // The test scope is inside the shell, whose root shows the day.
  assert.deepEqual(opened, [ORIGIN + "/"]);
});

test("a check-in opens even when recording it fails", async () => {
  const { click, opened } = worker(() => null);
  await click({ task_id: null, followup_id: "c1", kind: "checkin" });
  assert.deepEqual(opened, [ORIGIN + "/"]);
});

test("on its own, a check-in opens the check-in conversation", async () => {
  const { click, requests, opened } = worker(
    () => new Response("{}"),
    ORIGIN + "/",
  );
  await click({ task_id: null, followup_id: "c1", kind: "checkin" });
  assert.equal(requests[0].url, ORIGIN + "/api/v1/followups/c1/answer");
  assert.deepEqual(opened, [ORIGIN + "/?deepthink=checkin#/today"]);
});

test("the daily summary opens the check-in conversation too", async () => {
  const { click, requests, opened } = worker(() => null, ORIGIN + "/");
  await click({ task_id: null, kind: "summary" });
  assert.equal(requests.length, 0);
  assert.deepEqual(opened, [ORIGIN + "/?deepthink=checkin#/today"]);
});

test("on its own, a stuck follow-up opens the unstick conversation", async () => {
  const { click, requests, opened } = worker(
    () => new Response("{}"),
    ORIGIN + "/",
  );
  await click({ task_id: "t1", followup_id: "s1", kind: "stuck" });
  assert.deepEqual(JSON.parse(requests[0].body!), { answer: "opened" });
  assert.deepEqual(opened, [ORIGIN + "/?deepthink=unstick&task=t1"]);
});

test("in the shell, a stuck follow-up opens its task in a column", async () => {
  const { click, opened } = worker(() => new Response("{}"));
  await click({ task_id: "t1", followup_id: "s1", kind: "stuck" });
  assert.deepEqual(opened, [
    ORIGIN + "/?open=" + encodeURIComponent("pc://tasks/task/t1"),
  ]);
});

test("the server's open field says where a tap goes", async () => {
  const { click, opened } = worker(() => new Response("{}"), ORIGIN + "/");
  await click({
    task_id: "t2",
    followup_id: "s2",
    kind: "stuck",
    open: { conversation: "unstick", task_id: "t2" },
  });
  await click({
    task_id: "t3",
    followup_id: "a2",
    kind: "almost",
    open: { project_id: "p2" },
  });
  assert.deepEqual(opened, [
    ORIGIN + "/?deepthink=unstick&task=t2",
    ORIGIN + "/#/project/p2",
  ]);
});

test("an almost done follow-up opens the goal", async () => {
  const { click, opened } = worker(() => new Response("{}"), ORIGIN + "/");
  await click({
    task_id: "t1",
    project_id: "p1",
    followup_id: "a1",
    kind: "almost",
  });
  assert.deepEqual(opened, [ORIGIN + "/#/project/p1"]);
});
