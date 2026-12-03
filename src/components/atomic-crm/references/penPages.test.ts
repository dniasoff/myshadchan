import { describe, expect, it } from "vitest";

import {
  hasPenInk,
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
});
