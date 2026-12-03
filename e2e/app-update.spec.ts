import { test, expect, APP_URL } from "./fixtures";

test.use({ viewport: { width: 390, height: 844 } });

test("shows the update bar when version.json reports a newer build", async ({
  page,
  createMember,
  createSingle,
  signIn,
}) => {
  const member = await createMember({
    first_name: "Version",
    last_name: "Check",
    email: `app-update-${Date.now()}@example.com`,
  });
  await createSingle({ member, first_name_en: "Version" });

  await page.route("**/version.json*", async (route) => {
    await route.fulfill({
      contentType: "application/json",
      body: JSON.stringify({ commitSha: "e2e-remote-build" }),
    });
  });

  await signIn(page, member.email!);
  await page.goto(`${APP_URL}/#/settings`);

  await expect(
    page.getByText("A new version is ready. Tap to update"),
  ).toBeVisible();
  const updateButton = page.getByRole("button", { name: "Update" });
  await expect(updateButton).toBeVisible();

  const navigation = page.waitForEvent("framenavigated");
  await updateButton.click();
  await navigation;
});
