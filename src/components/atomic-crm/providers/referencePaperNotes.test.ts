import { describe, expect, it } from "vitest";

import {
  REFERENCE_PAPER_MAX_BYTES,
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
});
