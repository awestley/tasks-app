// Lists: their own sidebar section, headings, checked items kept in view, and the progress pie.
import { test, expect, devices, type Page } from "@playwright/test";

/** Set LISTS_SCREENSHOTS to a folder to keep pictures of the list and the phone's Browse screen. */
const shots = process.env.LISTS_SCREENSHOTS;

async function signIn(page: Page) {
  await page.goto("/");
  await page.getByRole("button", { name: /Open local workspace/ }).click();
  await expect(
    page.getByRole("heading", { name: "Today", exact: true }),
  ).toBeVisible();
}

test.describe("wide", () => {
  test.use({ deviceScaleFactor: 2 });

  test("a list with a heading keeps checked items and fills its pie", async ({
    page,
  }) => {
    const errors: string[] = [];
    page.on("pageerror", (error) => errors.push(error.message));
    await signIn(page);
    const name = "Packing " + Date.now();

    await page.getByLabel("Add list", { exact: true }).click();
    const editor = page.getByRole("dialog");
    await expect(
      editor.getByRole("heading", { name: "New list" }),
    ).toBeVisible();
    // Exact, so the Checklist icon in the icon picker does not match too.
    await expect(
      editor.getByRole("radio", { name: "List", exact: true }),
    ).toHaveAttribute("aria-checked", "true");
    await editor.getByLabel("List name").fill(name);
    await editor.getByRole("button", { name: "Save list" }).click();
    await expect(page.locator(".page-title h1")).toContainText(name);

    // In Lists, not in My projects.
    const lists = page.locator('.sidebar nav[aria-label="Lists"]');
    const projects = page.locator('.sidebar nav[aria-label="My projects"]');
    const entry = lists.getByRole("button", { name: new RegExp(name) });
    await expect(entry).toBeVisible();
    await expect(projects).not.toContainText(name);
    const pie = entry.getByRole("img");
    await expect(pie).toHaveAttribute("aria-label", "0 of 0 done");

    // An item without a heading.
    await page.locator('[data-group="main"] .add-task-row').click();
    await page.getByLabel("Task name").fill("Passport");
    await page.getByLabel("Task name").press("Enter");
    await page.getByLabel("Task name").press("Escape");

    // A heading, and two items under it.
    await page.getByRole("button", { name: "Add heading" }).click();
    await page.getByLabel("Heading name").fill("Clothes");
    await page.getByLabel("Heading name").press("Enter");
    const section = page.locator(".task-section", {
      has: page.locator(".heading-row", { hasText: "Clothes" }),
    });
    await expect(section).toBeVisible();
    await section.locator(".add-task-row").click();
    for (const item of ["Socks", "Shirts"]) {
      await page.getByLabel("Task name").fill(item);
      await page.getByLabel("Task name").press("Enter");
    }
    await page.getByLabel("Task name").press("Escape");
    await expect(section.locator(".task-row")).toHaveCount(2);
    await expect(pie).toHaveAttribute("aria-label", "0 of 3 done");

    // Checked items stay where they are, checked.
    await section.getByRole("button", { name: "Complete Socks" }).click();
    await expect(pie).toHaveAttribute("aria-label", "1 of 3 done");
    await page
      .locator('[data-group="main"]')
      .getByRole("button", { name: "Complete Passport" })
      .click();
    await expect(pie).toHaveAttribute("aria-label", "2 of 3 done");
    await page.waitForTimeout(1200); // past the moment a completed task would leave a project
    const socks = section.locator(".task-row", { hasText: "Socks" });
    await expect(socks).toBeVisible();
    await expect(socks).toHaveClass(/is-complete/);
    await expect(
      page.locator('[data-group="main"] .task-row', { hasText: "Passport" }),
    ).toHaveClass(/is-complete/);

    if (shots) {
      await page.mouse.move(0, 0);
      await page
        .locator(".toast")
        .getByRole("button", { name: "Dismiss" })
        .click();
      await page.screenshot({
        path: `${shots}/web-list.png`,
        animations: "disabled",
      });
    }

    // The heading is on the task too.
    await section
      .locator(".task-row", { hasText: "Shirts" })
      .locator(".task-body")
      .click();
    await expect(page.getByLabel("Heading", { exact: true })).toHaveText(
      "Clothes",
    );
    await page.keyboard.press("Escape");
    await expect(page.getByLabel("Heading", { exact: true })).toBeHidden();

    // Tapping a checked item unchecks it; Uncheck all does the rest.
    await socks.getByRole("button", { name: "Restore Socks" }).click();
    await expect(pie).toHaveAttribute("aria-label", "1 of 3 done");
    await page.getByLabel("View options").click();
    await page.getByRole("menuitem", { name: "Uncheck all" }).click();
    await expect(pie).toHaveAttribute("aria-label", "0 of 3 done");
    await expect(page.locator(".task-row.is-complete")).toHaveCount(0);

    // Survives a reload: the server has the heading and the items under it.
    await page.reload();
    await expect(
      page.locator(".heading-row", { hasText: "Clothes" }),
    ).toBeVisible();
    await expect(
      page
        .locator(".task-section", {
          has: page.locator(".heading-row", { hasText: "Clothes" }),
        })
        .locator(".task-row"),
    ).toHaveCount(2);

    // List items are not tasks: All tasks leaves them out.
    await page.getByRole("button", { name: /^All tasks/ }).click();
    await expect(page.locator(".page-title h1")).toHaveText("All tasks");
    for (const item of ["Passport", "Socks", "Shirts"])
      await expect(page.locator(".task-row", { hasText: item })).toHaveCount(0);
    await entry.click();

    // Clean up.
    await page.getByLabel("Edit list", { exact: true }).click();
    await page
      .getByRole("button", { name: "Delete list", exact: true })
      .click();
    await page
      .getByRole("button", { name: "Confirm delete", exact: true })
      .click();
    await expect(lists).not.toContainText(name);
    expect(errors).toEqual([]);
  });
});

test.describe("phone", () => {
  // eslint-disable-next-line @typescript-eslint/no-unused-vars
  const { defaultBrowserType, ...iphone } = devices["iPhone 15"];
  test.use({ ...iphone, deviceScaleFactor: 2 });

  test("Browse has a Lists section with its own add", async ({ page }) => {
    await page.goto("/");
    await page.getByRole("button", { name: /Open local workspace/ }).tap();
    await expect(page.locator(".tabbar")).toBeVisible();
    await page.getByRole("button", { name: "Browse" }).tap();
    await expect(
      page.getByRole("heading", { name: "Lists", exact: true }),
    ).toBeVisible();
    const name = "Gifts " + Date.now();
    await page.getByLabel("Add list", { exact: true }).tap();
    await page.getByLabel("List name").fill(name);
    await page.getByRole("button", { name: "Save list" }).tap();
    await expect(page.locator(".phone-head h1")).toContainText(name);
    await page.getByRole("button", { name: "Browse" }).first().tap();
    const group = page.locator('.phone-group[aria-label="Lists"]');
    await expect(group).toContainText(name);
    await expect(
      page.locator('.phone-group[aria-label="My projects"]'),
    ).not.toContainText(name);
    if (shots)
      await page.screenshot({
        path: `${shots}/web-phone-browse.png`,
        animations: "disabled",
      });
    // Clean up.
    await group.getByRole("button", { name: new RegExp(name) }).tap();
    await page.getByLabel("Edit list", { exact: true }).tap();
    await page.getByRole("button", { name: "Delete list", exact: true }).tap();
    await page
      .getByRole("button", { name: "Confirm delete", exact: true })
      .tap();
    await expect(page.locator(".phone-head h1")).not.toContainText(name);
  });
});
