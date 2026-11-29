import { useDataProvider, useGetList } from "ra-core";
import { useEffect, useState } from "react";

import type { CrmDataProvider } from "../providers/types";
import type { EntityFileSummary, ReferenceLinkSummary } from "../types";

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
        pagination: { page: 1, perPage: 10 },
      },
      { enabled },
    );
  const paperFile = paperFiles[0] ?? null;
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
