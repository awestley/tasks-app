// Appearance: System follows the system, Light and Dark override it and survive a reload.
import { test, expect, type Page } from "@playwright/test";

async function signIn(page: Page) {
  await page.goto("/");
  await page.getByRole("button", { name: /Open local workspace/ }).click();
  await expect(
    page.getByRole("heading", { name: "Today", exact: true }),
  ).toBeVisible();
}

const theme = (page: Page) =>
  page.evaluate(() => document.documentElement.dataset.theme);

test.use({ colorScheme: "light" });

test("dark appearance overrides a light system and is kept", async ({
  page,
}) => {
  await signIn(page);
  expect(await theme(page)).toBe("light");
  await page.getByRole("button", { name: "Settings & integrations" }).click();
  await page.getByLabel("Appearance").selectOption("dark");
  expect(await theme(page)).toBe("dark");
  await expect(
    page.locator('meta[name="theme-color"]').first(),
  ).toHaveAttribute("content", "#0a0a0b");
  await page.reload();
  await expect(
    page.getByRole("heading", { name: "Today", exact: true }),
  ).toBeVisible();
  expect(await theme(page)).toBe("dark");

  await page.getByRole("button", { name: "Settings & integrations" }).click();
  await page.getByLabel("Appearance").selectOption("system");
  expect(await theme(page)).toBe("light");
  await page.emulateMedia({ colorScheme: "dark" });
  await expect.poll(() => theme(page)).toBe("dark");
});
