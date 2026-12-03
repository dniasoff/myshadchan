import { describe, expect, it } from "vitest";

import type { EntityFileSummary } from "../types";
import {
  isReferencePaperNoteFile,
  makeReferencePaperNoteFile,
  selectReferencePaperNotePageSlots,
  selectReferencePaperNoteFile,
  selectReferencePaperNoteFiles,
} from "./referencePaperNote";

const file = (overrides: Partial<EntityFileSummary>): EntityFileSummary => ({
  id: 1,
  account_id: 1,
  target_type: "reference",
  target_id: 42,
  storage_path: "1/reference/42/file.png",
  file_name: "paper.png",
  mime_type: "image/png",
  size_bytes: 100,
  visibility: "shared",
  created_at: "2026-01-01T00:00:00.000Z",
  ...overrides,
});

describe("reference paper note file selection", () => {
  it("ignores a newer ordinary image when selecting the saved paper note", () => {
    const paper = file({
      id: 10,
      file_name: "reference-paper-note-upload-42-1.png",
      created_at: "2026-11-29T21:30:01.000Z",
    });
    const ordinary = file({
      id: 11,
      file_name: "ordinary.png",
      created_at: "2026-11-29T21:30:02.000Z",
    });

    expect(selectReferencePaperNoteFile([ordinary, paper])).toBe(paper);
    expect(isReferencePaperNoteFile(ordinary)).toBe(false);
  });

  it("keeps a pre-discriminator uploaded paper note visible", () => {
    const legacy = file({ file_name: "phone-camera.jpg" });

    expect(isReferencePaperNoteFile(legacy)).toBe(true);
    expect(selectReferencePaperNoteFile([legacy])).toBe(legacy);
  });

  it("gives new uploads a durable paper-note filename", () => {
    const upload = makeReferencePaperNoteFile(
      new File(["image"], "camera.jpg", { type: "image/jpeg" }),
      42,
    );

    expect(upload.name).toMatch(/^reference-paper-note-upload-42-\d+\.jpg$/u);
    expect(upload.type).toBe("image/jpeg");
  });

  it("orders handwriting pages by their page suffix", () => {
    const pageTwo = file({
      id: 22,
      file_name: "reference-paper-note-handwriting-42-9-page-2.png",
    });
    const pageOne = file({
      id: 21,
      file_name: "reference-paper-note-handwriting-42-9-page-1.png",
    });

    expect(selectReferencePaperNoteFiles([pageTwo, pageOne])).toEqual([
      pageOne,
      pageTwo,
    ]);
  });

  it("keeps a cleared middle page as a gap during hydration", () => {
    const pageOne = file({
      id: 21,
      file_name: "reference-paper-note-handwriting-42-9-page-1.png",
    });
    const pageThree = file({
      id: 23,
      file_name: "reference-paper-note-handwriting-42-9-page-3.png",
    });

    expect(selectReferencePaperNotePageSlots([pageThree, pageOne])).toEqual([
      pageOne,
      null,
      pageThree,
    ]);
  });

  it("bounds untrusted page suffixes without allocating huge slot arrays", () => {
    const hugePage = file({
      file_name:
        "reference-paper-note-handwriting-42-9-page-999999999999999999999999.png",
    });
    const infinityPage = file({
      id: 2,
      file_name: "reference-paper-note-handwriting-42-9-page-Infinity.png",
    });

    expect(selectReferencePaperNotePageSlots([hugePage])).toEqual([hugePage]);
    expect(selectReferencePaperNotePageSlots([infinityPage])).toEqual([
      infinityPage,
    ]);
  });

  it("treats the newest replacement batch as authoritative if old pages remain", () => {
    const oldPageOne = file({
      id: 21,
      file_name: "reference-paper-note-handwriting-42-8-page-1.png",
    });
    const oldPageTwo = file({
      id: 22,
      file_name: "reference-paper-note-handwriting-42-8-page-2.png",
    });
    const newPageOne = file({
      id: 31,
      file_name: "reference-paper-note-handwriting-42-9-page-1.png",
    });
    const newPageTwo = file({
      id: 32,
      file_name: "reference-paper-note-handwriting-42-9-page-2.png",
    });

    expect(
      selectReferencePaperNoteFiles([
        oldPageOne,
        oldPageTwo,
        newPageOne,
        newPageTwo,
      ]),
    ).toEqual([newPageOne, newPageTwo]);
  });
});
