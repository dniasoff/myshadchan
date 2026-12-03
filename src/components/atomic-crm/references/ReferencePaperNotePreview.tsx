import type { ReactElement } from "react";

import type { ReferenceLinkSummary } from "../types";
import { useReferencePaperNote } from "./referencePaperNote";

export const ReferencePaperNotePreview = ({
  link,
}: {
  link: ReferenceLinkSummary;
}): ReactElement | null => {
  const { paperFiles, paperUrls } = useReferencePaperNote(link);
  if (paperFiles.length === 0) return null;

  return (
    <div className="rounded-md border p-3" data-testid="paper-note-preview">
      <p className="mb-2 text-sm font-medium">Saved paper notes</p>
      <div className="flex flex-col gap-2">
        {paperFiles.map((file, index) => {
          const url = paperUrls[String(file.id)];
          if (!url) return null;
          return (
            <figure key={file.id}>
              <figcaption className="mb-1 text-xs text-muted-foreground">
                Page {index + 1}
              </figcaption>
              <img
                src={url}
                alt={
                  index === 0
                    ? "Saved paper note"
                    : `Saved paper note Page ${index + 1}`
                }
                className="max-h-48 w-full rounded object-contain"
              />
            </figure>
          );
        })}
      </div>
    </div>
  );
};
