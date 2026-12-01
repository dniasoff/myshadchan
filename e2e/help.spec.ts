import { APP_URL, expect, test } from "./fixtures";

test.use({ viewport: { width: 390, height: 844 } });

test("opens Help from the phone More menu", async ({
  page,
  createMember,
  createSingle,
  signIn,
}) => {
  const member = await createMember({
    first_name: "Ada",
    last_name: "Shadchan",
    email: `e2e-help-${Date.now()}@example.com`,
  });
  await createSingle({ member, first_name_en: "Chaya" });

  await signIn(page, member.email!);
  await page.getByRole("button", { name: "More" }).click();

  const helpItem = page.getByRole("menuitem", { name: "Help" });
  await expect(helpItem).toBeVisible();
  await expect(helpItem).toHaveCSS("min-height", "44px");
  await helpItem.click();

  await expect(page).toHaveURL(`${APP_URL}/#/help`);
  await expect(
    page.getByRole("heading", { name: "How MyShadchan works" }),
  ).toBeVisible();
  await expect(page.getByText("Documents", { exact: false })).toBeVisible();
  await expect(
    page.getByText("Move back one step", { exact: false }),
  ).toBeVisible();
  await expect(
    page.getByText("Upload paper notes", { exact: false }),
  ).toBeVisible();
  expect(
    await page
      .locator("body")
      .evaluate(
        (body) => (body as unknown as { scrollWidth: number }).scrollWidth,
      ),
  ).toBeLessThanOrEqual(390);
});
