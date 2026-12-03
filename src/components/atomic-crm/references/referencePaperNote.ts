import { useDataProvider, useGetList } from "ra-core";
import { useEffect, useMemo, useState } from "react";

import type { CrmDataProvider } from "../providers/types";
import type {
  EntityFile,
  EntityFileSummary,
  ReferenceLinkSummary,
} from "../types";
import { MAX_PEN_PAGES } from "./penPages";

export const REFERENCE_PAPER_NOTE_FILE_PREFIX = "reference-paper-note-";

const REFERENCE_PAPER_NOTE_LEGACY_CUTOFF = "2026-11-29T21:29:33.000Z";
const REFERENCE_PAPER_NOTE_IMAGE_TYPES = new Set(["image/jpeg", "image/png"]);

/**
 * PR #87 had no discriminator. At that point the Notes editor was the only
 * reference-targeted entity_files producer, and uploads retained the user's
 * filename; keep those already-saved pictures visible through this cutover.
 * Rows created after the cutover must carry the explicit paper-note prefix so
 * a future ordinary reference file can never be selected or deleted here.
 */
export function isReferencePaperNoteFile(file: EntityFileSummary): boolean {
  if (!REFERENCE_PAPER_NOTE_IMAGE_TYPES.has(file.mime_type)) return false;
  if (file.file_name.startsWith(REFERENCE_PAPER_NOTE_FILE_PREFIX)) return true;
  if (file.file_name.startsWith("handwriting-")) return true;
  return file.created_at < REFERENCE_PAPER_NOTE_LEGACY_CUTOFF;
}

export function isReferenceHandwritingFile(file: EntityFileSummary): boolean {
  return (
    isReferencePaperNoteFile(file) &&
    (file.file_name.startsWith("handwriting-") ||
      file.file_name.startsWith(
        `${REFERENCE_PAPER_NOTE_FILE_PREFIX}handwriting-`,
      ))
  );
}

export function selectReferencePaperNoteFile(
  files: readonly EntityFileSummary[],
): EntityFileSummary | null {
  return selectReferencePaperNoteFiles(files)[0] ?? null;
}

export function referencePaperNotePageNumber(
  file: EntityFileSummary,
): number | null {
  const match = file.file_name.match(/-page-(\d+)(?:\.[^.]+)?$/iu);
  if (!match) return null;
  const page = Number(match[1]);
  return Number.isFinite(page) &&
    Number.isSafeInteger(page) &&
    page > 0 &&
    page <= MAX_PEN_PAGES
    ? page
    : null;
}

function batchTimestamp(file: EntityFileSummary): number | null {
  const withoutExtension = file.file_name.replace(/\.[^.]+$/u, "");
  const withoutPage = withoutExtension.replace(/-page-\d+$/iu, "");
  const match = withoutPage.match(/-(\d+)$/u);
  return match ? Number(match[1]) : null;
}

function orderReferencePaperNoteFiles(
  files: readonly EntityFileSummary[],
): EntityFileSummary[] {
  return [...files].sort((left, right) => {
    const leftPage = referencePaperNotePageNumber(left);
    const rightPage = referencePaperNotePageNumber(right);
    if (leftPage !== null && rightPage !== null)
      return leftPage - rightPage || Number(left.id) - Number(right.id);
    if (leftPage !== null) return -1;
    if (rightPage !== null) return 1;
    const createdAt = right.created_at.localeCompare(left.created_at);
    return createdAt || Number(right.id) - Number(left.id);
  });
}

export function selectReferencePaperNoteFiles(
  files: readonly EntityFileSummary[],
): EntityFileSummary[] {
  const selected = files.filter(isReferencePaperNoteFile);
  const batches = selected
    .map((file) => batchTimestamp(file))
    .filter((timestamp): timestamp is number => timestamp !== null);
  if (batches.length > 0) {
    const latestBatch = Math.max(...batches);
    const latestFiles = selected.filter(
      (file) => batchTimestamp(file) === latestBatch,
    );
    if (latestFiles.length > 0)
      return orderReferencePaperNoteFiles(latestFiles);
  }
  return orderReferencePaperNoteFiles(selected);
}

/** Return selected pages in their named slots, retaining blank page gaps. */
export function selectReferencePaperNotePageSlots(
  files: readonly EntityFileSummary[],
): Array<EntityFileSummary | null> {
  const selected = selectReferencePaperNoteFiles(files);
  const slots: Array<EntityFileSummary | null> = [];
  selected.forEach((file, index) => {
    const page = referencePaperNotePageNumber(file) ?? index + 1;
    if (page > MAX_PEN_PAGES) return;
    while (slots.length < page) slots.push(null);
    slots[page - 1] = file;
  });
  return slots;
}

export function makeReferencePaperNoteFile(
  file: File,
  referenceId: string | number,
  kind: "upload" | "handwriting" = "upload",
  page?: number,
  timestamp = Date.now(),
): File {
  const extension =
    file.name.match(/\.(jpe?g|png)$/iu)?.[0].toLowerCase() ??
    (file.type === "image/png" ? ".png" : ".jpg");
  return new File(
    [file],
    `${REFERENCE_PAPER_NOTE_FILE_PREFIX}${kind}-${referenceId}-${timestamp}${
      page === undefined ? "" : `-page-${page}`
    }${extension}`,
    { type: file.type },
  );
}

export function useReferencePaperNote(
  link: ReferenceLinkSummary,
  enabled = true,
): {
  paperFile: EntityFileSummary | null;
  paperUrl: string | null;
  paperFiles: EntityFileSummary[];
  paperNoteFiles: EntityFileSummary[];
  paperUrls: Record<string, string>;
  publishPaperFiles: (files: readonly EntityFile[]) => void;
  refetchPaperFiles: () => Promise<unknown>;
} {
  const dataProvider = useDataProvider<CrmDataProvider>();
  const { data: remotePaperFiles = [], refetch: refetchRemotePaperFiles } =
    useGetList<EntityFileSummary>(
      "entity_files_summary",
      {
        filter: { target_type: "reference", target_id: link.reference_id },
        sort: { field: "created_at", order: "DESC" },
        pagination: { page: 1, perPage: 10_000 },
      },
      { enabled },
    );
  const [publishedPaperFiles, setPublishedPaperFiles] = useState<
    EntityFileSummary[] | null
  >(null);
  const paperFiles = publishedPaperFiles ?? remotePaperFiles;
  const selectedPaperFiles = useMemo(
    () => selectReferencePaperNoteFiles(paperFiles),
    [paperFiles],
  );
  const paperNoteFiles = useMemo(
    () => paperFiles.filter(isReferencePaperNoteFile),
    [paperFiles],
  );
  const paperFile = selectedPaperFiles[0] ?? null;
  const [paperUrl, setPaperUrl] = useState<string | null>(null);
  const [paperUrls, setPaperUrls] = useState<Record<string, string>>({});

  const publishPaperFiles = (files: readonly EntityFile[]) => {
    setPublishedPaperFiles((current) => {
      const existing = current ?? paperFiles;
      const byId = new Map(
        existing.map((file) => [String(file.id), file] as const),
      );
      for (const file of files)
        byId.set(String(file.id), file as EntityFileSummary);
      return [...byId.values()];
    });
  };

  const refetchPaperFiles = async () => {
    setPublishedPaperFiles(null);
    return refetchRemotePaperFiles();
  };

  useEffect(() => {
    let active = true;
    if (!enabled || selectedPaperFiles.length === 0) {
      setPaperUrl(null);
      setPaperUrls((current) =>
        Object.keys(current).length === 0 ? current : {},
      );
      return;
    }
    void Promise.all(
      selectedPaperFiles.map(async (file) => {
        try {
          const url = await dataProvider.signEntityFileUrl({
            storagePath: file.storage_path,
            fileName: file.file_name,
            inline: true,
          });
          return [String(file.id), url] as const;
        } catch {
          return null;
        }
      }),
    ).then((signed) => {
      if (!active) return;
      const next = Object.fromEntries(
        signed.filter(Boolean) as [string, string][],
      );
      setPaperUrls((current) => {
        const unchanged =
          Object.keys(current).length === Object.keys(next).length &&
          Object.entries(next).every(([id, url]) => current[id] === url);
        return unchanged ? current : next;
      });
      setPaperUrl(paperFile ? (next[String(paperFile.id)] ?? null) : null);
    });
    return () => {
      active = false;
    };
  }, [dataProvider, enabled, paperFile, selectedPaperFiles]);

  return {
    paperFile,
    paperUrl,
    paperFiles: selectedPaperFiles,
    paperNoteFiles,
    paperUrls,
    publishPaperFiles,
    refetchPaperFiles,
  };
}
