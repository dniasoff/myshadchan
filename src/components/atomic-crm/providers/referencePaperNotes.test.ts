import { describe, expect, it, vi } from "vitest";

import {
  REFERENCE_PAPER_MAX_BYTES,
  deleteReferencePaperFiles,
  replaceReferencePaperFiles,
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

  it("keeps the replacement when removing the previous picture fails", async () => {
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
    ).resolves.toBe(uploaded);
    expect(rollbackUpload).not.toHaveBeenCalled();
  });

  it("rolls back every uploaded page when a later page fails", async () => {
    const first = {
      id: 901,
      storage_path: "account/reference/page-1.png",
    } as never;
    const upload = vi
      .fn()
      .mockResolvedValueOnce(first)
      .mockRejectedValueOnce(new Error("page 2 failed"));
    const rollbackUpload = vi.fn().mockResolvedValue(undefined);

    await expect(
      replaceReferencePaperFiles([upload, upload], [], rollbackUpload),
    ).rejects.toThrow("page 2 failed");
    expect(rollbackUpload).toHaveBeenCalledExactlyOnceWith(first);
  });

  it("keeps every replacement when a later old-page delete fails", async () => {
    const first = {
      id: 901,
      storage_path: "account/reference/new-page-1.png",
    } as never;
    const second = {
      id: 902,
      storage_path: "account/reference/new-page-2.png",
    } as never;
    const upload = vi
      .fn()
      .mockResolvedValueOnce(first)
      .mockResolvedValueOnce(second);
    const removePrevious = [
      vi.fn().mockResolvedValue(undefined),
      vi.fn().mockRejectedValue(new Error("old page 2 delete failed")),
    ];
    const rollbackUpload = vi.fn().mockResolvedValue(undefined);

    await expect(
      replaceReferencePaperFiles(
        [upload, upload],
        removePrevious,
        rollbackUpload,
      ),
    ).resolves.toEqual([first, second]);
    await vi.waitFor(() => {
      expect(removePrevious[0]).toHaveBeenCalledOnce();
      expect(removePrevious[1]).toHaveBeenCalledOnce();
    });
    expect(rollbackUpload).not.toHaveBeenCalled();
  });

  it("attempts every page concurrently and reports partial delete failure", async () => {
    const files = [
      { id: 1, storage_path: "page-1.png" },
      { id: 2, storage_path: "page-2.png" },
      { id: 3, storage_path: "page-3.png" },
    ];
    let active = 0;
    let peak = 0;
    const remove = vi.fn().mockImplementation(async (file) => {
      active += 1;
      peak = Math.max(peak, active);
      await Promise.resolve();
      active -= 1;
      if (file.id === 2) throw new Error("page 2 failed");
    });

    await expect(deleteReferencePaperFiles(files, remove)).rejects.toThrow(
      "Some saved pages remain",
    );
    expect(remove).toHaveBeenCalledTimes(3);
    expect(peak).toBe(3);
  });

  it("supports clearing both single-page and multi-page saved batches", async () => {
    const remove = vi.fn().mockResolvedValue(undefined);
    const singlePage = [{ id: 11, storage_path: "single-page.png" }];
    const multiPage = [
      { id: 21, storage_path: "page-1.png" },
      { id: 22, storage_path: "page-2.png" },
      { id: 23, storage_path: "page-3.png" },
    ];

    await expect(deleteReferencePaperFiles(singlePage, remove)).resolves.toBe(
      undefined,
    );
    await expect(deleteReferencePaperFiles(multiPage, remove)).resolves.toBe(
      undefined,
    );
    expect(remove).toHaveBeenCalledTimes(4);
  });
});
