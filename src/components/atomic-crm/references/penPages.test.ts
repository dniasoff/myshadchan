import { describe, expect, it } from "vitest";

import {
  ensurePenPageCount,
  canEditPenPages,
  canReuseSavedPenPages,
  hasPenInk,
  normalizePublishedPenPages,
  splitStrokeAcrossPages,
  type Point,
  type Stroke,
} from "./penPages";

const stroke = (points: Point[]): Stroke => ({
  colour: "#111827",
  thickness: "thin",
  points,
});

describe("pen pages", () => {
  it("locks edits while saving and re-enables them afterward", () => {
    expect(canEditPenPages(true)).toBe(false);
    expect(canEditPenPages(false)).toBe(true);
  });

  it("keeps a stroke continuous when it crosses a page edge", () => {
    const pages = splitStrokeAcrossPages(
      [
        { x: 16, y: 380, pressure: 0.5 },
        { x: 80, y: 460, pressure: 0.7 },
      ],
      420,
    );

    expect(pages).toHaveLength(2);
    expect(pages[0]).toEqual([
      { x: 16, y: 380, pressure: 0.5 },
      { x: 48, y: 420, pressure: 0.6 },
    ]);
    expect(pages[1]).toEqual([
      { x: 48, y: 0, pressure: 0.6 },
      { x: 80, y: 40, pressure: 0.7 },
    ]);
  });

  it("recognizes blank pages without saving them", () => {
    expect(hasPenInk([stroke([])])).toBe(false);
    expect(hasPenInk([stroke([{ x: 1, y: 1, pressure: 0.5 }])])).toBe(true);
  });

  it("reuses unchanged saved pages instead of re-encoding their backgrounds", () => {
    expect(
      canReuseSavedPenPages(
        [
          { strokes: [], hasBackground: true },
          { strokes: [], hasBackground: true },
          { strokes: [], hasBackground: false },
        ],
        [1, 2],
      ),
    ).toBe(true);
    expect(
      canReuseSavedPenPages(
        [
          {
            strokes: [stroke([{ x: 1, y: 1, pressure: 0.5 }])],
            hasBackground: true,
          },
          { strokes: [], hasBackground: true },
        ],
        [1, 2],
      ),
    ).toBe(false);
  });

  it("does not compound ink across same-mounted save cycles", () => {
    const firstSave = normalizePublishedPenPages(
      [
        {
          strokes: [stroke([{ x: 8, y: 8, pressure: 0.5 }])],
          hasBackground: false,
        },
      ],
      [1],
    );
    expect(firstSave).toEqual([{ strokes: [], hasBackground: true }]);

    const secondSave = normalizePublishedPenPages(
      [
        {
          ...firstSave[0],
          strokes: [stroke([{ x: 24, y: 24, pressure: 0.5 }])],
        },
      ],
      [1],
    );
    expect(secondSave).toEqual([{ strokes: [], hasBackground: true }]);
    expect(canReuseSavedPenPages(secondSave, [1])).toBe(true);
  });

  it("preserves a stroke added after the save snapshot for the next save", () => {
    const snapshot = [
      {
        strokes: [stroke([{ x: 8, y: 8, pressure: 0.5 }])],
        hasBackground: false,
      },
    ];
    const editedDuringSave = [
      {
        ...snapshot[0],
        strokes: [
          ...snapshot[0].strokes,
          stroke([{ x: 24, y: 24, pressure: 0.5 }]),
        ],
      },
    ];

    const afterPublish = normalizePublishedPenPages(
      editedDuringSave,
      [1],
      snapshot,
    );

    expect(afterPublish[0].strokes).toHaveLength(1);
    expect(afterPublish[0].strokes[0].points[0].x).toBe(24);
    expect(canReuseSavedPenPages(afterPublish, [1])).toBe(false);

    const nextSave = normalizePublishedPenPages(afterPublish, [1]);
    expect(nextSave).toEqual([{ strokes: [], hasBackground: true }]);
  });

  it("normalizes untouched pages while preserving edits on another page", () => {
    const snapshot = [
      {
        strokes: [stroke([{ x: 8, y: 8, pressure: 0.5 }])],
        hasBackground: false,
      },
      {
        strokes: [stroke([{ x: 12, y: 12, pressure: 0.5 }])],
        hasBackground: false,
      },
    ];
    const editedDuringSave = snapshot.map((page) => ({
      ...page,
      strokes: page.strokes.map((savedStroke) => ({
        ...savedStroke,
        points: [...savedStroke.points],
      })),
    }));
    editedDuringSave[1].strokes.push(stroke([{ x: 24, y: 24, pressure: 0.5 }]));

    const afterPublish = normalizePublishedPenPages(
      editedDuringSave,
      [1, 2],
      snapshot,
    );

    expect(afterPublish).toEqual([
      { strokes: [], hasBackground: true },
      {
        strokes: [stroke([{ x: 24, y: 24, pressure: 0.5 }])],
        hasBackground: true,
      },
    ]);
  });

  it("keeps only points added to the saved last stroke", () => {
    const saved = stroke([{ x: 8, y: 8, pressure: 0.5 }]);
    const afterPublish = normalizePublishedPenPages(
      [
        {
          strokes: [
            {
              ...saved,
              points: [...saved.points, { x: 24, y: 24, pressure: 0.5 }],
            },
          ],
          hasBackground: false,
        },
      ],
      [1],
      [{ strokes: [saved], hasBackground: false }],
    );

    expect(afterPublish[0].strokes).toEqual([
      stroke([{ x: 24, y: 24, pressure: 0.5 }]),
    ]);
  });

  it("keeps a cleared middle page blank across reopen and re-save", () => {
    const saved = normalizePublishedPenPages(
      [
        {
          strokes: [stroke([{ x: 8, y: 8, pressure: 0.5 }])],
          hasBackground: false,
        },
        { strokes: [], hasBackground: false },
        {
          strokes: [stroke([{ x: 24, y: 24, pressure: 0.5 }])],
          hasBackground: false,
        },
      ],
      [1, 3],
    );

    expect(saved).toEqual([
      { strokes: [], hasBackground: true },
      { strokes: [], hasBackground: false },
      { strokes: [], hasBackground: true },
    ]);
    expect(canReuseSavedPenPages(saved, [1, 3])).toBe(true);

    const reopenedAndSaved = normalizePublishedPenPages(saved, [1, 3]);
    expect(reopenedAndSaved).toEqual(saved);
  });

  it("reuses unchanged pages when a saved batch has a middle-page gap", () => {
    expect(
      canReuseSavedPenPages(
        [
          { strokes: [], hasBackground: true },
          { strokes: [], hasBackground: false },
          { strokes: [], hasBackground: true },
        ],
        [1, 3],
      ),
    ).toBe(true);
  });

  it("grows through page 3 and up to the 20-page cap", () => {
    let pageCount = 1;
    for (let pageIndex = 1; pageIndex < 20; pageIndex += 1) {
      pageCount = ensurePenPageCount(pageCount, pageIndex, 20) ?? pageCount;
      expect(pageCount).toBe(pageIndex + 1);
    }

    expect(pageCount).toBe(20);
    expect(ensurePenPageCount(pageCount, 19, 20)).toBe(20);
    expect(ensurePenPageCount(pageCount, 20, 20)).toBeNull();
  });
});
