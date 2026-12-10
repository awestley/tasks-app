import { test, expect, type Page } from "@playwright/test";

// The Mac app shows this page under its traffic lights with no title bar of its own (apple/Tasks/Shell.swift).
// The page moves the window for presses in its title bar and must leave every control there working. In 0.7.0
// a native strip over the page took those clicks, and the Personal and Work switch did nothing.

async function asMacApp(page: Page) {
  await page.goto("/");
  await page.getByRole("button", { name: /Open local workspace/ }).click();
  await expect(
    page.getByRole("heading", { name: "Today", exact: true }),
  ).toBeVisible();
  await page.addInitScript(() => {
    const calls: string[] = [];
    (window as unknown as { nativeCalls: string[] }).nativeCalls = calls;
    window.tasksNative = Object.freeze({
      platform: "macos" as const,
      appVersion: "test",
      top: "28px",
      call: async (op: string) => {
        calls.push(op);
        return op === "pushState"
          ? { available: false, enabled: false, status: "" }
          : null;
      },
    });
  });
  await page.reload();
  await expect(page.locator("html.native-macos")).toHaveCount(1);
}

const calls = (page: Page) =>
  page.evaluate(
    () => (window as unknown as { nativeCalls: string[] }).nativeCalls,
  );

test.use({ viewport: { width: 1200, height: 800 } });

test("the space switch and title bar buttons work in the Mac app", async ({
  page,
}) => {
  await asMacApp(page);
  const spaces = page.getByRole("radiogroup", { name: "Space" });
  const work = spaces.getByRole("radio", { name: "Work" });
  const personal = spaces.getByRole("radio", { name: "Personal" });
  await expect(personal).toBeChecked();

  // Click where a person would, at the middle of the button, by its place on screen.
  const box = (await work.boundingBox())!;
  await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
  await expect(work).toBeChecked();
  await personal.click();
  await expect(personal).toBeChecked();

  // The sidebar button sits beside the traffic lights and still hides the sidebar.
  await page.getByRole("button", { name: "Hide sidebar" }).click();
  await expect(spaces).toBeHidden();
  await page.getByRole("button", { name: "Show sidebar" }).click();
  await expect(spaces).toBeVisible();
  expect(await calls(page)).not.toContain("dragWindow");
});

test("the Mac app's title bar moves and zooms the window", async ({ page }) => {
  await asMacApp(page);
  const top = page.locator(".topbar");
  const bar = (await top.boundingBox())!;
  const sidebarTop = (await page.locator(".sidebar-top").boundingBox())!;

  // Empty title bar over the list, and the strip under the traffic lights.
  await page.mouse.move(bar.x + bar.width / 2, bar.y + 6);
  await page.mouse.down();
  await page.mouse.up();
  await page.mouse.move(sidebarTop.x + 40, 10);
  await page.mouse.down();
  await page.mouse.up();
  expect((await calls(page)).filter((op) => op === "dragWindow")).toHaveLength(
    2,
  );

  await page.mouse.dblclick(bar.x + bar.width / 2, bar.y + 6);
  expect(await calls(page)).toContain("zoomWindow");

  // Below the title bar, the page is the page.
  const before = (await calls(page)).length;
  const heading = page.getByRole("heading", { name: "Today", exact: true });
  await heading.click();
  expect((await calls(page)).slice(before)).not.toContain("dragWindow");
});
