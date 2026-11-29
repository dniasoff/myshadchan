import { useDataProvider, useGetList } from "ra-core";
import { useEffect, useState } from "react";

import type { CrmDataProvider } from "../providers/types";
import type { EntityFileSummary, ReferenceLinkSummary } from "../types";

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
  return (
    files.filter(isReferencePaperNoteFile).sort((left, right) => {
      const createdAt = right.created_at.localeCompare(left.created_at);
      return createdAt || Number(right.id) - Number(left.id);
    })[0] ?? null
  );
}

export function makeReferencePaperNoteFile(
  file: File,
  referenceId: string | number,
  kind: "upload" | "handwriting" = "upload",
): File {
  const extension =
    file.name.match(/\.(jpe?g|png)$/iu)?.[0].toLowerCase() ??
    (file.type === "image/png" ? ".png" : ".jpg");
  return new File(
    [file],
    `${REFERENCE_PAPER_NOTE_FILE_PREFIX}${kind}-${referenceId}-${Date.now()}${extension}`,
    { type: file.type },
  );
}

export function useReferencePaperNote(
  link: ReferenceLinkSummary,
  enabled = true,
): {
  paperFile: EntityFileSummary | null;
  paperUrl: string | null;
  refetchPaperFiles: () => Promise<unknown>;
} {
  const dataProvider = useDataProvider<CrmDataProvider>();
  const { data: paperFiles = [], refetch: refetchPaperFiles } =
    useGetList<EntityFileSummary>(
      "entity_files_summary",
      {
        filter: { target_type: "reference", target_id: link.reference_id },
        sort: { field: "created_at", order: "DESC" },
        pagination: { page: 1, perPage: 10_000 },
      },
      { enabled },
    );
  const paperFile = selectReferencePaperNoteFile(paperFiles);
  const [paperUrl, setPaperUrl] = useState<string | null>(null);

  useEffect(() => {
    let active = true;
    if (!enabled || !paperFile) {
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
  }, [dataProvider, enabled, paperFile]);

  return { paperFile, paperUrl, refetchPaperFiles };
}
