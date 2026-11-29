import type { ReactElement } from "react";

import type { ReferenceLinkSummary } from "../types";
import { useReferencePaperNote } from "./referencePaperNote";

export const ReferencePaperNotePreview = ({
  link,
}: {
  link: ReferenceLinkSummary;
}): ReactElement | null => {
  const { paperFile, paperUrl } = useReferencePaperNote(link);
  if (!paperFile || !paperUrl) return null;

  return (
    <div className="rounded-md border p-3" data-testid="paper-note-preview">
      <p className="mb-2 text-sm font-medium">Saved paper note</p>
      <img
        src={paperUrl}
        alt="Saved paper note"
        className="max-h-48 w-full rounded object-contain"
      />
    </div>
  );
};
