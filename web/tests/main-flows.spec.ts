// The main flows, run the way people use them in each place the web app runs: a desktop browser,
// the Mac app and the iPhone app. The apps show this page in a web view (apple/Tasks/Shell.swift) and
// add window.tasksNative before the page's scripts; here an emulation of it stands in for the app,
// answers its calls the way the app does and records them. Every step goes through the screen, with a
// click on the desktop and the Mac and a tap on the iPhone, so a control that looks right but does not
// answer fails here.
import {
  test as base,
  expect,
  devices,
  type Locator,
  type Page,
} from "@playwright/test";

type Kind = "desktop" | "mac" | "iphone";
type NativeCall = { op: string; body?: Record<string, unknown> };

// eslint-disable-next-line @typescript-eslint/no-unused-vars
const { defaultBrowserType, ...iphone } = devices["iPhone 15"];
/** TASKS_APP_ENGINE=webkit runs this file in WebKit, the engine of the apps' web views and Safari, as CI does. */
const appEngine = process.env.TASKS_APP_ENGINE as "webkit" | undefined;
// The engine is per worker, so Playwright takes it only for the whole file; CI then picks the app shells.
if (appEngine) base.use({ browserName: appEngine });

const shells: {
  kind: Kind;
  title: string;
  use: Record<string, unknown>;
  native?: { platform: "macos" | "ios"; top: string };
}[] = [
  {
    kind: "desktop",
    title: "desktop browser",
    use: { viewport: { width: 1440, height: 1000 } },
  },
  {
    kind: "mac",
    title: "Mac app",
    // The Mac window's default size (TasksApp.swift) and its title bar height (Shell.swift).
    use: { viewport: { width: 1180, height: 760 } },
    native: { platform: "macos", top: "28px" },
  },
  {
    kind: "iphone",
    title: "iPhone app",
    use: { ...iphone },
    native: { platform: "ios", top: "env(safe-area-inset-top)" },
  },
];

/** Stands in for the app around the web view: what Shell.swift's bootstrap script and bridge do. */
function emulateApp(native: { platform: string; top: string }) {
  const w = window as unknown as { tasksNative?: unknown };
  // The test reads the calls from the console, so they survive the page loading again.
  const record = (op: string, body?: unknown) =>
    console.info("[tasksNative] " + JSON.stringify({ op, body }));
  let push = false;
  w.tasksNative = Object.freeze({
    platform: native.platform,
    appVersion: "0.7.0",
    top: native.top,
    call: async (op: string, body?: Record<string, unknown>) => {
      record(op, body);
      switch (op) {
        case "signIn": {
          // The app signs in natively, then hands the page a session and loads it again.
          const response = await fetch("/auth/dev", { method: "POST" });
          if (!response.ok) throw new Error("Sign-in failed.");
          location.reload();
          return {};
        }
        case "pushState":
          return {
            available: true,
            enabled: push,
            status: push ? "On" : "Off",
          };
        case "enablePush":
          push = true;
          return { available: true, enabled: true, status: "On" };
        case "disablePush":
          push = false;
          return { available: true, enabled: false, status: "Off" };
        default:
          return {};
      }
    },
  });
}

class App {
  readonly phone: boolean;
  constructor(
    readonly page: Page,
    readonly kind: Kind,
    readonly calls: NativeCall[],
  ) {
    this.phone = kind === "iphone";
  }

  /** A click, or a tap on the phone. */
  async press(target: Locator) {
    if (this.phone) await target.tap();
    else await target.click();
  }

  heading(name: string) {
    return this.page.getByRole("heading", { name, exact: true, level: 1 });
  }

  get sidebar() {
    return this.page.getByRole("complementary", { name: "Navigation" });
  }
  get tabs() {
    return this.page.locator(".tabbar");
  }
  get rows() {
    return this.page.locator(".task-row");
  }
  row(text: string) {
    return this.rows.filter({ hasText: text });
  }

  /** What the page asked of the app, in order, across page loads. */
  async nativeCalls(): Promise<NativeCall[]> {
    return [...this.calls];
  }

  async signIn() {
    // Only until the page starts: in the apps it asks to be signed in and the app loads it again,
    // which WebKit counts as the first load never finishing.
    await this.page.goto("/", { waitUntil: "commit" });
    if (this.kind === "desktop")
      await this.press(
        this.page.getByRole("button", { name: "Open local workspace" }),
      );
    // The apps ask for sign-in by themselves; nothing on the page is pressed.
    await expect(this.heading("Today")).toBeVisible();
  }

  /** Opens the Browse tab on the phone. */
  async browse() {
    await this.press(this.tabs.getByRole("button", { name: "Browse" }));
    await expect(this.heading("Browse")).toBeVisible();
  }

  async switchSpace(space: "Personal" | "Work") {
    if (this.phone) await this.browse();
    const radio = this.page
      .getByRole("radiogroup", { name: "Space" })
      .getByRole("radio", { name: space });
    await this.press(radio);
    await expect(radio).toBeChecked();
  }

  /** Opens a view the way people do: the sidebar, or the phone's tabs and Browse screen. */
  async go(view: "Inbox" | "Today" | "Upcoming" | "All tasks" | "Completed") {
    if (this.phone) {
      if (view === "All tasks" || view === "Completed") {
        await this.browse();
        await this.press(this.page.locator(".phone-cell", { hasText: view }));
      } else {
        await this.press(this.tabs.getByRole("button", { name: view }));
      }
    } else {
      await this.press(
        this.sidebar
          .getByRole("navigation")
          .first()
          .getByRole("button", { name: new RegExp(`^${view}`) }),
      );
    }
    await expect(this.heading(view)).toBeVisible();
  }

  /** Opens a project or list by name. */
  async openProject(name: string) {
    if (this.phone) {
      await this.browse();
      await this.press(this.page.locator(".phone-cell", { hasText: name }));
    } else {
      await this.press(
        this.sidebar.getByRole("button", { name: new RegExp(name) }),
      );
    }
    await expect(this.page.locator(".page-title h1, h1").first()).toContainText(
      name,
    );
  }

  /** The Add task dialog, or the phone's sheet, from the main Add task button. */
  async openAdd() {
    const button = this.phone
      ? this.page.getByRole("banner").getByRole("button", { name: "Add task" })
      : this.sidebar.getByRole("button", { name: "Add task" });
    await this.press(button);
    const dialog = this.page.getByRole("dialog", { name: "Add task" });
    await expect(dialog.getByLabel("Task name")).toBeFocused();
    return dialog;
  }

  /** Adds one task through the Add task dialog and closes it. */
  async addTask(text: string) {
    const dialog = await this.openAdd();
    await dialog.getByLabel("Task name").fill(text);
    await this.press(
      dialog.getByRole("button", { name: "Add task", exact: true }),
    );
    await this.closeAdd(dialog);
  }

  async closeAdd(dialog: Locator) {
    if (await dialog.isVisible()) await this.page.keyboard.press("Escape");
    await expect(dialog).toBeHidden();
  }

  async search(text: string) {
    if (this.phone)
      await this.press(this.tabs.getByRole("button", { name: "Search" }));
    const field = this.page.getByLabel("Search tasks");
    await this.press(field);
    await field.fill(text);
  }

  async clearSearch() {
    if (this.phone) return;
    await this.page.getByLabel("Search tasks").fill("");
  }

  /** Opens a task's details from its row. */
  async openTask(title: string) {
    await this.press(this.row(title).locator(".task-body"));
    const detail = this.detail;
    await expect(detail.getByLabel("Task title")).toHaveValue(title);
    return detail;
  }

  /** A task's details: a dialog over the list, or a full screen on the phone. */
  get detail() {
    return this.page.locator('[aria-label="Task details"]');
  }

  async closeTask() {
    const detail = this.detail;
    await this.press(
      detail
        .getByRole("button", {
          name: this.phone ? "Back to list" : "Close task",
        })
        .first(),
    );
    await expect(detail).toBeHidden();
  }

  /** Picks from an open menu: a popover on the desktop, a sheet on the phone. */
  async choose(name: string | RegExp) {
    const menu = this.page.locator(".context-menu, .menu-sheet").last();
    await expect(menu).toBeVisible();
    await this.press(
      menu
        .getByRole("menuitem", { name })
        .or(menu.getByRole("menuitemcheckbox", { name }))
        .or(menu.getByRole("button", { name }))
        .first(),
    );
  }

  async openSettings() {
    if (this.phone) {
      await this.browse();
      await this.press(
        this.page.getByRole("button", {
          name: "Settings & integrations",
          exact: true,
        }),
      );
    } else {
      await this.press(
        this.sidebar.getByRole("button", { name: "Settings & integrations" }),
      );
    }
    const settings = this.page.getByRole("dialog", {
      name: "Settings and integrations",
    });
    await expect(settings).toBeVisible();
    return settings;
  }

  /** Makes tasks through the API, as other clients do; returns their ids by title. */
  async seed(
    tasks: { title: string; space?: string; project?: string }[],
    projects: { name: string; space?: string; kind?: string }[] = [],
  ) {
    return this.page.evaluate(
      async ({ tasks, projects }) => {
        const post = async (path: string, body: object) => {
          const r = await fetch("/api/v1/" + path, {
            method: "POST",
            credentials: "same-origin",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(body),
          });
          if (!r.ok) throw new Error(path + " " + r.status);
          return r.json();
        };
        const ids: Record<string, string> = {};
        for (const p of projects) ids[p.name] = (await post("projects", p)).id;
        for (const t of tasks)
          ids[t.title] = (
            await post("tasks", {
              title: t.title,
              ...(t.space ? { space: t.space } : {}),
              ...(t.project ? { project_id: ids[t.project] } : {}),
            })
          ).id;
        return ids;
      },
      { tasks, projects },
    );
  }

  /** The page fits the screen across: nothing pushes it sideways. */
  async fitsAcross() {
    expect(
      await this.page.evaluate(
        () => document.documentElement.scrollWidth <= innerWidth,
      ),
    ).toBeTruthy();
  }
}

for (const shell of shells) {
  const test = base.extend<{ app: App }>({
    app: async ({ page }, use, testInfo) => {
      const errors: string[] = [];
      const calls: NativeCall[] = [];
      // What the page did, kept with a failed test: console lines, failed requests and native calls.
      const log: string[] = [];
      const stamp = () => new Date().toISOString().slice(11, 23);
      page.on("pageerror", (error) => {
        errors.push(error.message);
        log.push(`${stamp()} pageerror ${error.message}`);
      });
      page.on("console", (message) => {
        const text = message.text();
        log.push(`${stamp()} ${message.type()} ${text}`);
        if (text.startsWith("[tasksNative] "))
          calls.push(JSON.parse(text.slice("[tasksNative] ".length)));
      });
      page.on("framenavigated", (frame) => {
        if (frame === page.mainFrame())
          log.push(`${stamp()} navigated ${frame.url()}`);
      });
      page.on("request", (request) => {
        if (request.resourceType() === "fetch")
          log.push(`${stamp()} sent ${request.method()} ${request.url()}`);
      });
      // Which presses reach the page.
      await page.addInitScript(() => {
        for (const type of ["pointerdown", "click"])
          document.addEventListener(
            type,
            (e) => {
              const target = e.target as Element | null;
              const label =
                target?.closest("button, a, input, [role]")?.textContent ?? "";
              console.debug(`[${type}] ${label.trim().slice(0, 40)}`);
            },
            true,
          );
      });
      page.on("requestfailed", (request) =>
        log.push(
          `${stamp()} failed ${request.method()} ${request.url()} ${request.failure()?.errorText}`,
        ),
      );
      page.on("response", (response) => {
        if (
          response.request().resourceType() === "fetch" ||
          response.status() >= 400
        )
          log.push(
            `${stamp()} ${response.status()} ${response.request().method()} ${response.url()}`,
          );
      });
      if (shell.native) await page.addInitScript(emulateApp, shell.native);
      await use(new App(page, shell.kind, calls));
      if (testInfo.status !== testInfo.expectedStatus) {
        console.log(`Page log of "${testInfo.title}":\n${log.join("\n")}`);
        await testInfo.attach("page log", {
          body: log.join("\n"),
          contentType: "text/plain",
        });
      }
      expect(errors, "errors on the page").toEqual([]);
    },
  });

  test.describe(shell.title, () => {
    test.use({
      timezoneId: "America/New_York",
      // A load that never finishes fails its own step rather than the whole test.
      navigationTimeout: 15000,
      actionTimeout: 10000,
      ...shell.use,
    });

    test("switches between Personal and Work", async ({ app, page }) => {
      await app.signIn();
      const stamp = `Spaces ${shell.kind} ${Date.now()}`;
      await app.seed(
        [
          { title: `${stamp} work`, project: `${stamp} project` },
          { title: `${stamp} home` },
        ],
        [{ name: `${stamp} project`, space: "work" }],
      );
      await page.reload();
      await expect(app.heading("Today")).toBeVisible();
      await app.switchSpace("Personal");
      await app.go("All tasks");
      await expect(app.row(`${stamp} home`)).toHaveCount(1);
      await expect(app.row(`${stamp} work`)).toHaveCount(0);

      await app.switchSpace("Work");
      await app.go("All tasks");
      await expect(app.row(`${stamp} work`)).toHaveCount(1);
      await expect(app.row(`${stamp} home`)).toHaveCount(0);
      await app.openProject(`${stamp} project`);
      await expect(app.row(`${stamp} work`)).toHaveCount(1);

      // The space stays chosen after the app loads the page again.
      await page.reload();
      if (app.phone) await app.browse();
      await expect(
        page
          .getByRole("radiogroup", { name: "Space" })
          .getByRole("radio", { name: "Work" }),
      ).toBeChecked();
      await app.switchSpace("Personal");
      await app.go("All tasks");
      await expect(app.row(`${stamp} home`)).toHaveCount(1);
      await app.fitsAcross();
    });

    test("moves between views", async ({ app, page }) => {
      await app.signIn();
      for (const view of [
        "Inbox",
        "Upcoming",
        "All tasks",
        "Completed",
        "Today",
      ] as const) {
        await app.go(view);
        await app.fitsAcross();
      }
      if (app.phone) {
        // A view opened from Browse goes back with the Back button or the Browse tab.
        await app.go("All tasks");
        await app.press(page.locator(".phone-back"));
        await expect(app.heading("Browse")).toBeVisible();
        await app.go("Completed");
        await app.browse();
        return;
      }
      // The sidebar hides and comes back; on the Mac its button shares the title bar strip.
      await app.press(
        app.sidebar.getByRole("button", { name: "Hide sidebar" }),
      );
      await expect(app.sidebar).toBeHidden();
      await app.press(page.getByRole("button", { name: "Show sidebar" }));
      await expect(app.sidebar).toBeVisible();
      await app.go("Inbox");
    });

    test("uses the keyboard", async ({ app, page }) => {
      test.skip(app.phone, "The phone has no keyboard shortcuts");
      await app.signIn();
      const title = `Keys ${shell.kind} ${Date.now()}`;
      // Q adds a task from anywhere.
      await page.keyboard.press("q");
      const dialog = page.getByRole("dialog", { name: "Add task" });
      await expect(dialog.getByLabel("Task name")).toBeFocused();
      await page.keyboard.type(`${title} today`);
      await page.keyboard.press("Enter");
      await page.keyboard.press("Escape");
      await expect(dialog).toBeHidden();
      // G then I, U, T move between views.
      for (const [key, view] of [
        ["i", "Inbox"],
        ["u", "Upcoming"],
        ["t", "Today"],
      ]) {
        await page.keyboard.press("g");
        await page.keyboard.press(key);
        await expect(app.heading(view)).toBeVisible();
      }
      await expect(app.row(title)).toHaveCount(1);
      // / finds.
      await page.keyboard.press("/");
      await expect(page.getByLabel("Search tasks")).toBeFocused();
      await page.keyboard.type(title);
      await expect(app.rows).toHaveCount(1);
    });

    test("adds a task", async ({ app }) => {
      await app.signIn();
      const title = `Add ${shell.kind} ${Date.now()}`;
      const dialog = await app.openAdd();
      const input = dialog.getByLabel("Task name");
      // Return adds and keeps the field ready for the next task.
      await input.fill(`${title} first today p2`);
      await expect(
        dialog.getByRole("button", { name: "Date", exact: true }),
      ).toContainText("Today");
      await input.press("Enter");
      await expect(input).toHaveValue("");
      await expect(input).toBeFocused();
      // The Add task button adds too.
      await input.fill(`${title} second today`);
      await app.press(
        dialog.getByRole("button", { name: "Add task", exact: true }),
      );
      await app.closeAdd(dialog);
      const first = app.row(`${title} first`);
      await expect(first).toHaveCount(1);
      await expect(first.locator(".check-task")).toHaveClass(/priority-2/);
      await expect(first).not.toContainText("p2");
      await expect(app.row(`${title} second`)).toHaveCount(1);
      // The apps hear about the change, to refresh Spotlight, the badge and alarms.
      if (shell.native)
        await expect
          .poll(async () => (await app.nativeCalls()).map((c) => c.op))
          .toContain("changed");
    });

    test("completes a task and undoes it", async ({ app, page }) => {
      await app.signIn();
      const title = `Complete ${shell.kind} ${Date.now()}`;
      await app.addTask(`${title} today`);
      const check = app.row(title).getByRole("button", {
        name: `Complete ${title}`,
        exact: true,
      });
      await app.press(check);
      const toast = page.locator(".toast");
      await expect(toast).toContainText("completed");
      await app.press(toast.getByRole("button", { name: "Undo" }));
      await expect(app.row(title)).not.toHaveClass(/is-complete/);
      await app.press(check);
      await expect(app.row(title)).toHaveCount(0);
      await app.go("Completed");
      await expect(app.row(title)).toHaveCount(1);
    });

    test("sets a date with the date sheet, typed or picked", async ({
      app,
      page,
    }) => {
      await app.signIn();
      const title = `Date ${shell.kind} ${Date.now()}`;
      await app.addTask(`${title} today`);
      const detail = await app.openTask(title);
      const due = detail.getByRole("button", { name: "Due date", exact: true });
      await app.press(due);
      const scheduler = page.getByRole("dialog", { name: "Due date" });
      await expect(scheduler).toBeVisible();
      const typed = scheduler.getByLabel("Type a date");
      await app.press(typed);
      await typed.fill("every wed 9am");
      await expect(scheduler.locator(".sched-typed small")).toHaveText(
        "Every Wednesday",
      );
      await typed.press("Enter");
      await expect(scheduler).toBeHidden();
      await expect(due).toContainText("Every Wednesday");
      await expect(due).toContainText("9:00");

      // Tomorrow, from the quick choices.
      await app.press(due);
      await app.press(
        scheduler
          .locator(".sched-quick")
          .getByRole("button", { name: /^Tomorrow/ }),
      );
      await expect(scheduler).toBeHidden();
      await expect(due).toContainText("Tomorrow");
      await app.closeTask();
      await app.go("Upcoming");
      await expect(app.row(title)).toHaveCount(1);
    });

    test("sets a priority", async ({ app }) => {
      await app.signIn();
      const title = `Priority ${shell.kind} ${Date.now()}`;
      // In the Add task dialog.
      const dialog = await app.openAdd();
      await dialog.getByLabel("Task name").fill(`${title} today`);
      await app.press(dialog.getByRole("button", { name: "Priority" }));
      await app.choose(/Urgent/);
      await expect(dialog.getByRole("button", { name: "Priority" })).toHaveText(
        /P1/,
      );
      await app.press(
        dialog.getByRole("button", { name: "Add task", exact: true }),
      );
      await app.closeAdd(dialog);
      const check = app.row(title).locator(".check-task");
      await expect(check).toHaveClass(/priority-1/);

      // In the task's details.
      const detail = await app.openTask(title);
      await app.press(detail.getByRole("button", { name: /^Urgent$/ }));
      await app.choose(/Medium/);
      await expect(
        detail.getByRole("button", { name: /^Medium$/ }),
      ).toBeVisible();
      await app.closeTask();
      await expect(check).toHaveClass(/priority-3/);
    });

    test("keeps a list", async ({ app, page }) => {
      await app.signIn();
      const name = `List ${shell.kind} ${Date.now()}`;
      if (app.phone) await app.browse();
      await app.press(
        page.getByRole("button", { name: "Add list", exact: true }),
      );
      const editor = page.getByRole("dialog");
      await editor.getByLabel("List name").fill(name);
      await app.press(editor.getByRole("button", { name: "Save list" }));
      await expect(page.locator(".page-title h1, h1").first()).toContainText(
        name,
      );
      // Items go in with the list's own Add task row, or the phone's + sheet, which adds to the list.
      const socks = `Socks ${name}`;
      const shirts = `Shirts ${name}`;
      if (app.phone) {
        const dialog = await app.openAdd();
        await expect(
          dialog.getByRole("button", { name: "Project" }),
        ).toContainText(name);
        const input = dialog.getByLabel("Task name");
        for (const item of [socks, shirts]) {
          await input.fill(item);
          await input.press("Enter");
          await expect(input).toHaveValue("");
        }
        await app.closeAdd(dialog);
      } else {
        await app.press(page.locator(".add-task-row").first());
        const input = page.getByLabel("Task name");
        for (const item of [socks, shirts]) {
          await input.fill(item);
          await input.press("Enter");
          await expect(input).toHaveValue("");
        }
        await input.press("Escape");
      }
      await expect(app.rows).toHaveCount(2);
      await app.press(
        page.getByRole("button", { name: `Complete ${socks}`, exact: true }),
      );
      // A checked item stays in the list, checked.
      await page.waitForTimeout(1200);
      await expect(app.row(socks)).toHaveClass(/is-complete/);
      if (!app.phone)
        await expect(
          app.sidebar
            .getByRole("navigation", { name: "Lists" })
            .getByRole("button", { name: new RegExp(name) })
            .getByRole("img"),
        ).toHaveAttribute("aria-label", "1 of 2 done");
      // List items stay out of All tasks.
      await app.go("All tasks");
      await expect(app.row(shirts)).toHaveCount(0);
    });

    test("finds a task by search", async ({ app }) => {
      await app.signIn();
      const stamp = `Find ${shell.kind} ${Date.now()}`;
      await app.seed([{ title: `${stamp} needle` }, { title: `${stamp} hay` }]);
      await app.page.reload();
      await expect(app.heading("Today")).toBeVisible();
      await app.search(`${stamp} needle`);
      await expect(app.rows).toHaveCount(1);
      await expect(app.rows.first()).toContainText("needle");
      await app.search(stamp);
      await expect(app.rows).toHaveCount(2);
      const detail = await app.openTask(`${stamp} hay`);
      await expect(detail).toBeVisible();
      await app.closeTask();
      await app.clearSearch();
    });

    test("opens a task or project the app links to", async ({ app, page }) => {
      await app.signIn();
      const stamp = `Link ${shell.kind} ${Date.now()}`;
      const ids = await app.seed(
        [
          { title: `${stamp} home` },
          { title: `${stamp} work`, project: `${stamp} project` },
        ],
        [{ name: `${stamp} project`, space: "work" }],
      );
      await page.reload();
      await expect(app.heading("Today")).toBeVisible();
      await app.switchSpace("Personal");
      // Notifications, Spotlight and Siri open places by setting the address, as Shell.open does,
      // from wherever the page is: here the phone's Browse screen, or a view in the sidebar.
      const open = (hash: string) =>
        page.evaluate((h) => {
          location.hash = h;
        }, hash);
      await open(`/task/${ids[`${stamp} home`]}`);
      await expect(app.detail.getByLabel("Task title")).toHaveValue(
        `${stamp} home`,
      );
      await app.closeTask();

      // A task in the other space opens that space.
      if (app.phone) await app.browse();
      await open(`/task/${ids[`${stamp} work`]}`);
      await expect(app.detail.getByLabel("Task title")).toHaveValue(
        `${stamp} work`,
      );
      await app.closeTask();
      if (app.phone) await app.browse();
      await expect(
        page
          .getByRole("radiogroup", { name: "Space" })
          .getByRole("radio", { name: "Work" }),
      ).toBeChecked();

      await open(`/project/${ids[`${stamp} project`]}`);
      await expect(app.heading(`${stamp} project`)).toBeVisible();
      await expect(app.row(`${stamp} work`)).toHaveCount(1);
    });

    test("changes settings", async ({ app, page }) => {
      await app.signIn();
      const settings = await app.openSettings();
      const reminder = settings.getByLabel("Automatic reminder");
      const before = await reminder.inputValue();
      const other = await reminder.evaluate(
        (el: HTMLSelectElement, value) =>
          [...el.options].find((o) => o.value !== value)!.value,
        before,
      );
      await reminder.selectOption(other);
      await app.press(settings.getByRole("button", { name: "Close settings" }));
      await expect(settings).toBeHidden();
      await page.reload();
      await expect(app.heading("Today")).toBeVisible();
      const again = await app.openSettings();
      await expect(again.getByLabel("Automatic reminder")).toHaveValue(other);
      await again.getByLabel("Automatic reminder").selectOption(before);
      if (shell.native) {
        // Notifications are the app's: the page asks it, and turning them on goes through it.
        const push = again.locator(".push-settings");
        await expect(push).toContainText("Off");
        await app.press(
          push.getByRole("button", { name: "Enable on this device" }),
        );
        await expect(push).toContainText("On");
        await app.press(
          push.getByRole("button", { name: "Disable on this device" }),
        );
        await expect(push).toContainText("Off");
        expect((await app.nativeCalls()).map((c) => c.op)).toEqual(
          expect.arrayContaining(["pushState", "enablePush", "disablePush"]),
        );
      }
    });

    test("signs in and out", async ({ app, page }) => {
      await app.signIn();
      if (shell.native)
        expect((await app.nativeCalls()).map((c) => c.op)).toContain("signIn");
      const settings = await app.openSettings();
      await app.press(settings.getByRole("button", { name: "Sign out" }));
      if (shell.native) {
        // The page ends its session and tells the app, which shows its own sign-in.
        await expect
          .poll(async () => (await app.nativeCalls()).map((c) => c.op))
          .toContain("signedOut");
        // It must not ask the app to sign it in again while it signs out.
        await page.waitForTimeout(1500);
        expect(
          (await app.nativeCalls()).filter((c) => c.op === "signIn"),
        ).toHaveLength(1);
        expect(
          await page.evaluate(async () => (await fetch("/api/v1/me")).status),
        ).toBe(401);
        // Loaded again, the page asks the app to sign in rather than showing a sign-in of its own.
        await page.reload({ waitUntil: "commit" });
        await expect(app.heading("Today")).toBeVisible();
        return;
      }
      await expect(
        page.getByRole("button", { name: "Open local workspace" }),
      ).toBeVisible();
      await page.reload();
      await expect(
        page.getByRole("button", { name: "Open local workspace" }),
      ).toBeVisible();
    });
  });
}
