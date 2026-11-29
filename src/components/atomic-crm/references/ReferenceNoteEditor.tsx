import { useCallback, useEffect, useRef, useState } from "react";
import type { ChangeEvent, PointerEvent, ReactElement } from "react";
import {
  useDataProvider,
  useGetList,
  useNotify,
  useRefresh,
  useTranslate,
} from "ra-core";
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
import { useIsMobile } from "@/hooks/use-mobile";
import { cn } from "@/lib/utils";

import type { CrmDataProvider } from "../providers/types";
import {
  REFERENCE_PAPER_ACCEPT,
  REFERENCE_PAPER_MAX_BYTES,
  validateReferencePaperImage,
  validateReferencePaperImageType,
  replaceReferencePaperFile,
} from "../providers/referencePaperNotes";
import type { EntityFileSummary, ReferenceLinkSummary } from "../types";

type NoteEntryMode = "type" | "pen" | "upload";
type PenColour = "#111827" | "#1d4ed8" | "#dc2626";
type PenThickness = "thin" | "thick";
type Point = { x: number; y: number; pressure: number };
type Stroke = { colour: PenColour; thickness: PenThickness; points: Point[] };

const PEN_COLOURS: readonly { label: string; value: PenColour }[] = [
  { label: "Black", value: "#111827" },
  { label: "Blue", value: "#1d4ed8" },
  { label: "Red", value: "#dc2626" },
];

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
  const isMobile = useIsMobile();
  const notify = useNotify();
  const refresh = useRefresh();
  const translate = useTranslate();
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const activePointerRef = useRef<number | null>(null);
  const backgroundImageRef = useRef<HTMLImageElement | null>(null);
  const noteDirty = useRef(false);
  const [note, setNote] = useState(link.what_they_said ?? "");
  const [mode, setMode] = useState<NoteEntryMode>("type");
  const [strokes, setStrokes] = useState<Stroke[]>([]);
  const [colour, setColour] = useState<PenColour>(PEN_COLOURS[0].value);
  const [thickness, setThickness] = useState<PenThickness>("thin");
  const [isSaving, setIsSaving] = useState(false);
  const [status, setStatus] = useState("");
  const [pendingLargeFile, setPendingLargeFile] = useState<File | null>(null);
  const [paperUrl, setPaperUrl] = useState<string | null>(null);
  const [hasBackground, setHasBackground] = useState(false);

  const { data: paperFiles = [], refetch: refetchPaperFiles } =
    useGetList<EntityFileSummary>(
      "entity_files_summary",
      {
        filter: { target_type: "reference", target_id: link.reference_id },
        sort: { field: "created_at", order: "DESC" },
        pagination: { page: 1, perPage: 10 },
      },
      { enabled: open },
    );
  const paperFile = paperFiles[0] ?? null;

  const redraw = useCallback(() => {
    if (canvasRef.current)
      drawCanvas(canvasRef.current, strokes, backgroundImageRef.current);
  }, [strokes]);

  useEffect(() => {
    if (!open || mode !== "pen") return;
    const canvas = canvasRef.current;
    if (!canvas) return;
    const resize = () => {
      const ratio = window.devicePixelRatio || 1;
      canvas.width = Math.max(1, Math.round(canvas.clientWidth * ratio));
      canvas.height = Math.max(1, Math.round(canvas.clientHeight * ratio));
      drawCanvas(canvas, strokes, backgroundImageRef.current);
    };
    resize();
    const observer =
      typeof ResizeObserver === "undefined" ? null : new ResizeObserver(resize);
    observer?.observe(canvas);
    return () => observer?.disconnect();
  }, [mode, open, redraw, strokes]);

  useEffect(() => {
    if (
      !open ||
      mode !== "pen" ||
      !paperUrl ||
      !paperFile?.file_name.startsWith("handwriting-")
    ) {
      backgroundImageRef.current = null;
      setHasBackground(false);
      redraw();
      return;
    }
    const image = new Image();
    image.onload = () => {
      backgroundImageRef.current = image;
      setHasBackground(true);
      redraw();
    };
    image.src = paperUrl;
    return () => {
      image.onload = null;
    };
  }, [mode, open, paperFile, paperUrl, redraw]);

  useEffect(() => {
    let active = true;
    if (!open || !paperFile) {
      setPaperUrl(null);
      return;
    }
    void dataProvider
      .signEntityFileUrl({
        storagePath: paperFile.storage_path,
        fileName: paperFile.file_name,
        inline: true,
      })
      .then((url) => {
        if (active) setPaperUrl(url);
      })
      .catch(() => {
        if (active) setPaperUrl(null);
      });
    return () => {
      active = false;
    };
  }, [dataProvider, open, paperFile]);

  useEffect(() => {
    if (open && !noteDirty.current) setNote(link.what_they_said ?? "");
  }, [link.what_they_said, open]);

  const finishSave = () => {
    refresh();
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

  const savePicture = async (file: File) => {
    const validationError = validateReferencePaperImage(file);
    if (validationError) {
      notify(validationError, { type: "error" });
      return;
    }
    setIsSaving(true);
    try {
      await replaceReferencePaperFile(
        () =>
          dataProvider.uploadEntityFile({
            targetType: "reference",
            targetId: link.reference_id,
            file,
            visibility: "shared",
          }),
        paperFile
          ? () =>
              dataProvider.deleteEntityFile({
                id: paperFile.id,
                storagePath: paperFile.storage_path,
              })
          : async () => {},
        (uploaded) =>
          dataProvider.deleteEntityFile({
            id: uploaded.id,
            storagePath: uploaded.storage_path,
          }),
      );
      await refetchPaperFiles();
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
    if (!paperFile) return;
    setIsSaving(true);
    try {
      await dataProvider.deleteEntityFile({
        id: paperFile.id,
        storagePath: paperFile.storage_path,
      });
      await refetchPaperFiles();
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

  const pointForEvent = (event: PointerEvent<HTMLCanvasElement>): Point => {
    const rect = event.currentTarget.getBoundingClientRect();
    return {
      x: event.clientX - rect.left,
      y: event.clientY - rect.top,
      pressure: event.pressure || 0.5,
    };
  };
  const beginStroke = (event: PointerEvent<HTMLCanvasElement>) => {
    if (!event.isPrimary || activePointerRef.current !== null) return;
    if (
      event.pointerType === "touch" &&
      (event.width > 40 || event.height > 40)
    )
      return;
    activePointerRef.current = event.pointerId;
    event.currentTarget.setPointerCapture(event.pointerId);
    setStrokes((current) => [
      ...current,
      { colour, thickness, points: [pointForEvent(event)] },
    ]);
  };
  const continueStroke = (event: PointerEvent<HTMLCanvasElement>) => {
    if (activePointerRef.current !== event.pointerId) return;
    const point = pointForEvent(event);
    setStrokes((current) => {
      const next = [...current];
      const last = next.at(-1);
      if (last)
        next[next.length - 1] = { ...last, points: [...last.points, point] };
      return next;
    });
  };
  const endStroke = (event: PointerEvent<HTMLCanvasElement>) => {
    if (activePointerRef.current !== event.pointerId) return;
    activePointerRef.current = null;
    if (event.currentTarget.hasPointerCapture(event.pointerId))
      event.currentTarget.releasePointerCapture(event.pointerId);
  };

  const undo = () => setStrokes((current) => current.slice(0, -1));
  const clear = () => {
    backgroundImageRef.current = null;
    setHasBackground(false);
    setStrokes([]);
  };
  const savePenPicture = async () => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const blob = await new Promise<Blob | null>((resolve) =>
      canvas.toBlob(resolve, "image/png"),
    );
    if (!blob) {
      notify("We could not save this picture. Try again.", { type: "error" });
      return;
    }
    await savePicture(
      new File([blob], `handwriting-${link.id}-${Date.now()}.png`, {
        type: "image/png",
      }),
    );
  };

  const cancel = () => {
    noteDirty.current = false;
    setPendingLargeFile(null);
    setStatus("");
    onOpenChange(false);
  };

  return (
    <Sheet
      open={open}
      onOpenChange={(nextOpen) => {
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
          {!link.what_they_said?.trim() && !paperFile ? (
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
                className="text-base"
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
            <div className="flex flex-col gap-3">
              <p className="text-sm text-muted-foreground">
                Use an S Pen or finger. Keep your palm on the screen; it will
                not close this box.
              </p>
              <canvas
                ref={canvasRef}
                aria-label="Handwriting canvas"
                className={cn(
                  isMobile ? "h-56" : "h-64",
                  "w-full touch-none rounded-md border bg-white",
                )}
                onPointerDown={beginStroke}
                onPointerMove={continueStroke}
                onPointerUp={endStroke}
                onPointerCancel={endStroke}
              />
              <div className="flex flex-wrap gap-2" aria-label="Pen colour">
                {PEN_COLOURS.map((option) => (
                  <Button
                    key={option.value}
                    type="button"
                    variant={colour === option.value ? "default" : "outline"}
                    aria-pressed={colour === option.value}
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
                    className="min-h-11"
                    onClick={() => setThickness(option)}
                  >
                    {option === "thin" ? "Thin" : "Thick"}
                  </Button>
                ))}
              </div>
              <div className="grid grid-cols-1 gap-2 sm:grid-cols-3">
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11 whitespace-normal text-center"
                  disabled={strokes.length === 0}
                  onClick={undo}
                >
                  <RotateCcw aria-hidden="true" />
                  Undo
                </Button>
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11 whitespace-normal text-center"
                  disabled={strokes.length === 0 && !hasBackground}
                  onClick={clear}
                >
                  <Eraser aria-hidden="true" />
                  Clear
                </Button>
                <Button
                  type="button"
                  className="min-h-11 whitespace-normal text-center"
                  disabled={isSaving}
                  onClick={() => void savePenPicture()}
                >
                  <PenLine aria-hidden="true" />
                  Save picture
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
                  <Upload aria-hidden="true" />
                  Files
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
                  <PenLine aria-hidden="true" />
                  Camera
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
            onClick={cancel}
          >
            Cancel
          </Button>

          {paperFile && paperUrl ? (
            <div className="rounded-md border p-3">
              <p className="mb-2 text-sm font-medium">Saved picture</p>
              <img
                src={paperUrl}
                alt="Saved paper note"
                className="max-h-48 w-full rounded object-contain"
              />
              <div className="mt-3 flex flex-wrap gap-2">
                {paperFile.file_name.startsWith("handwriting-") ? (
                  <Button
                    type="button"
                    variant="outline"
                    className="min-h-11"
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
