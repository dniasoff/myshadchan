import { APP_URL, expect, test } from "./fixtures";

test("every reference call opens one picture-only Notes box", async ({
  page,
  createMember,
  createSingle,
  createShidduch,
  signIn,
}) => {
  const member = await createMember({
    first_name: "Ronit",
    last_name: "Notes",
    email: `e2e-reference-notes-${Date.now()}@example.com`,
  });
  const single = await createSingle({ member, first_name_en: "Chaya Notes" });
  const shidduch = await createShidduch({
    accountId: single.account_id,
    singleId: single.id,
    nameEn: "Yanky Notes",
  });

  await page.route("**/rest/v1/resumes**", async (route) => {
    if (route.request().method() !== "GET") return route.continue();
    await route.fulfill({
      status: 200,
      contentType: "application/json",
      headers: {
        "content-range": "0-0/1",
        "access-control-expose-headers": "Content-Range",
      },
      body: JSON.stringify([
        {
          id: 101,
          account_id: single.account_id,
          shidduchim_id: shidduch.id,
          files: [],
          extracted: null,
          sections: {
            learningHistory: [],
            references: [
              {
                name: "Mrs Devora Gold",
                relationship: "Teacher",
                phone: "555-888-9999",
              },
              {
                name: "Mr Unlinked Gold",
                relationship: "Neighbor",
                phone: "555-777-1111",
              },
            ],
            additionalSections: [],
          },
          created_at: "2026-01-01T00:00:00.000Z",
        },
      ]),
    });
  });
  await page.route(
    "**/rest/v1/rpc/create_reference_for_shidduch",
    async (route) => {
      if (route.request().method() !== "POST") return route.continue();
      await route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({
          id: 902,
          account_id: single.account_id,
          name_en: "Mr Unlinked Gold",
          name_he: null,
          relationship: "Neighbor",
          phone: "555-777-1111",
          school: null,
          grad_year: null,
          created_at: "2026-01-02T00:00:00.000Z",
        }),
      });
    },
  );
  await page.route("**/rest/v1/reference_links**", async (route) => {
    if (route.request().method() !== "GET") return route.continue();
    const referenceId = new URL(route.request().url()).searchParams.get(
      "reference_id",
    );
    const link = referenceId?.endsWith("902")
      ? {
          id: 1902,
          account_id: single.account_id,
          reference_id: 902,
          shidduchim_id: shidduch.id,
          resume_id: null,
          call_status: "not_started",
          what_they_said: null,
          conversation_log: [],
          relationship_override: null,
          reference_name_en: "Mr Unlinked Gold",
          reference_name_he: null,
          reference_phone: "555-777-1111",
          effective_relationship: "Neighbor",
          conversation_log_count: 0,
          created_at: "2026-01-02T00:00:00.000Z",
        }
      : {
          id: 1801,
          account_id: single.account_id,
          reference_id: 42,
          shidduchim_id: shidduch.id,
          resume_id: 101,
          call_status: "not_started",
          what_they_said: null,
          conversation_log: [],
          relationship_override: null,
          reference_name_en: "Mrs Devora Gold",
          reference_name_he: null,
          reference_phone: "555-888-9999",
          effective_relationship: "Teacher",
          conversation_log_count: 0,
          created_at: "2026-01-01T00:00:00.000Z",
        };
    await route.fulfill({
      status: 200,
      contentType: "application/json",
      headers: {
        "content-range": "0-0/1",
        "access-control-expose-headers": "Content-Range",
      },
      body: JSON.stringify([link]),
    });
  });

  await signIn(page, member.email!);
  await page.goto(`${APP_URL}/#/shidduchim/${shidduch.id}/resume`);
  await page.setViewportSize({ width: 390, height: 844 });

  await page
    .getByRole("button", { name: /Open note for Mrs Devora Gold/ })
    .click();
  await expect(
    page.getByRole("dialog", { name: "Note for Mrs Devora Gold" }),
  ).toBeVisible();
  await expect(page.getByRole("tab", { name: "Type" })).toBeVisible();
  await expect(page.getByRole("tab", { name: "Write with pen" })).toBeVisible();
  await expect(
    page.getByRole("tab", { name: "Upload paper notes" }),
  ).toBeVisible();

  const typedNote = page.getByRole("textbox", {
    name: "What Mrs Devora Gold said",
  });
  await expect(typedNote).toBeVisible();
  const initialHeight = await typedNote.evaluate((element) => {
    const textarea = element as unknown as {
      getBoundingClientRect: () => { height: number };
    };
    return textarea.getBoundingClientRect().height;
  });
  await expect(typedNote).toHaveCSS("field-sizing", "fixed");
  await expect(typedNote).toHaveCSS("overflow-y", "auto");
  await expect(typedNote).toHaveCSS("resize", "none");

  const longNote =
    "The reference shared a detailed answer about the family, school, and community. ".repeat(
      70,
    );
  expect(longNote.length).toBeGreaterThan(5000);
  await typedNote.fill(longNote);
  await typedNote.press("End");

  const noteMetrics = await typedNote.evaluate((element) => {
    const textarea = element as unknown as {
      getBoundingClientRect: () => { height: number };
      clientHeight: number;
      scrollHeight: number;
      scrollTop: number;
    };
    return {
      height: textarea.getBoundingClientRect().height,
      clientHeight: textarea.clientHeight,
      scrollHeight: textarea.scrollHeight,
      scrollTop: textarea.scrollTop,
    };
  });
  expect(noteMetrics.height).toBe(initialHeight);
  expect(noteMetrics.scrollHeight).toBeGreaterThan(noteMetrics.clientHeight);
  expect(noteMetrics.scrollTop).toBeGreaterThan(0);
  await expect(page.getByRole("button", { name: "Save note" })).toBeVisible();
  await expect(page.getByRole("button", { name: "Cancel" })).toBeVisible();

  for (const label of ["Type", "Write with pen", "Upload paper notes"]) {
    const button = page.getByRole("tab", { name: label });
    await expect(button).toHaveCSS("min-height", "44px");
    await expect
      .poll(() =>
        button.evaluate((element) => {
          const buttonElement = element as unknown as {
            getBoundingClientRect: () => { height: number };
            scrollWidth: number;
            clientWidth: number;
            scrollHeight: number;
            clientHeight: number;
          };
          const rect = buttonElement.getBoundingClientRect();
          return (
            rect.height >= 44 &&
            buttonElement.scrollWidth <= buttonElement.clientWidth &&
            buttonElement.scrollHeight <= buttonElement.clientHeight
          );
        }),
      )
      .toBe(true);
  }

  await page.getByRole("tab", { name: "Write with pen" }).click();
  await expect(
    page.getByLabel("Handwriting canvas", { exact: true }),
  ).toBeVisible();
  await expect(
    page.getByRole("button", { name: "Save picture(s)" }),
  ).toBeVisible();
  await expect
    .poll(() =>
      page
        .getByRole("button", { name: "Save picture(s)" })
        .evaluate((element) => {
          const buttonElement = element as unknown as {
            getBoundingClientRect: () => { height: number };
            scrollWidth: number;
            clientWidth: number;
            scrollHeight: number;
            clientHeight: number;
          };
          const rect = buttonElement.getBoundingClientRect();
          return (
            rect.height >= 44 &&
            buttonElement.scrollWidth <= buttonElement.clientWidth &&
            buttonElement.scrollHeight <= buttonElement.clientHeight
          );
        }),
    )
    .toBe(true);
  await expect(
    page.getByText(/Nothing is read or converted to text/),
  ).toHaveCount(0);

  const firstCanvas = page.getByLabel("Handwriting canvas", { exact: true });
  const firstCanvasBox = await firstCanvas.boundingBox();
  if (!firstCanvasBox) throw new Error("Handwriting canvas not found");
  const firstPenEvent = {
    bubbles: true,
    pointerId: 31,
    pointerType: "pen",
    isPrimary: true,
    clientX: firstCanvasBox.x + 24,
    pressure: 0.7,
  };
  await firstCanvas.dispatchEvent("pointerdown", {
    ...firstPenEvent,
    clientY: firstCanvasBox.y + 24,
  });
  await firstCanvas.dispatchEvent("pointermove", {
    ...firstPenEvent,
    clientY: firstCanvasBox.y + firstCanvasBox.height - 8,
  });
  await firstCanvas.dispatchEvent("pointermove", {
    ...firstPenEvent,
    clientY: firstCanvasBox.y + firstCanvasBox.height + 24,
  });
  await firstCanvas.dispatchEvent("pointerup", {
    ...firstPenEvent,
    clientY: firstCanvasBox.y + firstCanvasBox.height + 24,
  });
  await expect(page.getByRole("button", { name: "Page 2" })).toBeVisible();
  const secondCanvas = page.getByLabel("Handwriting canvas Page 2");
  const secondCanvasBox = await secondCanvas.boundingBox();
  if (!secondCanvasBox) throw new Error("Page 2 handwriting canvas not found");
  const secondPenEvent = {
    bubbles: true,
    pointerId: 32,
    pointerType: "pen",
    isPrimary: true,
    clientX: secondCanvasBox.x + 48,
    clientY: secondCanvasBox.y + 36,
    pressure: 0.6,
  };
  await secondCanvas.dispatchEvent("pointerdown", secondPenEvent);
  await secondCanvas.dispatchEvent("pointerup", secondPenEvent);
  const crossingPageTwoEvent = {
    ...secondPenEvent,
    pointerId: 33,
    clientY: secondCanvasBox.y + secondCanvasBox.height - 8,
  };
  await secondCanvas.dispatchEvent("pointerdown", {
    ...crossingPageTwoEvent,
    clientY: secondCanvasBox.y + 24,
  });
  await secondCanvas.dispatchEvent("pointermove", crossingPageTwoEvent);
  await secondCanvas.dispatchEvent("pointermove", {
    ...crossingPageTwoEvent,
    clientY: secondCanvasBox.y + secondCanvasBox.height + 24,
  });
  await secondCanvas.dispatchEvent("pointerup", {
    ...crossingPageTwoEvent,
    clientY: secondCanvasBox.y + secondCanvasBox.height + 24,
  });
  await expect(page.getByRole("button", { name: "Page 3" })).toBeVisible();
  await page.getByRole("button", { name: "Save picture(s)" }).click();
  await expect(page.getByRole("status")).toContainText("Saved pages 1, 2, 3.");
  await page.getByRole("button", { name: "Cancel" }).click();
  await page
    .getByRole("button", { name: /Open note for Mrs Devora Gold/ })
    .click();
  await expect(page.getByRole("button", { name: "Edit" })).toBeVisible();
  await page.getByRole("button", { name: "Edit" }).click();
  await expect(page.getByRole("button", { name: "Page 3" })).toBeVisible();
  await page.getByRole("button", { name: "Save picture(s)" }).click();
  await expect(page.getByRole("status")).toContainText("Saved pages 1, 2, 3.");

  await page.getByRole("tab", { name: "Upload paper notes" }).click();
  await expect(page.getByRole("button", { name: "Files" })).toBeVisible();
  await expect(page.getByRole("button", { name: "Camera" })).toBeVisible();
  await expect(
    page.getByText(/Nothing is read or converted to text/),
  ).toBeVisible();

  await page.getByRole("button", { name: "Cancel" }).click();

  // The phone action opens the bottom call-capture sheet. Its Notes action
  // must reach the same shared editor at the narrow Galaxy-sized viewport.
  await page
    .getByRole("button", { name: "Log a call", exact: true })
    .first()
    .click();
  await expect(
    page.getByRole("button", { name: "Notes", exact: true }),
  ).toBeVisible();
  await page.getByRole("button", { name: "Notes", exact: true }).click();
  await expect(
    page.getByRole("tab", { name: "Upload paper notes", exact: true }),
  ).toBeVisible();
  await page.getByRole("tab", { name: "Write with pen", exact: true }).click();
  const callCanvas = page.getByLabel("Handwriting canvas", { exact: true });
  await expect(callCanvas).toBeVisible();
  await expect(callCanvas).toHaveCSS("touch-action", "pan-y");
  await expect(
    page.getByRole("button", { name: "Save picture(s)", exact: true }),
  ).toBeVisible();

  await page.getByRole("button", { name: "Cancel", exact: true }).click();
  await page.getByRole("button", { name: "Close", exact: true }).click();
  await page
    .getByRole("button", { name: /Open note for Mr Unlinked Gold/ })
    .click();
  await expect(
    page.getByRole("dialog", { name: "Note for Mr Unlinked Gold" }),
  ).toBeVisible();
  await expect(page.getByRole("tab", { name: "Type" })).toBeVisible();
});
