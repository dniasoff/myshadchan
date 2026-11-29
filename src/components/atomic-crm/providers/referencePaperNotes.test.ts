import { describe, expect, it, vi } from "vitest";

import {
  REFERENCE_PAPER_MAX_BYTES,
  replaceReferencePaperFile,
  validateReferencePaperImage,
  validateReferencePaperImageType,
} from "./referencePaperNotes";

function picture(name: string, type: string, size = 12): File {
  return new File([new Uint8Array(size)], name, { type });
}

describe("reference paper note validation", () => {
  it("accepts JPEG and PNG pictures below 8 MiB", () => {
    expect(
      validateReferencePaperImage(picture("note.jpg", "image/jpeg")),
    ).toBeNull();
    expect(
      validateReferencePaperImage(picture("note.png", "image/png")),
    ).toBeNull();
  });

  it("rejects text-reading inputs and files at or above the limit", () => {
    expect(
      validateReferencePaperImageType(picture("note.pdf", "application/pdf")),
    ).toBeTruthy();
    expect(
      validateReferencePaperImage(
        picture("note.jpg", "image/jpeg", REFERENCE_PAPER_MAX_BYTES),
      ),
    ).toBeTruthy();
  });

  it("rolls back the replacement when removing the previous picture fails", async () => {
    const uploaded = {
      id: 901,
      storage_path: "account/reference/new.jpg",
    } as never;
    const upload = vi.fn().mockResolvedValue(uploaded);
    const removePrevious = vi
      .fn()
      .mockRejectedValue(new Error("delete failed"));
    const rollbackUpload = vi.fn().mockResolvedValue(undefined);

    await expect(
      replaceReferencePaperFile(upload, removePrevious, rollbackUpload),
    ).rejects.toThrow("delete failed");
    expect(rollbackUpload).toHaveBeenCalledWith(uploaded);
  });
});
