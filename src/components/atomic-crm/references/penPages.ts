export type PenColour = "#111827" | "#1d4ed8" | "#dc2626";
export type PenThickness = "thin" | "thick";
export type Point = { x: number; y: number; pressure: number };
export type Stroke = {
  colour: PenColour;
  thickness: PenThickness;
  points: Point[];
};

export const MAX_PEN_PAGES = 20;

/** Return the page count needed for a requested page, or null at the cap. */
export function ensurePenPageCount(
  currentPageCount: number,
  requestedPageIndex: number,
  maxPages: number,
): number | null {
  if (
    currentPageCount < 1 ||
    requestedPageIndex < 0 ||
    requestedPageIndex >= maxPages
  )
    return null;
  return Math.max(currentPageCount, requestedPageIndex + 1);
}

/** Split a continuous stroke into page-local point lists without dropping the edge. */
export function splitStrokeAcrossPages(
  points: readonly Point[],
  pageHeight: number,
): Point[][] {
  if (points.length === 0 || pageHeight <= 0) return [];
  const pages: Point[][] = [[]];
  const add = (page: number, point: Point) => {
    while (pages.length <= page) pages.push([]);
    const target = pages[page];
    if (
      target.length === 0 ||
      target.at(-1)?.x !== point.x ||
      target.at(-1)?.y !== point.y
    )
      target.push(point);
  };

  let previous = points[0];
  let previousPage = Math.max(0, Math.floor(previous.y / pageHeight));
  add(previousPage, {
    ...previous,
    y: previous.y - previousPage * pageHeight,
  });
  for (const current of points.slice(1)) {
    const currentPage = Math.max(0, Math.floor(current.y / pageHeight));
    if (currentPage === previousPage) {
      add(currentPage, {
        ...current,
        y: current.y - currentPage * pageHeight,
      });
    } else {
      const direction = currentPage > previousPage ? 1 : -1;
      let page = previousPage;
      let from = previous;
      while (page !== currentPage) {
        const edge =
          direction > 0 ? (page + 1) * pageHeight : page * pageHeight;
        const denominator = current.y - from.y;
        const ratio = denominator === 0 ? 0 : (edge - from.y) / denominator;
        const edgePoint = {
          x: from.x + (current.x - from.x) * ratio,
          y: edge,
          pressure: from.pressure + (current.pressure - from.pressure) * ratio,
        };
        add(page, {
          ...edgePoint,
          y: edge - page * pageHeight,
        });
        page += direction;
        add(page, {
          ...edgePoint,
          y: edge - page * pageHeight,
        });
        from = edgePoint;
      }
      add(currentPage, {
        ...current,
        y: current.y - currentPage * pageHeight,
      });
      previousPage = currentPage;
    }
    previous = current;
  }
  return pages;
}

export function hasPenInk(strokes: readonly Stroke[]): boolean {
  return strokes.some((stroke) => stroke.points.length > 0);
}

/** Pen-page edits are disabled for the full duration of a save. */
export function canEditPenPages(isSaving: boolean): boolean {
  return !isSaving;
}

function samePoint(left: Point, right: Point): boolean {
  return (
    left.x === right.x && left.y === right.y && left.pressure === right.pressure
  );
}

function sameStroke(left: Stroke, right: Stroke): boolean {
  return (
    left.colour === right.colour &&
    left.thickness === right.thickness &&
    left.points.length === right.points.length &&
    left.points.every((point, index) => samePoint(point, right.points[index]))
  );
}

function appendedStrokeTail(
  current: readonly Stroke[],
  snapshot: readonly Stroke[],
): Stroke[] | null {
  if (current.length < snapshot.length) return null;
  const tail: Stroke[] = [];
  for (let index = 0; index < snapshot.length; index += 1) {
    const savedStroke = snapshot[index];
    const currentStroke = current[index];
    if (sameStroke(currentStroke, savedStroke)) continue;
    const isLastSavedStroke = index === snapshot.length - 1;
    const hasSavedPointsAsPrefix =
      currentStroke.colour === savedStroke.colour &&
      currentStroke.thickness === savedStroke.thickness &&
      currentStroke.points.length > savedStroke.points.length &&
      savedStroke.points.every((point, pointIndex) =>
        samePoint(point, currentStroke.points[pointIndex]),
      );
    if (!isLastSavedStroke || !hasSavedPointsAsPrefix) return null;
    tail.push({
      ...currentStroke,
      points: currentStroke.points.slice(savedStroke.points.length),
    });
  }
  tail.push(...current.slice(snapshot.length));
  return tail;
}

/**
 * Make the newly published raster authoritative for the pages it represents.
 * Keeping the encoded strokes would paint the same ink twice when the saved
 * image is hydrated as the page background, and would force needless uploads
 * on the next save.
 */
export function normalizePublishedPenPages<
  T extends { strokes: Stroke[]; hasBackground: boolean },
>(
  pages: readonly T[],
  publishedPageNumbers: readonly number[],
  snapshotPages?: readonly T[],
): T[] {
  const published = new Set(publishedPageNumbers);
  return pages.map((page, index) =>
    published.has(index + 1)
      ? (() => {
          if (!snapshotPages)
            return { ...page, strokes: [], hasBackground: true };
          const snapshotPage = snapshotPages[index];
          if (!snapshotPage) return page;
          const tail = appendedStrokeTail(page.strokes, snapshotPage.strokes);
          return tail === null
            ? page
            : { ...page, strokes: tail, hasBackground: true };
        })()
      : page,
  );
}

/** True when an edit contains no changes that require re-encoding saved pages. */
export function canReuseSavedPenPages(
  pages: readonly { strokes: readonly Stroke[]; hasBackground: boolean }[],
  savedPageNumbers: readonly number[],
): boolean {
  const saved = new Set(
    savedPageNumbers.filter(
      (page) =>
        Number.isSafeInteger(page) && page >= 1 && page <= MAX_PEN_PAGES,
    ),
  );
  if (saved.size === 0) return false;
  const highestSavedPage = Math.max(...saved);
  if (pages.length < highestSavedPage) return false;
  return pages.every((page, index) => {
    const isSavedPage = saved.has(index + 1);
    return isSavedPage
      ? page.hasBackground && !hasPenInk(page.strokes)
      : !page.hasBackground && !hasPenInk(page.strokes);
  });
}
