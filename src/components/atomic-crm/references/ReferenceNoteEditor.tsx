import { useCallback, useEffect, useRef, useState } from "react";
import type { ChangeEvent, PointerEvent, ReactElement } from "react";
import { useDataProvider, useNotify, useRefresh, useTranslate } from "ra-core";
import { Eraser, PenLine, RotateCcw, Upload } from "lucide-react";

import { Button } from "@/components/ui/button";
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetHeader,
  SheetTitle,
} from "@/components/ui/sheet";
import { Textarea } from "@/components/ui/textarea";
import { cn } from "@/lib/utils";

import type { CrmDataProvider } from "../providers/types";
import {
  REFERENCE_PAPER_ACCEPT,
  REFERENCE_PAPER_MAX_BYTES,
  deleteReferencePaperFiles,
  replaceReferencePaperFiles,
  validateReferencePaperImage,
  validateReferencePaperImageType,
} from "../providers/referencePaperNotes";
import type { ReferenceLinkSummary } from "../types";
import {
  canEditPenPages,
  ensurePenPageCount,
  canReuseSavedPenPages,
  hasPenInk,
  MAX_PEN_PAGES,
  normalizePublishedPenPages,
  splitStrokeAcrossPages,
  type PenColour,
  type PenThickness,
  type Point,
  type Stroke,
} from "./penPages";
import {
  isReferenceHandwritingFile,
  makeReferencePaperNoteFile,
  referencePaperNotePageNumber,
  selectReferencePaperNotePageSlots,
  useReferencePaperNote,
} from "./referencePaperNote";

type NoteEntryMode = "type" | "pen" | "upload";
type PenPage = { strokes: Stroke[]; hasBackground: boolean };
type ActivePointer = {
  pointerId: number;
  last: Point;
  pageHeight: number;
  colour: PenColour;
  thickness: PenThickness;
};

const PEN_PAGE_MARGIN = 72;
const PEN_COLOURS: readonly { label: string; value: PenColour }[] = [
  { label: "Black", value: "#111827" },
  { label: "Blue", value: "#1d4ed8" },
  { label: "Red", value: "#dc2626" },
];

function emptyPage(): PenPage {
  return { strokes: [], hasBackground: false };
}

function drawCanvas(
  canvas: HTMLCanvasElement,
  strokes: readonly Stroke[],
  background: HTMLImageElement | null,
): void {
  const context = canvas.getContext("2d");
  if (!context) return;
  const scale = window.devicePixelRatio || 1;
  const width = canvas.clientWidth;
  const height = canvas.clientHeight;
  context.setTransform(scale, 0, 0, scale, 0, 0);
  context.clearRect(0, 0, width, height);
  context.fillStyle = "#fff";
  context.fillRect(0, 0, width, height);
  if (background) {
    const imageRatio = background.width / background.height;
    const canvasRatio = width / height;
    let drawWidth = width;
    let drawHeight = height;
    if (imageRatio > canvasRatio) drawHeight = width / imageRatio;
    else drawWidth = height * imageRatio;
    context.globalAlpha = 0.96;
    context.drawImage(
      background,
      (width - drawWidth) / 2,
      (height - drawHeight) / 2,
      drawWidth,
      drawHeight,
    );
    context.globalAlpha = 1;
  }
  context.strokeStyle = "#dbe4ee";
  context.lineWidth = 1;
  for (let y = 32; y < height; y += 32) {
    context.beginPath();
    context.moveTo(0, y);
    context.lineTo(width, y);
    context.stroke();
  }
  for (const stroke of strokes) {
    if (stroke.points.length === 0) continue;
    context.strokeStyle = stroke.colour;
    context.lineWidth = stroke.thickness === "thick" ? 4 : 2;
    context.lineCap = "round";
    context.lineJoin = "round";
    context.beginPath();
    context.moveTo(stroke.points[0].x, stroke.points[0].y);
    for (const point of stroke.points.slice(1))
      context.lineTo(point.x, point.y);
    if (stroke.points.length === 1)
      context.lineTo(stroke.points[0].x + 0.1, stroke.points[0].y + 0.1);
    context.stroke();
  }
}

async function makeSmaller(file: File): Promise<File> {
  const bitmap = await createImageBitmap(file);
  const maxDimension = 1800;
  const ratio = Math.min(
    1,
    maxDimension / Math.max(bitmap.width, bitmap.height),
  );
  const canvas = document.createElement("canvas");
  canvas.width = Math.max(1, Math.round(bitmap.width * ratio));
  canvas.height = Math.max(1, Math.round(bitmap.height * ratio));
  const context = canvas.getContext("2d");
  if (!context) throw new Error("Could not make the picture smaller.");
  context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  const blob = await new Promise<Blob | null>((resolve) =>
    canvas.toBlob(resolve, "image/jpeg", 0.82),
  );
  bitmap.close();
  if (!blob) throw new Error("Could not make the picture smaller.");
  return new File([blob], file.name.replace(/\.[^.]+$/u, ".jpg"), {
    type: "image/jpeg",
  });
}

export function ReferenceNoteEditor({
  link,
  referenceName,
  open,
  onOpenChange,
}: {
  link: ReferenceLinkSummary;
  referenceName: string;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}): ReactElement {
  const dataProvider = useDataProvider<CrmDataProvider>();
  const notify = useNotify();
  const refresh = useRefresh();
  const translate = useTranslate();
  const canvasRefs = useRef<Array<HTMLCanvasElement | null>>([]);
  const activePointerRef = useRef<ActivePointer | null>(null);
  const backgroundImagesRef = useRef<Array<HTMLImageElement | null>>([]);
  const pagesRef = useRef<PenPage[]>([emptyPage()]);
  const isSavingRef = useRef(false);
  const clearRequestedRef = useRef(false);
  const noteDirty = useRef(false);
  const [note, setNote] = useState(link.what_they_said ?? "");
  const [mode, setMode] = useState<NoteEntryMode>("type");
  const [pages, setPagesState] = useState<PenPage[]>([emptyPage()]);
  const [activePage, setActivePage] = useState(0);
  const [colour, setColour] = useState<PenColour>(PEN_COLOURS[0].value);
  const [thickness, setThickness] = useState<PenThickness>("thin");
  const [isSaving, setIsSaving] = useState(false);
  const [isHydratingPages, setIsHydratingPages] = useState(false);
  const [pageHydrationError, setPageHydrationError] = useState(false);
  const [status, setStatus] = useState("");
  const [pendingLargeFile, setPendingLargeFile] = useState<File | null>(null);
  const {
    paperFile,
    paperFiles,
    paperNoteFiles,
    paperUrls,
    publishPaperFiles,
    refetchPaperFiles,
  } = useReferencePaperNote(link, open);

  useEffect(() => {
    if (!open) clearRequestedRef.current = false;
  }, [open]);

  const setPages = useCallback((update: (current: PenPage[]) => PenPage[]) => {
    setPagesState((current) => {
      const next = update(current);
      pagesRef.current = next;
      return next;
    });
  }, []);
  const redraw = useCallback(() => {
    canvasRefs.current.forEach((canvas, index) => {
      if (canvas)
        drawCanvas(
          canvas,
          pagesRef.current[index]?.strokes ?? [],
          backgroundImagesRef.current[index] ?? null,
        );
    });
  }, []);

  useEffect(() => {
    pagesRef.current = pages;
    if (!open || mode !== "pen") return;
    const resize = () => {
      const ratio = window.devicePixelRatio || 1;
      canvasRefs.current.forEach((canvas, index) => {
        if (!canvas) return;
        canvas.width = Math.max(1, Math.round(canvas.clientWidth * ratio));
        canvas.height = Math.max(1, Math.round(canvas.clientHeight * ratio));
        drawCanvas(
          canvas,
          pagesRef.current[index]?.strokes ?? [],
          backgroundImagesRef.current[index] ?? null,
        );
      });
    };
    resize();
    const observers = canvasRefs.current
      .filter((canvas): canvas is HTMLCanvasElement => Boolean(canvas))
      .map((canvas) => {
        if (typeof ResizeObserver === "undefined") return null;
        const observer = new ResizeObserver(resize);
        observer.observe(canvas);
        return observer;
      });
    return () => observers.forEach((observer) => observer?.disconnect());
  }, [mode, open, pages]);

  useEffect(() => {
    if (!open || mode !== "pen") return;
    const savedPageSlots = selectReferencePaperNotePageSlots(paperFiles);
    const savedPageEntries = savedPageSlots.flatMap((file, index) =>
      file && isReferenceHandwritingFile(file)
        ? [
            {
              file,
              pageNumber: index + 1,
              url: paperUrls[String(file.id)],
            },
          ]
        : [],
    );
    if (savedPageEntries.length === 0) {
      backgroundImagesRef.current = [];
      setIsHydratingPages(false);
      setPageHydrationError(false);
      setPages((current) => {
        if (!current.some((page) => page.hasBackground)) return current;
        return current.map((page) => ({ ...page, hasBackground: false }));
      });
      redraw();
      return;
    }
    const savedPageUrls = savedPageEntries.map((entry) => entry.url);
    if (savedPageUrls.some((url) => !url)) {
      setIsHydratingPages(true);
      setPageHydrationError(false);
      return;
    }

    let active = true;
    setIsHydratingPages(true);
    setPageHydrationError(false);
    void Promise.all(
      savedPageEntries.map(
        ({ url }) =>
          new Promise<HTMLImageElement>((resolve, reject) => {
            const image = new Image();
            image.crossOrigin = "anonymous";
            image.onload = () => resolve(image);
            image.onerror = () =>
              reject(new Error("Could not load saved page"));
            image.src = url as string;
          }),
      ),
    )
      .then((images) => {
        if (!active) return;
        backgroundImagesRef.current = [];
        savedPageEntries.forEach(({ pageNumber }, index) => {
          backgroundImagesRef.current[pageNumber - 1] = images[index];
        });
        setPages((current) => {
          const pageCount = Math.max(
            current.length,
            ...savedPageEntries.map((entry) => entry.pageNumber),
          );
          return Array.from({ length: pageCount }, (_, index) => {
            const page = current[index] ?? emptyPage();
            return backgroundImagesRef.current[index]
              ? { ...page, hasBackground: true }
              : page;
          });
        });
        setIsHydratingPages(false);
        redraw();
      })
      .catch(() => {
        if (!active) return;
        backgroundImagesRef.current = [];
        setIsHydratingPages(false);
        setPageHydrationError(true);
        setStatus("Could not load saved pages. Close and try again.");
      });
    return () => {
      active = false;
    };
  }, [mode, open, paperFiles, paperUrls, redraw, setPages]);

  useEffect(() => {
    if (open && !noteDirty.current) setNote(link.what_they_said ?? "");
  }, [link.what_they_said, open]);

  useEffect(() => {
    if (open) return;
    activePointerRef.current = null;
    backgroundImagesRef.current = [];
    pagesRef.current = [emptyPage()];
    setPagesState([emptyPage()]);
    setActivePage(0);
    setMode("type");
    setIsHydratingPages(false);
    setPageHydrationError(false);
  }, [open]);

  const finishSave = (refreshPage = true) => {
    if (refreshPage) refresh();
    setStatus("Saved to the call log.");
    notify(
      translate("crm.entity360.resume.readable.noteSaved", {
        _: "Saved to the call log.",
      }),
      { type: "success" },
    );
  };
  const saveNote = async () => {
    const nextNote = note.trim();
    const previousNote = (link.what_they_said ?? "").trim();
    if (!nextNote && previousNote) return;
    if (nextNote === previousNote) {
      noteDirty.current = false;
      onOpenChange(false);
      return;
    }
    setIsSaving(true);
    try {
      await dataProvider.logReferenceCall({
        reference_link_id: link.id,
        what_they_said: nextNote,
        source: "manual",
      });
      noteDirty.current = false;
      finishSave();
      onOpenChange(false);
    } catch {
      notify(
        translate("crm.entity360.resume.readable.saveError", {
          _: "We could not save this. Nothing was changed. Try again.",
        }),
        { type: "error" },
      );
    } finally {
      setIsSaving(false);
    }
  };

  const removePrevious = paperNoteFiles.map(
    (file) => () =>
      dataProvider.deleteEntityFile({
        id: file.id,
        storagePath: file.storage_path,
      }),
  );
  const deleteAllPaperNoteFiles = async () => {
    let deleteError: unknown = null;
    try {
      await deleteReferencePaperFiles(paperNoteFiles, (file) =>
        dataProvider.deleteEntityFile({
          id: file.id,
          storagePath: file.storage_path,
        }),
      );
    } catch (error) {
      deleteError = error;
    }
    await refetchPaperFiles();
    if (deleteError) throw deleteError;
  };
  const savePicture = async (file: File) => {
    const validationError = validateReferencePaperImage(file);
    if (validationError) {
      notify(validationError, { type: "error" });
      return;
    }
    setIsSaving(true);
    try {
      const paperNoteFile = makeReferencePaperNoteFile(
        file,
        link.reference_id,
        "upload",
      );
      const uploaded = await replaceReferencePaperFiles(
        [
          () =>
            dataProvider.uploadEntityFile({
              targetType: "reference",
              targetId: link.reference_id,
              file: paperNoteFile,
              // Reference files live in the private storage bucket. The
              // existing entity_files constraint only permits shared row
              // visibility for reference targets.
              visibility: "shared",
            }),
        ],
        removePrevious,
        (uploaded) =>
          dataProvider.deleteEntityFile({
            id: uploaded.id,
            storagePath: uploaded.storage_path,
          }),
      );
      publishPaperFiles(uploaded);
      finishSave();
      setPendingLargeFile(null);
    } catch (error) {
      notify(
        error instanceof Error
          ? error.message
          : "We could not save this picture. Try again.",
        { type: "error" },
      );
    } finally {
      setIsSaving(false);
    }
  };
  const handleFile = (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    event.target.value = "";
    if (!file) return;
    const typeError = validateReferencePaperImageType(file);
    if (typeError) {
      notify(typeError, { type: "error" });
      return;
    }
    if (file.size >= REFERENCE_PAPER_MAX_BYTES) {
      setPendingLargeFile(file);
      setStatus("This picture is too large. Make it smaller before saving.");
      return;
    }
    void savePicture(file);
  };
  const makePendingSmaller = async () => {
    if (!pendingLargeFile) return;
    setIsSaving(true);
    try {
      await savePicture(await makeSmaller(pendingLargeFile));
    } catch (error) {
      notify(
        error instanceof Error
          ? error.message
          : "We could not make this picture smaller.",
        { type: "error" },
      );
    } finally {
      setIsSaving(false);
    }
  };
  const deletePicture = async () => {
    if (paperNoteFiles.length === 0) return;
    setIsSaving(true);
    try {
      await deleteAllPaperNoteFiles();
      finishSave();
    } catch (error) {
      notify(
        error instanceof Error
          ? error.message
          : "We could not delete this picture. Try again.",
        { type: "error" },
      );
    } finally {
      setIsSaving(false);
    }
  };

  const ensurePage = (pageIndex: number) => {
    if (!canEditPenPages(isSavingRef.current)) return false;
    const requestedPageCount = ensurePenPageCount(
      pagesRef.current.length,
      pageIndex,
      MAX_PEN_PAGES,
    );
    if (requestedPageCount === null) {
      setStatus("You have reached the 20-page limit.");
      return false;
    }
    if (requestedPageCount <= pagesRef.current.length) return true;
    setPages((current) => {
      const next = [...current];
      while (next.length < requestedPageCount) next.push(emptyPage());
      return next;
    });
    setStatus(`Page ${pageIndex + 1} is ready below · keep writing`);
    window.setTimeout(
      () =>
        canvasRefs.current[pageIndex]?.scrollIntoView({
          behavior: "smooth",
          block: "nearest",
        }),
      0,
    );
    return true;
  };
  const appendContinuousPoints = (
    segments: Point[][],
    colourToUse: PenColour,
    thicknessToUse: PenThickness,
  ) => {
    if (!canEditPenPages(isSavingRef.current)) return;
    setPages((current) => {
      const next = [...current];
      segments.forEach((points, pageIndex) => {
        if (points.length === 0 || pageIndex >= MAX_PEN_PAGES) return;
        while (next.length <= pageIndex) next.push(emptyPage());
        const strokes = next[pageIndex].strokes.slice();
        next[pageIndex] = { ...next[pageIndex], strokes };
        const last = strokes.at(-1);
        if (
          last &&
          last.colour === colourToUse &&
          last.thickness === thicknessToUse
        )
          strokes[strokes.length - 1] = {
            ...last,
            points: [...last.points, ...points],
          };
        else
          strokes.push({
            colour: colourToUse,
            thickness: thicknessToUse,
            points: [...points],
          });
      });
      return next;
    });
  };
  const beginStroke = (
    pageIndex: number,
    event: PointerEvent<HTMLCanvasElement>,
  ) => {
    if (
      !event.isPrimary ||
      activePointerRef.current ||
      event.pointerType === "touch" ||
      !canEditPenPages(isSavingRef.current)
    )
      return;
    event.preventDefault();
    const pageHeight = event.currentTarget.clientHeight || 420;
    const rect = event.currentTarget.getBoundingClientRect();
    const point = {
      x: event.clientX - rect.left,
      y: event.clientY - rect.top,
      pressure: event.pressure || 0.5,
    };
    activePointerRef.current = {
      pointerId: event.pointerId,
      last: { ...point, y: pageIndex * pageHeight + point.y },
      pageHeight,
      colour,
      thickness,
    };
    try {
      event.currentTarget.setPointerCapture(event.pointerId);
    } catch {
      // Synthetic pen events in tests do not have a browser pointer to capture.
    }
    appendContinuousPoints([[point]], colour, thickness);
    if (point.y >= pageHeight - PEN_PAGE_MARGIN) ensurePage(pageIndex + 1);
  };
  const continueStroke = (
    pageIndex: number,
    event: PointerEvent<HTMLCanvasElement>,
  ) => {
    const active = activePointerRef.current;
    if (
      !active ||
      active.pointerId !== event.pointerId ||
      !canEditPenPages(isSavingRef.current)
    )
      return;
    event.preventDefault();
    const rect = event.currentTarget.getBoundingClientRect();
    const rawY = event.clientY - rect.top;
    const crossedPage = Math.max(
      0,
      pageIndex + Math.floor(rawY / active.pageHeight),
    );
    if (!ensurePage(crossedPage)) return;
    const nextPoint = {
      x: event.clientX - rect.left,
      y:
        crossedPage * active.pageHeight +
        (((rawY % active.pageHeight) + active.pageHeight) % active.pageHeight),
      pressure: event.pressure || 0.5,
    };
    appendContinuousPoints(
      splitStrokeAcrossPages([active.last, nextPoint], active.pageHeight),
      active.colour,
      active.thickness,
    );
    active.last = nextPoint;
    if (nextPoint.y % active.pageHeight >= active.pageHeight - PEN_PAGE_MARGIN)
      ensurePage(Math.floor(nextPoint.y / active.pageHeight) + 1);
  };
  const endStroke = (event: PointerEvent<HTMLCanvasElement>) => {
    if (activePointerRef.current?.pointerId !== event.pointerId) return;
    activePointerRef.current = null;
    if (event.currentTarget.hasPointerCapture(event.pointerId))
      event.currentTarget.releasePointerCapture(event.pointerId);
  };
  const undo = () => {
    if (!canEditPenPages(isSavingRef.current)) return;
    setPages((current) =>
      current.map((page, index) =>
        index === activePage
          ? { ...page, strokes: page.strokes.slice(0, -1) }
          : page,
      ),
    );
  };
  const clear = () => {
    if (!canEditPenPages(isSavingRef.current)) return;
    clearRequestedRef.current = true;
    backgroundImagesRef.current[activePage] = null;
    setPages((current) =>
      current.map((page, index) => (index === activePage ? emptyPage() : page)),
    );
  };
  const savePenPictures = async () => {
    if (isSavingRef.current) return;
    isSavingRef.current = true;
    activePointerRef.current = null;
    setIsSaving(true);
    setStatus("Saving...");
    const snapshotPages = pagesRef.current.map((page) => ({
      ...page,
      strokes: page.strokes.map((stroke) => ({
        ...stroke,
        points: [...stroke.points],
      })),
    }));
    try {
      const savedPageSlots = selectReferencePaperNotePageSlots(paperFiles);
      const savedPageNumbers = savedPageSlots.flatMap((file, index) =>
        file ? [index + 1] : [],
      );
      if (canReuseSavedPenPages(snapshotPages, savedPageNumbers)) {
        const pageNumbers = savedPageNumbers;
        setStatus(
          `Saved page${pageNumbers.length === 1 ? "" : "s"} ${pageNumbers.join(", ")}.`,
        );
        notify(
          translate("crm.entity360.resume.readable.noteSaved", {
            _: "Saved to the call log.",
          }),
          { type: "success" },
        );
        return;
      }
      const uploads: Array<
        () => Promise<Awaited<ReturnType<CrmDataProvider["uploadEntityFile"]>>>
      > = [];
      const pageNumbers: number[] = [];
      const batchTimestamp = Date.now();
      for (let index = 0; index < snapshotPages.length; index += 1) {
        const page = snapshotPages[index];
        if (!hasPenInk(page.strokes) && !page.hasBackground) continue;
        const canvas = canvasRefs.current[index];
        if (!canvas)
          throw new Error(`Could not save page ${index + 1}. Try again.`);
        const blob = await new Promise<Blob | null>((resolve) =>
          canvas.toBlob(resolve, "image/png"),
        );
        if (!blob) {
          throw new Error("We could not save this picture. Try again.");
        }
        const file = makeReferencePaperNoteFile(
          new File([blob], `handwriting-${link.id}-${Date.now()}.png`, {
            type: "image/png",
          }),
          link.reference_id,
          "handwriting",
          index + 1,
          batchTimestamp,
        );
        pageNumbers.push(index + 1);
        uploads.push(() =>
          dataProvider.uploadEntityFile({
            targetType: "reference",
            targetId: link.reference_id,
            file,
            // Reference files live in the private storage bucket. The
            // existing entity_files constraint only permits shared row
            // visibility for reference targets.
            visibility: "shared",
          }),
        );
      }
      if (uploads.length === 0) {
        if (clearRequestedRef.current && paperNoteFiles.length > 0) {
          await deleteAllPaperNoteFiles();
          clearRequestedRef.current = false;
          finishSave();
          return;
        }
        setStatus("There are no pen marks to save.");
        return;
      }
      const uploaded = await replaceReferencePaperFiles(
        uploads,
        removePrevious,
        (uploaded) =>
          dataProvider.deleteEntityFile({
            id: uploaded.id,
            storagePath: uploaded.storage_path,
          }),
      );
      publishPaperFiles(uploaded);
      clearRequestedRef.current = false;
      setPages((current) =>
        normalizePublishedPenPages(current, pageNumbers, snapshotPages),
      );
      setStatus(
        `Saved page${pageNumbers.length === 1 ? "" : "s"} ${pageNumbers.join(", ")}.`,
      );
      notify(
        translate("crm.entity360.resume.readable.noteSaved", {
          _: "Saved to the call log.",
        }),
        { type: "success" },
      );
    } catch (error) {
      setStatus(
        error instanceof Error
          ? error.message
          : "We could not save these pictures. Try again.",
      );
      notify(
        error instanceof Error
          ? error.message
          : "We could not save these pictures. Try again.",
        { type: "error" },
      );
    } finally {
      isSavingRef.current = false;
      setIsSaving(false);
    }
  };
  const cancel = () => {
    noteDirty.current = false;
    clearRequestedRef.current = false;
    setPendingLargeFile(null);
    setStatus("");
    onOpenChange(false);
  };

  return (
    <Sheet
      open={open}
      onOpenChange={(nextOpen) => {
        if (!nextOpen && isSavingRef.current) return;
        if (nextOpen && !noteDirty.current) setNote(link.what_they_said ?? "");
        onOpenChange(nextOpen);
      }}
    >
      <SheetContent
        side="bottom"
        className="max-h-[92dvh] overflow-y-auto pb-[calc(1rem+env(safe-area-inset-bottom))] md:bottom-auto md:left-1/2 md:right-auto md:top-1/2 md:w-[min(92vw,32rem)] md:translate-x-[-50%] md:translate-y-[-50%] md:rounded-xl md:border"
      >
        <SheetHeader className="pe-12">
          <SheetTitle>
            {translate("crm.entity360.resume.readable.noteTitle", {
              name: referenceName,
              _: "Note for %{name}",
            })}
          </SheetTitle>
          <SheetDescription>
            {translate("crm.entity360.resume.readable.noteDescription", {
              _: "Write only what the reference said.",
            })}{" "}
            Notes and pictures stay private to your account.
          </SheetDescription>
        </SheetHeader>
        <div className="flex flex-col gap-3 px-4 pb-4 md:px-6">
          {!link.what_they_said?.trim() && paperFiles.length === 0 ? (
            <p className="text-sm text-muted-foreground">
              No note yet? Tap Type, Write with pen, or Upload to add what the
              reference said.
            </p>
          ) : null}
          <div
            role="tablist"
            aria-label="Note entry method"
            className="grid grid-cols-1 gap-2 sm:grid-cols-3"
          >
            {(["type", "pen", "upload"] as const).map((entryMode) => (
              <Button
                key={entryMode}
                type="button"
                variant={mode === entryMode ? "default" : "outline"}
                role="tab"
                aria-selected={mode === entryMode}
                aria-disabled={isSaving}
                disabled={isSaving}
                className="min-h-11 whitespace-normal text-center"
                onClick={() => setMode(entryMode)}
              >
                {entryMode === "type"
                  ? "Type"
                  : entryMode === "pen"
                    ? "Write with pen"
                    : "Upload paper notes"}
              </Button>
            ))}
          </div>
          {mode === "type" ? (
            <>
              <Textarea
                aria-label={`What ${referenceName} said`}
                dir="auto"
                value={note}
                onChange={(event) => {
                  noteDirty.current = true;
                  setNote(event.target.value);
                }}
                rows={5}
                className="field-sizing-fixed h-48 min-h-48 max-h-48 resize-none overflow-y-auto text-base md:h-56 md:min-h-56 md:max-h-56"
              />
              <Button
                type="button"
                size="lg"
                disabled={
                  isSaving ||
                  (!note.trim() && Boolean(link.what_they_said?.trim()))
                }
                onClick={() => void saveNote()}
                className="min-h-11 w-full"
              >
                {translate("crm.entity360.resume.readable.saveNote", {
                  _: "Save note",
                })}
              </Button>
              {!note.trim() && link.what_they_said?.trim() ? (
                <p className="text-xs text-muted-foreground">
                  {translate("crm.entity360.resume.readable.noteEmpty", {
                    _: "Write a note to save it.",
                  })}
                </p>
              ) : null}
            </>
          ) : null}
          {mode === "pen" ? (
            <div className="flex flex-col gap-3" aria-busy={isSaving}>
              <p className="text-sm text-muted-foreground">
                S Pen draws on the page. Finger scrolls down. Palm is ignored
                while the pen writes.
              </p>
              <p className="text-sm text-muted-foreground">
                Keep writing: pages appear automatically
              </p>
              <div
                className="flex flex-wrap gap-2"
                aria-label="Page navigation"
              >
                <span className="flex min-h-11 items-center text-sm font-medium">
                  Page {activePage + 1} of {pages.length}
                </span>
                {pages.map((_, index) => (
                  <Button
                    key={index}
                    type="button"
                    variant={activePage === index ? "default" : "outline"}
                    aria-label={`Page ${index + 1}`}
                    aria-pressed={activePage === index}
                    aria-disabled={isSaving}
                    disabled={isSaving}
                    className="min-h-11"
                    onClick={() => {
                      setActivePage(index);
                      canvasRefs.current[index]?.scrollIntoView({
                        behavior: "smooth",
                        block: "nearest",
                      });
                    }}
                  >
                    Page {index + 1}
                  </Button>
                ))}
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11"
                  aria-disabled={isSaving || pages.length >= MAX_PEN_PAGES}
                  disabled={isSaving || pages.length >= MAX_PEN_PAGES}
                  onClick={() => ensurePage(pages.length)}
                >
                  Add page
                </Button>
              </div>
              <div className="flex flex-col gap-3">
                {pages.map((_, pageIndex) => (
                  <canvas
                    key={pageIndex}
                    ref={(canvas) => {
                      canvasRefs.current[pageIndex] = canvas;
                    }}
                    aria-label={
                      pageIndex === 0
                        ? "Handwriting canvas"
                        : `Handwriting canvas Page ${pageIndex + 1}`
                    }
                    className={cn(
                      "h-[26rem] w-full touch-pan-y rounded-md border bg-white",
                      activePage === pageIndex && "ring-2 ring-primary/40",
                    )}
                    aria-disabled={isSaving}
                    onPointerDown={(event) => beginStroke(pageIndex, event)}
                    onPointerMove={(event) => continueStroke(pageIndex, event)}
                    onPointerUp={endStroke}
                    onPointerCancel={endStroke}
                    onPointerEnter={() => {
                      if (canEditPenPages(isSavingRef.current))
                        setActivePage(pageIndex);
                    }}
                  />
                ))}
              </div>
              <div className="flex flex-wrap gap-2" aria-label="Pen colour">
                {PEN_COLOURS.map((option) => (
                  <Button
                    key={option.value}
                    type="button"
                    variant={colour === option.value ? "default" : "outline"}
                    aria-pressed={colour === option.value}
                    aria-disabled={isSaving}
                    disabled={isSaving}
                    className="min-h-11"
                    onClick={() => setColour(option.value)}
                  >
                    {option.label}
                  </Button>
                ))}
              </div>
              <div className="flex flex-wrap gap-2" aria-label="Pen thickness">
                {(["thin", "thick"] as const).map((option) => (
                  <Button
                    key={option}
                    type="button"
                    variant={thickness === option ? "default" : "outline"}
                    aria-pressed={thickness === option}
                    aria-disabled={isSaving}
                    disabled={isSaving}
                    className="min-h-11"
                    onClick={() => setThickness(option)}
                  >
                    {option === "thin" ? "Thin" : "Thick"}
                  </Button>
                ))}
              </div>
              <div className="grid grid-cols-1 gap-2 sm:grid-cols-4">
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11"
                  aria-disabled={
                    isSaving || pages[activePage]?.strokes.length === 0
                  }
                  disabled={isSaving || pages[activePage]?.strokes.length === 0}
                  onClick={undo}
                >
                  <RotateCcw aria-hidden="true" /> Undo
                </Button>
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11"
                  aria-disabled={
                    isSaving ||
                    (pages[activePage]?.strokes.length === 0 &&
                      !pages[activePage]?.hasBackground)
                  }
                  disabled={
                    isSaving ||
                    (pages[activePage]?.strokes.length === 0 &&
                      !pages[activePage]?.hasBackground)
                  }
                  onClick={clear}
                >
                  <Eraser aria-hidden="true" /> Clear
                </Button>
                <Button
                  type="button"
                  className="min-h-11 sm:col-span-2"
                  disabled={isSaving || isHydratingPages || pageHydrationError}
                  aria-busy={isSaving}
                  onClick={() => void savePenPictures()}
                >
                  <PenLine aria-hidden="true" /> Save picture(s)
                </Button>
              </div>
            </div>
          ) : null}
          {mode === "upload" ? (
            <div className="flex flex-col gap-3">
              <p className="text-sm text-muted-foreground">
                JPEG or PNG, under 8 MiB. This picture is private to your
                account. Nothing is read or converted to text.
              </p>
              <div className="grid grid-cols-2 gap-2">
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11"
                  disabled={isSaving}
                  onClick={() =>
                    document
                      .getElementById(`reference-note-file-${link.id}`)
                      ?.click()
                  }
                >
                  <Upload aria-hidden="true" /> Files
                </Button>
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11"
                  disabled={isSaving}
                  onClick={() =>
                    document
                      .getElementById(`reference-note-camera-${link.id}`)
                      ?.click()
                  }
                >
                  <PenLine aria-hidden="true" /> Camera
                </Button>
              </div>
              <input
                id={`reference-note-file-${link.id}`}
                className="sr-only"
                type="file"
                accept={REFERENCE_PAPER_ACCEPT}
                onChange={handleFile}
              />
              <input
                id={`reference-note-camera-${link.id}`}
                className="sr-only"
                type="file"
                accept={REFERENCE_PAPER_ACCEPT}
                capture="environment"
                onChange={handleFile}
              />
              {pendingLargeFile ? (
                <div className="rounded-md border p-3 text-sm" role="status">
                  <p>{pendingLargeFile.name} is too large to save.</p>
                  <Button
                    type="button"
                    className="mt-2 min-h-11"
                    disabled={isSaving}
                    onClick={() => void makePendingSmaller()}
                  >
                    Make smaller
                  </Button>
                </div>
              ) : null}
            </div>
          ) : null}
          <Button
            type="button"
            variant="ghost"
            className="min-h-11 w-full"
            aria-disabled={isSaving}
            disabled={isSaving}
            onClick={cancel}
          >
            Cancel
          </Button>
          {paperFiles.length > 0 ? (
            <div className="rounded-md border p-3">
              <p className="mb-2 text-sm font-medium">Saved note pictures</p>
              <div className="flex flex-col gap-3">
                {paperFiles.map((file, index) => (
                  <figure key={file.id} className="rounded border p-2">
                    <figcaption className="mb-1 text-sm font-medium">
                      Page {referencePaperNotePageNumber(file) ?? index + 1}
                    </figcaption>
                    {paperUrls[String(file.id)] ? (
                      <img
                        src={paperUrls[String(file.id)]}
                        alt={`Saved paper note Page ${referencePaperNotePageNumber(file) ?? index + 1}`}
                        className="max-h-48 w-full rounded object-contain"
                      />
                    ) : null}
                    {paperUrls[String(file.id)] ? (
                      <a
                        href={paperUrls[String(file.id)]}
                        target="_blank"
                        rel="noreferrer"
                        className="mt-2 inline-flex min-h-11 items-center text-sm underline underline-offset-4"
                      >
                        Show as picture
                      </a>
                    ) : null}
                  </figure>
                ))}
              </div>
              <div className="mt-3 flex flex-wrap gap-2">
                {paperFile && isReferenceHandwritingFile(paperFile) ? (
                  <Button
                    type="button"
                    variant="outline"
                    className="min-h-11"
                    aria-disabled={isSaving}
                    disabled={isSaving}
                    onClick={() => setMode("pen")}
                  >
                    Edit
                  </Button>
                ) : null}
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11"
                  disabled={isSaving}
                  onClick={() => setMode("upload")}
                >
                  Replace
                </Button>
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11"
                  disabled={isSaving}
                  onClick={() => void deletePicture()}
                >
                  Delete
                </Button>
              </div>
            </div>
          ) : null}
          {status ? (
            <p
              role="status"
              aria-live="polite"
              className="text-sm text-muted-foreground"
            >
              {status}
            </p>
          ) : null}
        </div>
      </SheetContent>
    </Sheet>
  );
}
