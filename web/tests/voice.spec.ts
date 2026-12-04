// Add by voice, with the voice endpoints and the microphone replaced: no recording or service key needed.
import { expect, test, type Page } from "@playwright/test";

const stamp = `Voice ${Date.now()}`;
const headers = (page: Page) => ({ Origin: new URL(page.url()).origin });

/** A microphone and recorder that hand over a short blob when stopped. */
async function fakeMicrophone(page: Page, allow = true) {
  await page.addInitScript((allow) => {
    const track = { stop() {} };
    Object.defineProperty(navigator, "mediaDevices", {
      configurable: true,
      value: {
        getUserMedia: async () => {
          if (!allow)
            throw new DOMException("Permission denied", "NotAllowedError");
          return { getTracks: () => [track] };
        },
      },
    });
    class FakeRecorder {
      static isTypeSupported = (type: string) => type.startsWith("audio/webm");
      state = "inactive";
      mimeType: string;
      ondataavailable: ((e: { data: Blob }) => void) | null = null;
      onstop: (() => void) | null = null;
      constructor(_stream: unknown, options?: { mimeType?: string }) {
        this.mimeType = options?.mimeType || "audio/webm";
      }
      start() {
        this.state = "recording";
      }
      stop() {
        this.state = "inactive";
        this.ondataavailable?.({
          data: new Blob(["audio"], { type: this.mimeType }),
        });
        setTimeout(() => this.onstop?.(), 0);
      }
    }
    (window as unknown as { MediaRecorder: unknown }).MediaRecorder =
      FakeRecorder;
  }, allow);
}

const draft = (title: string, extra: Record<string, unknown> = {}) => ({
  title,
  description: "",
  project_id: null,
  space: "personal",
  due_date: null,
  due_time: null,
  time_zone: "America/New_York",
  reminder_minutes: null,
  recurrence: null,
  priority: 4,
  labels: [],
  checklist: [],
  ...extra,
});

async function mockVoice(page: Page, transcribeStatus = 200) {
  const parsed: { transcript: string; time_zone: string; space: string }[] = [];
  await page.route(/\/api\/v1\/voice$/, (route) =>
    route.fulfill({ json: { parse: true, transcription: "openai" } }),
  );
  await page.route(/\/api\/v1\/voice\/transcribe$/, (route) =>
    transcribeStatus === 200
      ? route.fulfill({
          json: { text: "Buy milk and call the dentist", provider: "openai" },
        })
      : route.fulfill({
          status: transcribeStatus,
          json: { detail: "Transcription is not configured" },
        }),
  );
  await page.route(/\/api\/v1\/voice\/parse$/, (route) => {
    const body = route.request().postDataJSON();
    parsed.push(body);
    return route.fulfill({
      json: {
        tasks: [
          draft(`${stamp} milk`, { priority: 2, labels: ["errands"] }),
          draft(`${stamp} dentist`, {
            checklist: [{ title: "Find the number", completed: false }],
          }),
        ],
        note: "",
      },
    });
  });
  return parsed;
}

async function open(page: Page) {
  await page.goto("/");
  await page.getByRole("button", { name: /Open local workspace/ }).click();
  await expect(page.locator(".quick-add")).toBeVisible();
}

async function cleanUp(page: Page) {
  const response = await page.request.get("api/v1/tasks?limit=200");
  for (const task of await response.json())
    if (task.title.startsWith(stamp))
      await page.request.delete(
        `api/v1/tasks/${task.id}?version=${task.version}`,
        { headers: headers(page) },
      );
}

test.use({ timezoneId: "America/New_York" });

test("voice: record, review the drafts, add the ones kept", async ({
  page,
}) => {
  await fakeMicrophone(page);
  const parsed = await mockVoice(page);
  await open(page);

  await page.keyboard.press("q");
  await page.getByRole("button", { name: "Add by voice" }).click();
  const dialog = page.getByRole("dialog", { name: "Add tasks by voice" });
  await expect(
    dialog.getByRole("heading", { name: "Listening" }),
  ).toBeVisible();
  await expect(dialog.getByLabel("Recording time")).toHaveText(/0:0\d/);
  await dialog.getByRole("button", { name: "Stop" }).click();

  const drafts = dialog.getByRole("list", { name: "Tasks to add" });
  await expect(drafts.getByRole("listitem")).toHaveCount(2);
  expect(parsed[0]).toMatchObject({
    transcript: "Buy milk and call the dentist",
    time_zone: "America/New_York",
    space: "personal",
  });
  await expect(drafts.getByText("P2")).toBeVisible();
  await expect(drafts.getByText("errands")).toBeVisible();

  // Drop the second, rename the first.
  await drafts.getByRole("checkbox").nth(1).uncheck();
  await drafts.getByLabel("Task name").first().fill(`${stamp} oat milk`);
  await dialog.getByRole("button", { name: "Add task", exact: true }).click();
  await expect(dialog).toBeHidden();

  await page.locator(".sidebar nav button", { hasText: "Inbox" }).click();
  await expect(page.getByText(`${stamp} oat milk`)).toBeVisible();
  await expect(page.getByText(`${stamp} dentist`)).toHaveCount(0);
  await expect
    .poll(async () => {
      const tasks = await (
        await page.request.get("api/v1/tasks?limit=200")
      ).json();
      return tasks.find(
        (t: { title: string }) => t.title === `${stamp} oat milk`,
      )?.priority;
    })
    .toBe(2);
  await cleanUp(page);
});

test("voice: a failure keeps the dialog, and typed text is read instead", async ({
  page,
}) => {
  await fakeMicrophone(page);
  await mockVoice(page, 503);
  await open(page);

  await page.keyboard.press("q");
  await page.getByRole("button", { name: "Add by voice" }).click();
  const dialog = page.getByRole("dialog", { name: "Add tasks by voice" });
  await dialog.getByRole("button", { name: "Stop" }).click();
  await expect(dialog.getByRole("alert")).toContainText("not set up");
  await expect(dialog.getByRole("button", { name: "Try again" })).toBeVisible();

  await dialog.getByLabel("Transcript").fill("Buy milk, call the dentist");
  await dialog.getByRole("button", { name: "Find tasks again" }).click();
  await expect(
    dialog.getByRole("list", { name: "Tasks to add" }).getByRole("listitem"),
  ).toHaveCount(2);
  await dialog.getByRole("button", { name: "Cancel" }).click();
  await expect(dialog).toBeHidden();
});

test("voice: Esc while recording cancels without sending", async ({ page }) => {
  await fakeMicrophone(page);
  await mockVoice(page);
  let sent = 0;
  page.on("request", (r) => {
    if (r.url().includes("/voice/transcribe")) sent++;
  });
  await open(page);
  await page.keyboard.press("q");
  await page.getByRole("button", { name: "Add by voice" }).click();
  const dialog = page.getByRole("dialog", { name: "Add tasks by voice" });
  await expect(
    dialog.getByRole("heading", { name: "Listening" }),
  ).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(dialog).toBeHidden();
  expect(sent).toBe(0);
});

test("voice: a denied microphone shows a message and the transcript field", async ({
  page,
}) => {
  await fakeMicrophone(page, false);
  await mockVoice(page);
  await open(page);
  await page.keyboard.press("q");
  await page.getByRole("button", { name: "Add by voice" }).click();
  const dialog = page.getByRole("dialog", { name: "Add tasks by voice" });
  await expect(dialog.getByRole("alert")).toContainText("Microphone access");
  await expect(dialog.getByLabel("Transcript")).toBeVisible();
});

test("voice: no microphone button when the server has no transcription", async ({
  page,
}) => {
  await fakeMicrophone(page);
  await page.route(/\/api\/v1\/voice$/, (route) =>
    route.fulfill({ json: { parse: true, transcription: null } }),
  );
  await open(page);
  await page.keyboard.press("q");
  await expect(page.getByRole("dialog", { name: "Add task" })).toBeVisible();
  await expect(page.getByRole("button", { name: "Add by voice" })).toHaveCount(
    0,
  );
});
