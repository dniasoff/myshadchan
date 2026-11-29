import { describe, expect, it, vi } from "vitest";
import { render } from "vitest-browser-react";
import { CoreAdminContext, TestMemoryRouter } from "ra-core";

import { testI18nProvider } from "../providers/commons/i18nProvider";
import type { CrmDataProvider } from "../providers/types";
import type { ReferenceLinkSummary } from "../types";
import { ReferencePaperNotePreview } from "./ReferencePaperNotePreview";

const link: ReferenceLinkSummary = {
  id: 801,
  account_id: 1,
  reference_id: 42,
  shidduchim_id: 7,
  call_status: "answered",
  what_they_said: null,
  conversation_log: [],
  conversation_log_count: 0,
  reference_name_en: "Chana Levy",
  shidduch_name_en: "Yanky Levy",
  created_at: "2026-01-01T00:00:00Z",
};

describe("ReferencePaperNotePreview", () => {
  it("shows a saved private paper note picture for a call-log link", async () => {
    const dataProvider = {
      getList: vi.fn(async () => ({
        data: [
          {
            id: 56,
            account_id: 1,
            target_type: "reference",
            target_id: 42,
            storage_path: "private/files/ordinary.png",
            file_name: "ordinary.png",
            mime_type: "image/png",
            size_bytes: 1234,
            visibility: "shared",
            created_at: "2026-11-29T21:30:00.000Z",
          },
          {
            id: 55,
            account_id: 1,
            target_type: "reference",
            target_id: 42,
            storage_path: "private/notes/paper.jpg",
            file_name: "paper.jpg",
            mime_type: "image/jpeg",
            size_bytes: 1234,
            visibility: "shared",
            created_at: "2026-01-01T00:00:00Z",
          },
        ],
        total: 1,
      })),
      signEntityFileUrl: vi.fn().mockResolvedValue("blob:paper-note"),
    } as unknown as CrmDataProvider;

    const screen = await render(
      <TestMemoryRouter>
        <CoreAdminContext
          dataProvider={dataProvider}
          i18nProvider={testI18nProvider}
        >
          <ReferencePaperNotePreview link={link} />
        </CoreAdminContext>
      </TestMemoryRouter>,
    );

    await expect
      .element(screen.getByTestId("paper-note-preview"))
      .toBeVisible();
    await expect
      .element(screen.getByRole("img", { name: "Saved paper note" }))
      .toHaveAttribute("src", "blob:paper-note");
    expect(dataProvider.signEntityFileUrl).toHaveBeenCalledWith({
      storagePath: "private/notes/paper.jpg",
      fileName: "paper.jpg",
      inline: true,
    });
    expect(dataProvider.getList).toHaveBeenCalledWith(
      "entity_files_summary",
      expect.objectContaining({
        filter: { target_type: "reference", target_id: 42 },
      }),
    );
  });
});
