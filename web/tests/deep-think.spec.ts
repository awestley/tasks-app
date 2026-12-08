// Deep think in the everyday app: next steps lead Today, goals show progress, completing a step
// says what is next, Stuck appears after three pushes, and waiting tasks stay out of Today.
import { test, expect, type Page } from "@playwright/test";

/** Set DEEP_THINK_SCREENSHOTS to a folder to keep pictures of Today and the goal. */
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
  method: "get" | "post" | "patch" | "put",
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

test.describe("deep think", () => {
  test.use({ deviceScaleFactor: 2 });

  test.afterEach(async ({ page }) => {
    // Other tests expect the plain app.
    await page.request.put("/api/v1/planning/settings", {
      data: { phase: 0 },
      headers: { Origin: new URL(page.url()).origin },
    });
  });

  test("next step, progress, completion line, Stuck and waiting", async ({
    page,
  }) => {
    const errors: string[] = [];
    page.on("pageerror", (error) => errors.push(error.message));
    await signIn(page);

    const stamp = Date.now();
    const name = `Taxes ${stamp}`;
    await call(page, "put", "/planning/settings", { phase: 2 });
    type P = { id: string; space: string };
    const project = await call<P>(page, "post", "/projects", {
      id: crypto.randomUUID(),
      name,
      color: "#2563eb",
    });
    const add = (title: string, extra: object = {}) =>
      call<{ id: string }>(page, "post", "/tasks", {
        id: crypto.randomUUID(),
        title,
        project_id: project.id,
        ...extra,
      });
    const first = await add("Find the 1099s", {
      cue: "After coffee, I open the folder",
    });
    const second = await add("Fill in the forms");
    const final = await add("Submit the return");
    await call(page, "patch", `/projects/${project.id}`, {
      outcome: "Return filed",
      why: "No late fee this year",
      final_task_id: final.id,
      next_task_id: first.id,
    });
    // Pushed back three times: the due date moves later each time.
    // Outside the goal, pushed back three times.
    let pushed = await add(`Call the accountant ${stamp}`, {
      project_id: null,
      due_date: localDate(-3),
    });
    for (let i = -2; i <= 0; i++) {
      const current = await call<{ version: number }>(
        page,
        "get",
        `/tasks/${pushed.id}`,
      );
      pushed = await call(page, "patch", `/tasks/${pushed.id}`, {
        due_date: localDate(i),
        version: current.version,
      });
    }
    await call(page, "post", "/tasks", {
      id: crypto.randomUUID(),
      title: `Hear back from the bank ${stamp}`,
      due_date: localDate(),
      labels: ["waiting"],
    });
    await page.reload();

    // Today: the goal's next step leads, with the goal and its why, and the cue on the row.
    const next = page.locator('[data-group="next"]');
    await expect(next.getByText("Next steps")).toBeVisible();
    // Earlier runs may leave goals behind: find this one's row by its goal.
    const row = next.locator(".task-row", { hasText: name });
    await expect(row).toContainText("Find the 1099s");
    await expect(row.locator(".goal-chip")).toContainText(name);
    await expect(row.locator(".goal-chip")).toContainText(
      "No late fee this year",
    );
    await expect(row.locator(".cue-chip")).toContainText(
      "After coffee, I open the folder",
    );
    // Waiting stays out of Today, behind a line that opens the label.
    await expect(
      page.getByText(`Hear back from the bank ${stamp}`),
    ).toHaveCount(0);
    await expect(page.locator(".waiting-line")).toHaveText(/^\d+ waiting$/);
    // Pushed back three times.
    const stuck = page.locator(".task-row", {
      hasText: `Call the accountant ${stamp}`,
    });
    await expect(stuck.locator(".stuck-chip")).toHaveText("Pushed 3 times");
    if (shots) await page.screenshot({ path: `${shots}/web-today.png` });

    // Completing the step names what moved and what is next.
    await row.getByRole("button", { name: "Complete Find the 1099s" }).click();
    await expect(page.locator(".toast")).toContainText(
      `${name}: 1 of 3 done. Next: Fill in the forms`,
    );
    await expect(row).toContainText("Fill in the forms");

    // The goal: progress under the title, the final task marked.
    await page
      .getByRole("button", { name: new RegExp(name) })
      .first()
      .click();
    await expect(page.locator(".goal-progress")).toContainText("1 of 3 done");
    await expect(
      page
        .locator(".task-row", { hasText: "Submit the return" })
        .locator(".final-chip"),
    ).toBeVisible();
    await call(page, "patch", `/tasks/${second.id}`, {
      completed: true,
      version: (
        await call<{ version: number }>(page, "get", `/tasks/${second.id}`)
      ).version,
    });
    await page.reload();
    await expect(page.locator(".goal-progress")).toContainText(
      "Last step: Submit the return",
    );
    if (shots) await page.screenshot({ path: `${shots}/web-goal.png` });

    // Stuck: the detail offers ways forward, or says the agent is off.
    await page.getByRole("button", { name: "Today" }).first().click();
    await stuck.locator(".task-body").click();
    const panel = page.locator(".stuck-panel");
    await expect(panel).toContainText("Pushed back 3 times");
    await expect(
      panel
        .getByRole("button", { name: "Split it" })
        .or(panel.getByText("The agent is not set up on this server.")),
    ).toBeVisible();
    if (shots) await page.screenshot({ path: `${shots}/web-stuck.png` });

    expect(errors).toEqual([]);
  });

  test("with planning off, Today is unchanged", async ({ page }) => {
    await signIn(page);
    await call(page, "put", "/planning/settings", { phase: 1 });
    await page.reload();
    await expect(page.locator('[data-group="next"]')).toHaveCount(0);
    await expect(page.locator(".waiting-line")).toHaveCount(0);
  });

  test("Stuck shows the agent's proposal, editable, and accepts it", async ({
    page,
  }) => {
    await signIn(page);
    await call(page, "put", "/planning/settings", { phase: 2 });
    const stamp = Date.now();
    let task = await call<{ id: string; version: number }>(
      page,
      "post",
      "/tasks",
      {
        id: crypto.randomUUID(),
        title: `Text my sister ${stamp}`,
        due_date: localDate(-3),
      },
    );
    for (let i = -2; i <= 0; i++)
      task = await call(page, "patch", `/tasks/${task.id}`, {
        due_date: localDate(i),
        version: task.version,
      });
    // The agent is stood in for: the Stuck backend contract, answered here.
    const run = {
      id: "run-1",
      status: "done",
      instruction: "",
      summary: "",
      actions: [],
      error: null,
      mode: "draft",
      proposal: {
        hard_part: "Starting the message",
        draft: "Hi, sorry for the slow reply.",
        cue: "After dinner, I send it",
      },
      proposal_status: "pending",
    };
    let accepted: unknown = null;
    await page.route("**/api/v1/agent", (route) =>
      route.fulfill({ json: { available: true, servers: [] } }),
    );
    await page.route(`**/api/v1/tasks/${task.id}/agent-runs`, (route) =>
      route.request().method() === "POST"
        ? route.fulfill({
            status: 202,
            json: { ...run, status: "running", proposal: null },
          })
        : route.fulfill({ json: [] }),
    );
    await page.route("**/api/v1/agent-runs/run-1", (route) =>
      route.fulfill({ json: run }),
    );
    await page.route("**/api/v1/agent-runs/run-1/accept", (route) => {
      accepted = route.request().postDataJSON();
      return route.fulfill({ json: { run, task, created: [] } });
    });
    await page.reload();

    await page
      .locator(".task-row", { hasText: `Text my sister ${stamp}` })
      .locator(".task-body")
      .click();
    const panel = page.locator(".stuck-panel");
    await panel.getByRole("button", { name: "Draft the message" }).click();
    await expect(panel).toContainText("Starting the message");
    await panel.getByLabel("Draft").fill("Hi! Sorry, long week.");
    await expect(panel.getByLabel("Cue")).toHaveValue(
      "After dinner, I send it",
    );
    await panel.getByRole("button", { name: "Accept" }).click();
    await expect(panel.getByRole("button", { name: "Split it" })).toBeVisible();
    expect(accepted).toMatchObject({
      draft: "Hi! Sorry, long week.",
      cue: "After dinner, I send it",
    });
  });
});
