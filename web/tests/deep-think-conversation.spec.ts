// The deep think conversation on the web: opened from a project, a stuck task and the check-in, with
// quick replies, the confidence scale, Copy, Changed lines with Undo, and the Plan column applied with
// "Add N tasks". The assistant is stood in for here with the conversation API contract
// (docs/deep-think-ui.md); the tasks and projects are real.
import { test, expect, type Page, type Route } from "@playwright/test";

/** Set DEEP_THINK_SCREENSHOTS to a folder to keep pictures of the conversation in light and dark. */
const shots = process.env.DEEP_THINK_SCREENSHOTS;

const localDate = (offset = 0) => {
  const d = new Date();
  d.setDate(d.getDate() + offset);
  return [
    d.getFullYear(),
    String(d.getMonth() + 1).padStart(2, "0"),
    String(d.getDate()).padStart(2, "0"),
  ].join("-");
};

async function signIn(page: Page) {
  await page.goto("/");
  await page.getByRole("button", { name: /Open local workspace/ }).click();
  await expect(
    page.getByRole("heading", { name: "Today", exact: true }),
  ).toBeVisible();
}

async function call<T>(
  page: Page,
  method: "get" | "post" | "patch",
  path: string,
  data?: unknown,
): Promise<T> {
  const response = await page.request[method](`/api/v1${path}`, {
    data,
    headers: { Origin: new URL(page.url()).origin },
  });
  expect(response.ok(), `${method} ${path}: ${await response.text()}`).toBe(
    true,
  );
  return response.json();
}

type Reply = {
  text: string;
  choices?: string[];
  scale?: { min: number; max: number };
  copy_text?: string;
  changes?: { id: string; summary: string; undone: boolean }[];
  stage?: string | null;
  draft?: boolean;
};
type Conv = Record<string, any>;

/** A stand-in for the server's assistant: each message sent gets the next scripted reply. */
async function fakeAssistant(
  page: Page,
  scripts: Record<string, Reply[]>,
  options: { available?: boolean; draft?: Record<string, unknown> } = {},
) {
  const convs = new Map<string, Conv>();
  const pending = new Map<string, Reply>();
  const sent: { id: string; text: string }[] = [];
  const applied: unknown[] = [];
  const undone: string[] = [];
  let n = 0;
  const say = (conv: Conv, reply: Reply) => {
    conv.messages.push({
      id: `m${++n}`,
      role: "assistant",
      text: reply.text,
      created_at: new Date().toISOString(),
      choices: reply.choices ?? [],
      scale: reply.scale ?? null,
      copy_text: reply.copy_text ?? null,
      changes: reply.changes ?? [],
    });
    if (reply.stage !== undefined) conv.stage = reply.stage;
    if (reply.draft) conv.draft_id = "d1";
    conv.status = "your_turn";
    conv.updated_at = new Date().toISOString();
  };
  const json = (route: Route, body: unknown, status = 200) =>
    route.fulfill({ status, json: body });

  await page.route(/\/api\/v1\/agent$/, (route) =>
    json(route, { available: options.available ?? true, servers: [] }),
  );
  await page.route(/\/api\/v1\/(conversations|plans)/, async (route) => {
    const request = route.request();
    const path = new URL(request.url()).pathname.replace(/^.*\/api\/v1/, "");
    const method = request.method();
    const parts = path.split("/").filter(Boolean);
    if (parts[0] === "plans") {
      if (method === "POST" && parts[2] === "apply") {
        applied.push(request.postDataJSON());
        // The server ends a plan conversation with a short closing message once its plan is applied.
        for (const conv of convs.values())
          if (conv.draft_id === "d1")
            say(conv, {
              text: "The plan is in your list. You can close this.",
            });
        return json(route, {
          draft: options.draft,
          project: { id: "p-goal", name: "Taxes 2026" },
          created: [
            { id: "t-next", title: "List the missing documents" },
            { id: "t-final", title: "Submit the return" },
          ],
          deferred: [],
          next_task_id: "t-next",
        });
      }
      return json(route, options.draft);
    }
    if (parts.length === 1 && method === "GET")
      return json(
        route,
        [...convs.values()].filter((c) => c.status !== "closed"),
      );
    if (parts.length === 1 && method === "POST") {
      const body = request.postDataJSON();
      const open = [...convs.values()].find(
        (c) =>
          c.kind === body.kind &&
          c.status !== "closed" &&
          (c.task_id ?? null) === (body.task_id ?? null) &&
          (c.project_id ?? null) === (body.project_id ?? null),
      );
      if (open) return json(route, open);
      const conv: Conv = {
        id: `c${convs.size + 1}`,
        kind: body.kind,
        status: "your_turn",
        error: null,
        title: body.title ?? "",
        space: "personal",
        project_id: body.project_id ?? null,
        task_id: body.task_id ?? null,
        updated_at: new Date().toISOString(),
        stage: null,
        draft_id: null,
        messages: [],
        script: [...scripts[body.kind]],
      };
      say(conv, conv.script.shift());
      convs.set(conv.id, conv);
      return json(route, conv, 201);
    }
    const conv = convs.get(parts[1]);
    if (!conv) return json(route, { detail: "Not found" }, 404);
    if (method === "POST" && parts[2] === "messages") {
      const { text } = request.postDataJSON();
      sent.push({ id: conv.id, text });
      conv.messages.push({
        id: `m${++n}`,
        role: "you",
        text,
        created_at: new Date().toISOString(),
      });
      conv.status = "thinking";
      pending.set(conv.id, conv.script.shift());
      return json(route, conv, 202);
    }
    if (method === "POST" && parts[2] === "close") {
      conv.status = "closed";
      return json(route, conv);
    }
    if (method === "POST" && parts[2] === "changes") {
      undone.push(parts[3]);
      for (const m of conv.messages)
        for (const c of m.changes ?? []) if (c.id === parts[3]) c.undone = true;
      return json(route, conv);
    }
    // A poll: the reply is ready on the first one after a message.
    const reply = pending.get(conv.id);
    if (reply) {
      pending.delete(conv.id);
      say(conv, reply);
    }
    return json(route, conv);
  });
  return { sent, applied, undone, convs };
}

const draft = {
  id: "d1",
  kind: "deep_think",
  project_id: null as string | null,
  name: null,
  space: "personal",
  outcome: "The 2026 return is filed",
  why: "No late fee this year",
  confidence: 6,
  obstacle: "Finding the documents",
  assumptions: [],
  status: "open",
  created_at: "2026-12-08T12:00:00Z",
  applied_at: null,
  items: [
    ["final", "Submit the return", null, null],
    [
      "step",
      "List the missing documents",
      "After coffee on Saturday, I open the tax folder",
      20,
    ],
    ["step", "Email the bank for the 1099-INT", null, 10],
    ["step", "Book an hour with the accountant", null, 15],
    ["milestone", "Fill in the forms", null, null],
    ["milestone", "Review and sign", null, null],
  ].map(([kind, title, cue, effort], i) => ({
    id: `i${i}`,
    title,
    description: "",
    kind,
    milestone: null,
    due_date: null,
    due_time: null,
    cue,
    effort_minutes: effort,
    priority: 4,
    checklist: [],
    status: "proposed",
    task_id: null,
  })),
};

const planScript: Reply[] = [
  {
    text: "What will be true when this is finished?",
    choices: ["The return is filed", "The refund is in"],
    stage: "done",
  },
  {
    text: "Got it: the 2026 return is filed. Why does it matter, in a line? And is it something you want to do, or feel you should?",
    choices: ["Want to", "Feel I should"],
    stage: "why",
  },
  {
    text: "How sure are you that you will finish it?",
    scale: { min: 0, max: 10 },
    stage: "why",
  },
  {
    text: "A 6 is fine; the first step will be small. What is most likely to get in the way?",
    choices: [
      "Finding the documents",
      "Not knowing the rules",
      "Finding the time",
    ],
    stage: "obstacle",
  },
  {
    text: "Then the documents come first. I put a plan on the right: three small steps now, the forms later. Which step will you take first?",
    choices: ["List the missing documents", "Email the bank"],
    stage: "first_step",
    draft: true,
  },
];

async function stuckTask(page: Page, title: string) {
  let task = await call<{ id: string; version: number }>(
    page,
    "post",
    "/tasks",
    {
      id: crypto.randomUUID(),
      title,
      due_date: localDate(-3),
    },
  );
  for (let i = -2; i <= 0; i++)
    task = await call(page, "patch", `/tasks/${task.id}`, {
      due_date: localDate(i),
      version: task.version,
    });
  return task;
}

test.describe("deep think conversation", () => {
  test.use({ deviceScaleFactor: 2, colorScheme: "light" });

  test("plan a project: quick replies, scale, the Plan column and Add N tasks", async ({
    page,
  }) => {
    const errors: string[] = [];
    page.on("pageerror", (error) => errors.push(error.message));
    await signIn(page);
    const project = await call<{ id: string }>(page, "post", "/projects", {
      id: crypto.randomUUID(),
      name: `Taxes 2026 ${Date.now()}`,
      color: "#2563eb",
    });
    const fake = await fakeAssistant(page, { plan: planScript }, { draft });
    await page.goto(`/#/project/${project.id}`);

    await page.getByRole("button", { name: "Deep think" }).click();
    const panel = page.getByRole("dialog", { name: "Deep think" });
    await expect(panel).toContainText(
      "What will be true when this is finished?",
    );
    await expect(panel.locator(".think-stages .is-current")).toHaveText("Done");
    await expect(panel.locator(".think-plan-empty")).toHaveText(
      "The plan appears here as you talk.",
    );

    // A quick reply sends itself; the typing indicator shows until the reply.
    await panel.getByRole("button", { name: "The return is filed" }).click();
    await expect(panel.locator(".think-message.is-you")).toHaveText(
      "The return is filed",
    );
    await expect(panel.getByRole("button", { name: "Send" })).toBeDisabled();
    await expect(panel.locator(".think-stages .is-current")).toHaveText("Why");

    // Typed, with Enter.
    await panel.getByLabel("Message").fill("No late fee this year. Want to.");
    await panel.getByLabel("Message").press("Enter");
    await expect(
      panel.getByRole("group", { name: "Confidence" }),
    ).toBeVisible();
    await panel.getByRole("button", { name: "6", exact: true }).click();
    await expect(panel).toContainText("What is most likely to get in the way?");
    if (shots)
      await page.screenshot({ path: `${shots}/web-think-start-light.png` });
    await panel.getByRole("button", { name: "Finding the documents" }).click();

    // The plan arrives beside the conversation.
    const plan = panel.getByRole("complementary", { name: "Plan" });
    await expect(
      plan.getByRole("heading", { name: "Done when" }),
    ).toBeVisible();
    await expect(
      plan.getByRole("heading", { name: "Next steps" }),
    ).toBeVisible();
    await expect(plan.getByRole("heading", { name: "Later" })).toBeVisible();
    await expect(plan).toContainText(
      "After coffee on Saturday, I open the tax folder",
    );
    await expect(plan).toContainText("about 20 min (guess)");
    await expect(plan.locator(".think-next")).toHaveCount(1);
    await expect(
      plan.getByRole("button", { name: "Add 4 tasks" }),
    ).toBeVisible();
    await expect(plan).toContainText("New goal in Personal");
    if (shots) {
      await page.screenshot({ path: `${shots}/web-think-plan-light.png` });
      await page.emulateMedia({ colorScheme: "dark" });
      await page.waitForTimeout(400);
      await page.screenshot({ path: `${shots}/web-think-plan-dark.png` });
      await page.emulateMedia({ colorScheme: "light" });
    }

    // Leave one out, rename another, remove a third.
    await plan.getByLabel("Include Book an hour with the accountant").uncheck();
    await expect(
      plan.getByRole("button", { name: "Add 3 tasks" }),
    ).toBeVisible();
    const titles = plan.getByLabel("Title");
    await titles.nth(2).fill("Email the bank for both 1099s");
    await titles.nth(2).press("Enter");
    await expect(plan.locator(".think-edited")).toHaveCount(1);
    await plan.getByRole("button", { name: "Remove Review and sign" }).click();
    await expect(plan).not.toContainText("Review and sign");
    // Closing keeps the plan as edited.
    await page.keyboard.press("Escape");
    await expect(panel).toBeHidden();
    await page.getByRole("button", { name: "Resume deep think" }).click();
    await expect(
      plan.getByRole("button", { name: "Add 3 tasks" }),
    ).toBeVisible();
    await expect(plan).not.toContainText("Review and sign");

    await plan.getByRole("button", { name: "Add 3 tasks" }).click();
    await expect(page.locator(".toast")).toContainText(
      "Taxes 2026: goal set. Next: List the missing documents",
    );
    expect(fake.applied).toEqual([
      {
        decisions: [
          { item_id: "i0", decision: "accept" },
          { item_id: "i1", decision: "accept" },
          {
            item_id: "i2",
            decision: "edit",
            changes: { title: "Email the bank for both 1099s" },
          },
          { item_id: "i3", decision: "reject" },
          { item_id: "i4", decision: "accept" },
          { item_id: "i5", decision: "reject" },
        ],
        next_item_id: "i1",
      },
    ]);
    // The conversation stays open with a closing message; written items show as added.
    await expect(panel).toContainText(
      "The plan is in your list. You can close this.",
    );
    await expect(panel.getByLabel("Message")).toBeVisible();
    await panel.getByRole("button", { name: "Close deep think" }).click();
    await expect(panel).toBeHidden();
    expect(errors).toEqual([]);
  });

  test("an open conversation is resumed from its entry point", async ({
    page,
  }) => {
    await signIn(page);
    const project = await call<{ id: string }>(page, "post", "/projects", {
      id: crypto.randomUUID(),
      name: `Garage ${Date.now()}`,
      color: "#16a34a",
    });
    await fakeAssistant(page, { plan: planScript }, { draft });
    await page.goto(`/#/project/${project.id}`);
    await page.getByRole("button", { name: "Deep think" }).click();
    const panel = page.getByRole("dialog", { name: "Deep think" });
    await panel.getByRole("button", { name: "The return is filed" }).click();
    await expect(panel.locator(".think-stages .is-current")).toHaveText("Why");
    await page.keyboard.press("Escape");
    await expect(panel).toBeHidden();
    await page.getByRole("button", { name: "Resume deep think" }).click();
    await expect(panel.locator(".think-message.is-you")).toHaveText(
      "The return is filed",
    );
  });

  test("unstick from the chip: a draft to copy and a change to undo", async ({
    page,
  }) => {
    await signIn(page);
    const stamp = Date.now();
    await stuckTask(page, `Text Dana back ${stamp}`);
    const fake = await fakeAssistant(page, {
      unstick: [
        {
          text: "This has moved 3 times. What's the hard part?",
          choices: [
            "It's too big",
            "Not sure what to say",
            "It could take forever",
            "I just don't want to",
          ],
        },
        {
          text: "Here is a short version. Change anything, then send it yourself.",
          copy_text:
            "Hi Dana, sorry for the slow reply. Saturday works. Does 10 suit you?",
          choices: ["Set a cue for it", "That's all"],
        },
        {
          text: "Done. It shows on the task now.",
          changes: [
            {
              id: "ch1",
              summary: `set the cue "After dinner, I send it" on Text Dana back ${stamp}`,
              undone: false,
            },
          ],
        },
      ],
    });
    await page.reload();

    await page
      .locator(".task-row", { hasText: `Text Dana back ${stamp}` })
      .locator(".stuck-chip")
      .click();
    const panel = page.getByRole("dialog", { name: "Deep think" });
    await expect(panel).toContainText(
      "This has moved 3 times. What's the hard part?",
    );
    // No Plan column until there is a plan.
    await expect(
      panel.getByRole("complementary", { name: "Plan" }),
    ).toHaveCount(0);
    await expect(panel.locator(".think-stages")).toHaveCount(0);
    await panel.getByRole("button", { name: "Not sure what to say" }).click();
    await expect(panel.locator(".think-quote")).toContainText("Saturday works");
    await page.context().grantPermissions(["clipboard-write"]);
    await panel.getByRole("button", { name: "Copy" }).click();
    await expect(panel.getByRole("button", { name: "Copied" })).toBeVisible();
    await panel.getByRole("button", { name: "Set a cue for it" }).click();
    const change = panel.locator(".think-change");
    await expect(change).toContainText('Changed: set the cue "After dinner');
    if (shots) {
      await page.screenshot({ path: `${shots}/web-think-unstick-light.png` });
      await page.emulateMedia({ colorScheme: "dark" });
      await page.waitForTimeout(400);
      await page.screenshot({ path: `${shots}/web-think-unstick-dark.png` });
      await page.emulateMedia({ colorScheme: "light" });
    }
    await change.getByRole("button", { name: "Undo" }).click();
    await expect(change).toContainText("Undone");
    expect(fake.undone).toEqual(["ch1"]);
  });

  test("the check-in opens from its notification link", async ({ page }) => {
    await signIn(page);
    await fakeAssistant(page, {
      checkin: [
        {
          text: "Since yesterday: 4 done. Next steps today. Work: Send the NDA to Priya. Personal: List the missing documents. Anything to move or reprioritize?",
          choices: ["All good", "Move something", "Something's stuck"],
        },
      ],
    });
    await page.goto("/?deepthink=checkin#/today");
    const panel = page.getByRole("dialog", { name: "Deep think" });
    await expect(panel.locator(".think-target")).toHaveText("Daily check-in");
    await expect(
      panel.getByRole("group", { name: "Quick replies" }),
    ).toContainText("Something's stuck");
    // The link is used once: a reload does not open it again.
    expect(new URL(page.url()).search).toBe("");
  });

  test("without the assistant, one line says so", async ({ page }) => {
    await signIn(page);
    const project = await call<{ id: string }>(page, "post", "/projects", {
      id: crypto.randomUUID(),
      name: `Move ${Date.now()}`,
      color: "#9333ea",
    });
    await fakeAssistant(page, { plan: planScript }, { available: false });
    await page.goto(`/#/project/${project.id}`);
    await page.getByRole("button", { name: "Deep think" }).click();
    const panel = page.getByRole("dialog", { name: "Deep think" });
    await expect(panel.locator(".think-note")).toHaveText(
      "Deep think needs the assistant set up on the server.",
    );
    await expect(panel.getByLabel("Message")).toHaveCount(0);

    // The conversation server says the same with a 503.
    await page.keyboard.press("Escape");
    await page.unrouteAll();
    await page.route(/\/api\/v1\/agent$/, (route) =>
      route.fulfill({ json: { available: true, servers: [] } }),
    );
    await page.route(/\/api\/v1\/conversations/, (route) =>
      route.fulfill({
        status: 503,
        json: {
          detail: "Deep think needs the assistant set up on the server.",
        },
      }),
    );
    await page.reload();
    await page.getByRole("button", { name: "Deep think" }).click();
    await expect(panel.locator(".think-note")).toHaveText(
      "Deep think needs the assistant set up on the server.",
    );
  });

  test("under 900 px: full screen with Conversation and Plan (N)", async ({
    page,
  }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await signIn(page);
    const project = await call<{ id: string }>(page, "post", "/projects", {
      id: crypto.randomUUID(),
      name: `Taxes ${Date.now()}`,
      color: "#2563eb",
    });
    await fakeAssistant(
      page,
      { plan: [{ ...planScript[4], stage: "steps" }] },
      { draft },
    );
    await page.goto(`/#/project/${project.id}`);
    await page.getByRole("button", { name: "Deep think" }).click();
    const panel = page.getByRole("dialog", { name: "Deep think" });
    const planTab = panel.getByRole("tab", { name: /Plan \(4\)/ });
    await expect(planTab).toBeVisible();
    // Past the opening animation.
    await page.waitForTimeout(400);
    if (shots)
      await page.screenshot({ path: `${shots}/web-think-phone-light.png` });
    await planTab.click();
    await expect(
      panel.getByRole("button", { name: "Add 4 tasks" }),
    ).toBeVisible();
    await expect(panel.getByLabel("Message")).toHaveCount(0);
    if (shots) {
      await page.screenshot({
        path: `${shots}/web-think-phone-plan-light.png`,
      });
      await page.emulateMedia({ colorScheme: "dark" });
      await page.waitForTimeout(400);
      await page.screenshot({ path: `${shots}/web-think-phone-plan-dark.png` });
    }
  });
});
