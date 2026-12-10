import { test, expect, devices } from "@playwright/test";

// The iPhone app runs the page under the status bar and Dynamic Island (apple/Tasks/Shell.swift sets
// --native-top to the safe area). Tall sheets must start below it, or their title and close button
// sit under the clock and cannot be tapped (found in the 0.7.0 smoke pass).
const { defaultBrowserType: _, ...iPhone } = devices["iPhone 13"];
test.use(iPhone);

test("sheets start below the iPhone status bar", async ({ page }) => {
  await page.goto("/");
  await page.getByRole("button", { name: /Open local workspace/ }).click();
  await expect(page.getByRole("navigation", { name: "Views" })).toBeVisible();
  await page.addInitScript(() => {
    window.tasksNative = Object.freeze({
      platform: "ios" as const,
      appVersion: "test",
      top: "47px",
      call: async (op: string) =>
        op === "pushState"
          ? { available: false, enabled: false, status: "" }
          : null,
    });
  });
  await page.reload();
  await page.getByRole("button", { name: /Browse/ }).click();
  await page
    .getByRole("button", { name: /^Settings/ })
    .first()
    .click();
  const close = page.getByRole("button", { name: "Close settings" });
  await expect(close).toBeVisible();
  const sheet = (await page.locator(".modal").boundingBox())!;
  expect(sheet.y).toBeGreaterThanOrEqual(47);
  await close.click();
  await expect(close).toBeHidden();
});
