// Deep think in the everyday app, always on: next steps lead Today, goals show progress, completing a
// step says what is next, Stuck appears after three pushes, and waiting tasks stay out of Today.
// The conversation is in deep-think-conversation.spec.ts.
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

  test("next step, progress, completion line, Stuck and waiting", async ({
    page,
  }) => {
    const errors: string[] = [];
    page.on("pageerror", (error) => errors.push(error.message));
    await signIn(page);

    const stamp = Date.now();
    const name = `Taxes ${stamp}`;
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

    // Stuck: the detail has one line and opens the conversation.
    await page.getByRole("button", { name: "Today" }).first().click();
    await stuck.locator(".task-body").click();
    const line = page.locator(".stuck-line");
    await expect(line).toContainText("Stuck: pushed back 3 times");
    await expect(
      line.getByRole("button", { name: "Talk it through" }),
    ).toBeVisible();
    await expect(page.getByRole("button", { name: "Split it" })).toHaveCount(0);
    if (shots) await page.screenshot({ path: `${shots}/web-stuck.png` });

    expect(errors).toEqual([]);
  });
});
