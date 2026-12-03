import { describe, expect, it, vi } from "vitest";
import { render } from "vitest-browser-react";
import {
  CoreAdminContext,
  RecordContextProvider,
  TestMemoryRouter,
} from "ra-core";

import { testI18nProvider } from "../providers/commons/i18nProvider";
import type { CrmDataProvider } from "../providers/types";
import type { InboxItem, ResumePhoto, ShidduchSummary } from "../types";
import { OriginalResumeTab } from "./OriginalResumeTab";

const { signInboxAttachmentUrl } = vi.hoisted(() => ({
  signInboxAttachmentUrl: vi.fn(),
}));

vi.mock("../providers/supabase/inboxAttachments", () => ({
  copyInboxAttachmentsToEntityFiles: vi.fn(),
  signInboxAttachmentUrl,
}));
vi.mock("../entity360/entityPaths", () => ({
  buildTabPath: () => "/shidduchim/7/resume",
}));
vi.mock("../entity360/useViewerRole", () => ({
  useViewerRole: () => ({ role: "parent_admin", isPending: false }),
}));
vi.mock("./ResumeDocument", () => ({
  ResumeDocument: () => null,
}));
vi.mock("../inbox/useParseResume", () => ({
  useParseResume: () => ({ parse: vi.fn() }),
}));

const buildCapture = (
  attachments: NonNullable<InboxItem["attachments"]>,
  rawText = "*Miriam Cohen*\nAge: 24\nHeight: 5'5\"\nLocation: Brooklyn\nEducation: Seminary and college",
): InboxItem =>
  ({
    id: 42,
    account_id: 1,
    created_at: "2026-01-01T00:00:00Z",
    source: "whatsapp",
    raw_text: rawText,
    subject: null,
    sender: null,
    sender_needs_confirmation: false,
    attachments,
    status: "resolved",
    resolved_shidduchim_id: 7,
    resolution_input: { resume_source_inbox_item_id: 42 },
  }) as InboxItem;

const renderTab = async (
  capture: InboxItem,
  existingPhoto: ResumePhoto | null = null,
) => {
  const dataProvider = {
    getList: vi.fn(async (resource: string) => {
      if (resource === "inbox_items") return { data: [capture], total: 1 };
      if (resource === "resumes") return { data: [], total: 0 };
      return { data: [], total: 0 };
    }),
    findResumePhotoBySource: vi.fn().mockResolvedValue(existingPhoto),
  } as unknown as CrmDataProvider;

  const screen = await render(
    <TestMemoryRouter>
      <CoreAdminContext
        dataProvider={dataProvider}
        i18nProvider={testI18nProvider}
      >
        <RecordContextProvider
          value={
            {
              id: 7,
              name_en: "Miriam Cohen",
            } as unknown as ShidduchSummary
          }
        >
          <OriginalResumeTab />
        </RecordContextProvider>
      </CoreAdminContext>
    </TestMemoryRouter>,
  );
  return { screen, dataProvider };
};

describe("OriginalResumeTab WhatsApp picture handling", () => {
  it("re-signs a stale persisted source URL for the private preview", async () => {
    signInboxAttachmentUrl.mockReset().mockResolvedValue("fresh-picture-url");
    const capture = buildCapture([
      {
        path: "1/inbox/42/photo.jpg",
        src: "expired-picture-url",
        title: "photo.jpg",
        type: "image/jpeg",
      },
    ]);

    const { screen } = await renderTab(capture);

    await expect.poll(() => signInboxAttachmentUrl.mock.calls.length).toBe(1);
    expect(signInboxAttachmentUrl).toHaveBeenCalledWith("1/inbox/42/photo.jpg");
    await expect
      .element(
        screen.getByRole("img", {
          name: "Private picture from WhatsApp: photo.jpg",
        }),
      )
      .toHaveAttribute("src", "fresh-picture-url");
  });

  it("shows a plain retryable preview error when signing fails", async () => {
    signInboxAttachmentUrl.mockReset().mockRejectedValue(new Error("expired"));
    const capture = buildCapture([
      {
        path: "1/inbox/42/photo.jpg",
        src: "expired-picture-url",
        title: "photo.jpg",
        type: "image/jpeg",
      },
    ]);

    const { screen } = await renderTab(capture);

    await expect
      .element(screen.getByText("Couldn't show this picture, try again."))
      .toBeInTheDocument();
  });

  it("explains that a JPEG/PNG is filed in Photo and retained in Files", async () => {
    signInboxAttachmentUrl.mockReset().mockResolvedValue("fresh-picture-url");
    const capture = buildCapture([
      {
        path: "1/inbox/42/photo.jpg",
        src: "expired-picture-url",
        title: "photo.jpg",
        type: "image/jpeg",
      },
    ]);

    const { screen } = await renderTab(capture);

    await expect
      .element(
        screen.getByText(
          "This picture is added to Photo automatically when you file it and kept in Files too.",
        ),
      )
      .toBeInTheDocument();
    expect(
      Array.from(screen.container.querySelectorAll("button")).filter(
        (button) => button.textContent?.trim() === "Use this picture as Photo",
      ),
    ).toHaveLength(0);
  });

  it("keeps the original resume picture available while automatic filing adds Photo", async () => {
    signInboxAttachmentUrl.mockReset().mockResolvedValue("fresh-picture-url");
    const capture = buildCapture(
      [
        {
          path: "1/inbox/42/resume.jpg",
          src: "expired-picture-url",
          title: "resume.jpg",
          type: "image/jpeg",
        },
      ],
      "Photo from Ronit\nSent from WhatsApp\nhttps://wa.me/972501234567",
    );

    const { screen } = await renderTab(capture);

    await expect
      .element(
        screen.getByText("This resume arrived as a picture.", {
          exact: true,
        }),
      )
      .toBeInTheDocument();
    await expect
      .element(screen.getByRole("button", { name: "Copy" }))
      .not.toBeInTheDocument();
    await expect
      .element(
        screen.getByText(
          "This message has no resume text. The resume is in the picture.",
        ),
      )
      .toBeInTheDocument();
    await expect
      .element(
        screen.getByRole("img", {
          name: "Private picture from WhatsApp: resume.jpg",
        }),
      )
      .toHaveClass("w-full", "object-contain");
    await expect
      .element(
        screen.getByRole("button", { name: "View original resume picture" }),
      )
      .toBeInTheDocument();
    await screen
      .getByRole("button", { name: "View original resume picture" })
      .click();
    await expect.element(screen.getByRole("dialog")).toBeInTheDocument();
    await expect
      .element(screen.getByRole("heading", { name: "Original resume picture" }))
      .toBeInTheDocument();
    await screen.getByRole("button", { name: "Close photo viewer" }).click();
    await expect.element(screen.getByRole("dialog")).not.toBeInTheDocument();
    await expect
      .element(screen.getByText("Photo from Ronit", { exact: false }))
      .toHaveClass("text-muted-foreground");
    await expect
      .element(
        screen.getByRole("button", { name: "Use this picture as Photo" }),
      )
      .toBeInTheDocument();
    await expect
      .element(
        screen.getByText(
          "This picture is added to Photo automatically when you file it and kept in Files too.",
        ),
      )
      .toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Try again" }),
    ).not.toBeInTheDocument();
  });

  it("does not claim a text-only footer is in a picture", async () => {
    const capture = buildCapture(
      [],
      "Photo from Ronit\nSent from WhatsApp\nhttps://wa.me/17327669090",
    );

    const { screen } = await renderTab(capture);

    await expect
      .element(
        screen.getByText(
          "This message has no resume text. The resume is in the picture.",
        ),
      )
      .not.toBeInTheDocument();
    await expect
      .element(
        screen.getByText("We couldn’t read this text automatically yet."),
      )
      .toBeInTheDocument();
    await expect
      .element(screen.getByRole("button", { name: "Try again" }))
      .toBeInTheDocument();
  });

  it("does not offer Photo promotion for HEIC or WebP captures", async () => {
    signInboxAttachmentUrl.mockReset().mockResolvedValue("fresh-picture-url");
    const capture = buildCapture([
      {
        path: "1/inbox/42/photo.heic",
        src: "expired-heic-url",
        title: "photo.heic",
        type: "image/heic",
      },
      {
        path: "1/inbox/42/photo.webp",
        src: "expired-webp-url",
        title: "photo.webp",
        type: "image/webp",
      },
    ]);

    const { screen } = await renderTab(capture);

    await expect
      .element(
        screen
          .getByText(
            "This picture type can't be used as the Photo yet; it stays safe in Files.",
          )
          .first(),
      )
      .toBeInTheDocument();
    expect(
      Array.from(screen.container.querySelectorAll("button")).filter(
        (button) => button.textContent?.trim() === "Use this picture as Photo",
      ),
    ).toHaveLength(0);
  });

  it("keeps explicit Photo promotion available after an automatic Photo was hidden", async () => {
    signInboxAttachmentUrl.mockReset().mockResolvedValue("fresh-picture-url");
    const capture = buildCapture(
      [
        {
          path: "1/inbox/42/photo.jpg",
          src: "expired-picture-url",
          title: "photo.jpg",
          type: "image/jpeg",
        },
      ],
      "Photo from Ronit\nSent from WhatsApp\nhttps://wa.me/17327669090",
    );

    const { screen } = await renderTab(capture, {
      id: 13,
      account_id: 1,
      resume_id: 55,
      path: "1/photos/shared/7/inbox-photo.jpg",
      uploaded_at: "2026-11-27T00:00:00.000Z",
      visibility: "shared",
      hidden_at: "2026-11-27T01:00:00.000Z",
    });

    await expect
      .element(
        screen.getByRole("button", { name: "Use this picture as Photo" }),
      )
      .toBeInTheDocument();
    await expect
      .element(
        screen.getByText(
          "This picture was removed from Photo. Use this picture as Photo to restore it; it stays in Files too.",
        ),
      )
      .toBeInTheDocument();
    await expect
      .element(
        screen.getByText(
          "This picture is added to Photo automatically when you file it and kept in Files too.",
        ),
      )
      .not.toBeInTheDocument();
  });
});
