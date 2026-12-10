import { test, expect } from "@playwright/test";

test("quick add parses as you type, corrections, reminders and notification settings", async ({
  page,
}) => {
  const errors: string[] = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.goto("/");
  await page.getByRole("button", { name: "Open local workspace" }).click();
  await expect(
    page.getByRole("heading", { name: "Today", exact: true }),
  ).toBeVisible();

  // Q opens quick add; the date and time light up as they are typed.
  const unique = "Order Pizza " + Date.now();
  await page.keyboard.press("q");
  const dialog = page.getByRole("dialog", { name: "Add task" });
  const input = dialog.getByLabel("Task name");
  await expect(input).toBeFocused();
  await input.fill(unique + " Friday Afternoon");
  await expect(dialog.locator(".qa-backdrop .tok-date")).toHaveText("Friday");
  await expect(dialog.locator(".qa-backdrop .tok-time")).toHaveText(
    "Afternoon",
  );
  await expect(
    dialog.getByRole("button", { name: "Date", exact: true }),
  ).toContainText("3:00 PM");
  await expect(
    dialog.getByRole("button", { name: "Reminder", exact: true }),
  ).toContainText("At time");
  await page.screenshot({
    path: "../docs/screenshots/quick-entry.png",
    fullPage: true,
  });
  // Enter adds and keeps the field ready for the next task.
  await input.press("Enter");
  await expect(input).toHaveValue("");
  await expect(input).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(dialog).toBeHidden();
  await page.getByLabel("Search tasks").fill(unique);
  await expect(page.locator(".task-row")).toContainText("3:00 PM");
  await expect(page.locator(".task-row")).not.toContainText("Afternoon");

  // The reminder and time persist.
  await page.reload();
  await page.getByLabel("Search tasks").fill(unique);
  await page.locator(".task-row .task-body").click();
  await expect(page.getByLabel("Reminder", { exact: true })).toHaveValue("0");
  await page.getByLabel("Due date", { exact: true }).click();
  // The time is behind the scheduler's Time button; Escape closes the time, then the scheduler.
  await page.getByRole("button", { name: /^Time,/ }).click();
  await expect(page.getByLabel("Due time", { exact: true })).toHaveValue(
    "15:00",
  );
  await page.keyboard.press("Escape");
  await page.keyboard.press("Escape");
  await expect(page.getByRole("dialog", { name: "Due date" })).toBeHidden();
  await page.getByLabel("Reminder", { exact: true }).selectOption("15");
  await page.reload();
  // The address keeps the open task, so the task view is open again after the reload.
  await expect(
    page.getByRole("dialog", { name: "Task details" }),
  ).toBeVisible();
  await expect(page.getByLabel("Reminder", { exact: true })).toHaveValue("15");
  await page.getByRole("button", { name: "Delete", exact: true }).click();
  await page.getByRole("button", { name: "Confirm delete" }).click();
  await expect(page.getByRole("dialog", { name: "Task details" })).toBeHidden();

  // Clicking a highlighted word keeps it as plain text, and the date picker corrects the time.
  await page.keyboard.press("q");
  await input.fill("Call tomorrow at 10am");
  await expect(dialog.locator(".qa-backdrop .tok-time")).toHaveText("at 10am");
  const word = (await dialog.locator(".qa-backdrop .tok-date").boundingBox())!;
  await page.mouse.click(word.x + word.width / 2, word.y + word.height / 2);
  await expect(dialog.locator(".qa-backdrop .tok-date")).toHaveCount(0);
  await expect(
    dialog.getByRole("button", { name: "Date", exact: true }),
  ).toContainText("10:00 AM");
  await dialog.getByRole("button", { name: "Date", exact: true }).click();
  await page.getByRole("button", { name: /^Time,/ }).click();
  await page.getByLabel("Due time", { exact: true }).fill("11:30");
  await page.getByRole("button", { name: "Set time" }).click();
  await page.keyboard.press("Escape");
  await expect(
    dialog.getByRole("button", { name: "Date", exact: true }),
  ).toContainText("11:30 AM");
  await expect(input).toHaveValue(/^Call tomorrow\s*$/);

  await page.setViewportSize({ width: 390, height: 844 });
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  ).toBeTruthy();
  await page.screenshot({
    path: "../docs/screenshots/reminder-mobile.png",
    fullPage: true,
  });
  // At phone size the dialog becomes a sheet with a round add button.
  await expect(page.locator(".modal-backdrop.is-sheet")).toBeVisible();
  await expect(dialog.locator(".qa-send")).toBeEnabled();
  await page.keyboard.press("Escape");
  await expect(dialog).toBeHidden();
  await page.locator(".tabbar").getByRole("button", { name: "Browse" }).click();
  await page
    .getByRole("button", { name: "Settings & integrations", exact: true })
    .click();
  await expect(
    page.getByRole("heading", { name: "Reminders & notifications" }),
  ).toBeVisible();
  await expect(page.locator(".push-settings")).toContainText(
    /configured|Enable on this browser|does not expose/,
  );
  expect(errors).toEqual([]);
});

test("the date scheduler reads typed dates, lists months and keeps the time and repeat open", async ({
  page,
}) => {
  const errors: string[] = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.goto("/");
  await page.getByRole("button", { name: "Open local workspace" }).click();
  await expect(
    page.getByRole("heading", { name: "Today", exact: true }),
  ).toBeVisible();

  // Quick add: typed text that is all date, time and repeat shows what it means, and Enter sets it.
  const unique = "Water the ferns " + Date.now();
  await page.keyboard.press("q");
  const dialog = page.getByRole("dialog", { name: "Add task" });
  await dialog.getByLabel("Task name").fill(unique);
  await dialog.getByRole("button", { name: "Date", exact: true }).click();
  const scheduler = page.getByRole("dialog", { name: "Due date" });
  const typed = scheduler.getByLabel("Type a date");
  await expect(typed).toBeFocused();
  await expect(
    scheduler.locator(".sched-quick").getByRole("button", { name: /^Today/ }),
  ).toBeVisible();
  await typed.fill("every wed 9am p1");
  await expect(scheduler.locator(".sched-typed")).toHaveText(
    "Not a date I know",
  );
  await typed.fill("every wed 9am");
  await expect(scheduler.locator(".sched-typed")).toContainText("9:00");
  await expect(scheduler.locator(".sched-typed small")).toHaveText(
    "Every Wednesday",
  );
  await typed.press("Enter");
  await expect(scheduler).toBeHidden();
  await expect(
    dialog.getByRole("button", { name: "Date", exact: true }),
  ).toContainText("9:00 AM");
  await expect(dialog.locator('[aria-label="Every Wednesday"]')).toHaveCount(1);
  await dialog.getByLabel("Task name").press("Enter");
  await page.keyboard.press("Escape");
  await expect(dialog).toBeHidden();

  // The task view: the date line names the repeat, and the scheduler's foot shows the time and repeat.
  await page.getByLabel("Search tasks").fill(unique);
  await page.locator(".task-row .task-body").click();
  const detail = page.getByRole("dialog", { name: "Task details" });
  const dateButton = detail.getByRole("button", {
    name: "Due date",
    exact: true,
  });
  await expect(dateButton).toContainText("Every Wednesday");
  await dateButton.click();
  await expect(
    scheduler.getByRole("button", { name: /^Repeat, Every Wednesday/ }),
  ).toBeVisible();

  // A new time keeps the scheduler open; Escape closes only the time.
  await scheduler.getByRole("button", { name: /^Time,/ }).click();
  await expect(scheduler.getByLabel("Due time")).toHaveValue("09:00");
  await scheduler.getByLabel("Due time").fill("10:15");
  await scheduler.getByRole("button", { name: "Set time" }).click();
  await expect(scheduler.getByRole("button", { name: /^Time,/ })).toHaveText(
    /10:15/,
  );
  await scheduler.getByRole("button", { name: /^Time,/ }).click();
  await page.keyboard.press("Escape");
  await expect(scheduler.getByLabel("Due time")).toBeHidden();
  await expect(scheduler).toBeVisible();
  await expect(dateButton).toContainText("10:15");

  // A new repeat keeps it open too, and names the day it keeps.
  await scheduler.getByRole("button", { name: /^Repeat,/ }).click();
  await page.getByRole("menuitemcheckbox", { name: "Every day" }).click();
  await expect(
    scheduler.getByRole("button", { name: "Repeat, Every day" }),
  ).toBeVisible();
  await expect(scheduler).toBeVisible();

  // Picking a day in a later month applies and closes, keeping the time and repeat.
  const nextMonth = scheduler.locator(".sched-month").nth(1);
  const month = await nextMonth.getAttribute("data-month");
  await nextMonth.getByRole("button", { name: / 15$/ }).click();
  await expect(scheduler).toBeHidden();
  await expect(dateButton).toContainText("10:15");
  await expect(dateButton).toContainText("Every day");
  // It opens again on the chosen month, with the day as the selected one.
  await dateButton.click();
  const chosen = scheduler.locator(`[data-month="${month}"]`);
  await expect(chosen.locator(".sched-day.is-selected")).toHaveText("15");
  expect(
    await scheduler.locator(".sched-months").evaluate((box) => box.scrollTop),
  ).toBeGreaterThan(0);
  // Taking the time away and choosing No date clears the date.
  await scheduler.getByRole("button", { name: /^Time,/ }).click();
  await scheduler.getByRole("button", { name: "Remove time" }).click();
  await expect(scheduler.getByRole("button", { name: /^Time,/ })).toHaveText(
    "Time",
  );
  await scheduler.getByRole("button", { name: "No date" }).click();
  await expect(scheduler).toBeHidden();
  await expect(dateButton).toHaveText("No date");

  // On a phone it is a full-height sheet with a Done button.
  await page.setViewportSize({ width: 390, height: 844 });
  await page.getByRole("button", { name: "Due date", exact: true }).click();
  const sheet = page.locator(".popover.date-popover.is-sheet");
  await expect(sheet).toBeVisible();
  expect((await sheet.boundingBox())!.height).toBeGreaterThan(780);
  await sheet.getByRole("button", { name: "Done" }).click();
  await expect(sheet).toBeHidden();
  await page.setViewportSize({ width: 1440, height: 1000 });
  await page.getByRole("button", { name: "Delete", exact: true }).click();
  await page.getByRole("button", { name: "Confirm delete" }).click();
  await expect(detail).toBeHidden();
  expect(errors).toEqual([]);
});

test("service worker shows reminders, opens the task and completes from the notification", async () => {
  const { readFile } = await import("node:fs/promises");
  const { runInNewContext } = await import("node:vm");
  const handlers: Record<string, (event: unknown) => void> = {};
  let notification:
    { title: string; options: Record<string, unknown> } | undefined;
  let opened = "";
  const sent: { url: string; method: string; body?: string }[] = [];
  const posted: unknown[] = [];
  let pending: Promise<unknown> = Promise.resolve();
  const waitUntil = (promise: Promise<unknown>) => {
    pending = promise;
  };
  runInNewContext(await readFile("public/sw.js", "utf8"), {
    URL,
    JSON,
    encodeURIComponent,
    self: {
      location: { origin: "https://tasks.example.com" },
      addEventListener: (name: string, handler: (event: unknown) => void) => {
        handlers[name] = handler;
      },
      registration: {
        showNotification: async (
          title: string,
          options: Record<string, unknown>,
        ) => {
          notification = { title, options };
        },
      },
    },
    fetch: async (url: string, init?: { method?: string; body?: string }) => {
      sent.push({ url, method: init?.method || "GET", body: init?.body });
      return {
        ok: true,
        json: async () => ({ id: "t1", version: 3, completed: false }),
      };
    },
    clients: {
      matchAll: async () => [
        {
          url: "https://elsewhere.example.com/",
          postMessage: (m: unknown) => posted.push(m),
        },
      ],
      openWindow: async (url: string) => {
        opened = url;
      },
    },
  });
  handlers.push({
    data: {
      json: () => ({
        title: "Task reminder",
        body: "Order pizza",
        task_id: "test/task",
        tag: "reminder-test-1",
      }),
    },
    waitUntil,
  });
  await pending;
  expect(notification).toEqual({
    title: "Task reminder",
    options: {
      body: "Order pizza",
      tag: "reminder-test-1",
      icon: "https://tasks.example.com/icon-192.png",
      data: {
        task_id: "test/task",
        project_id: null,
        followup_id: null,
        url: null,
        kind: undefined,
        open: null,
      },
      renotify: true,
      silent: false,
      actions: [
        { action: "complete", title: "Complete" },
        { action: "snooze", title: "Snooze 15 min" },
      ],
    },
  });

  // Clicking the notification opens the task.
  handlers.notificationclick({
    notification: { data: { task_id: "test/task" }, close: () => {} },
    waitUntil,
  });
  await pending;
  expect(opened).toBe("https://tasks.example.com/?task=test%2Ftask");

  // The Complete button completes it without opening anything.
  opened = "";
  handlers.notificationclick({
    action: "complete",
    notification: { data: { task_id: "t1" }, close: () => {} },
    waitUntil,
  });
  await pending;
  expect(sent.at(-1)).toEqual({
    url: "https://tasks.example.com/api/v1/tasks/t1",
    method: "PATCH",
    body: JSON.stringify({ version: 3, completed: true }),
  });
  expect(posted).toEqual([{ type: "tasks-changed" }]);
  expect(opened).toBe("");
});
