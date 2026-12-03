import type { EntityFile } from "../types";

export const REFERENCE_PAPER_MAX_BYTES = 8 * 1024 * 1024;
export const REFERENCE_PAPER_ACCEPT = "image/jpeg,image/png,.jpg,.jpeg,.png";

const REFERENCE_PAPER_ERROR =
  "Could not add this paper note. Use a JPEG or PNG smaller than 8 MiB.";

function extensionOf(name: string): string {
  return name.toLowerCase().split(".").pop() ?? "";
}

export function validateReferencePaperImageType(file: File): string | null {
  if (file.size < 1) return REFERENCE_PAPER_ERROR;
  const extension = extensionOf(file.name);
  const expectedType =
    extension === "jpg" || extension === "jpeg"
      ? "image/jpeg"
      : extension === "png"
        ? "image/png"
        : null;
  if (!expectedType || file.type !== expectedType) return REFERENCE_PAPER_ERROR;
  return null;
}

export function validateReferencePaperImage(file: File): string | null {
  const typeError = validateReferencePaperImageType(file);
  if (typeError) return typeError;
  if (file.size >= REFERENCE_PAPER_MAX_BYTES) return REFERENCE_PAPER_ERROR;
  return null;
}

/**
 * Upload the replacement before removing the old paper note. Cleanup is best
 * effort: once the replacement exists, it is the authoritative copy and must
 * not be rolled back because an old row/object could not be removed.
 */
export async function replaceReferencePaperFile(
  upload: () => Promise<EntityFile>,
  removePrevious: () => Promise<void>,
  _rollbackUpload: (uploaded: EntityFile) => Promise<void>,
): Promise<EntityFile> {
  const uploaded = await upload();
  try {
    await removePrevious();
  } catch (cleanupError) {
    console.error(
      "Reference paper replacement cleanup failed; keeping replacement",
      cleanupError,
    );
  }
  return uploaded;
}

/**
 * Upload a set of replacement pages before removing any previous pages. An
 * upload-phase failure removes every new row/object created by this operation.
 * Once all replacements exist, old-page cleanup is best effort so a later
 * delete failure cannot erase an already-uploaded replacement page.
 */
export async function replaceReferencePaperFiles(
  uploads: readonly (() => Promise<EntityFile>)[],
  removePrevious: readonly (() => Promise<void>)[],
  rollbackUpload: (uploaded: EntityFile) => Promise<void>,
): Promise<EntityFile[]> {
  const uploaded: EntityFile[] = [];
  try {
    for (const upload of uploads) uploaded.push(await upload());
  } catch (error) {
    for (const file of uploaded) {
      try {
        await rollbackUpload(file);
      } catch (rollbackError) {
        console.error("Reference paper pages rollback failed", rollbackError);
      }
    }
    throw error;
  }

  // Cleanup is deliberately detached from the save result. The new batch is
  // authoritative as soon as every upload succeeds; waiting for sequential
  // storage deletes makes an otherwise successful edit look like it failed.
  void Promise.allSettled(removePrevious.map((remove) => remove())).then(
    (results) => {
      results.forEach((result) => {
        if (result.status === "rejected")
          console.error(
            "Reference paper pages cleanup failed; keeping replacements",
            result.reason,
          );
      });
    },
  );
  return uploaded;
}

/** Delete every page in a paper-note batch set, reporting any partial failure. */
export async function deleteReferencePaperFiles(
  files: readonly Pick<EntityFile, "id" | "storage_path">[],
  remove: (file: Pick<EntityFile, "id" | "storage_path">) => Promise<void>,
): Promise<void> {
  const results = await Promise.allSettled(files.map((file) => remove(file)));
  const failures = results.filter((result) => result.status === "rejected");
  if (failures.length > 0) {
    throw new Error(
      failures.length === 1
        ? "We could not delete this picture. Some saved pages remain. Try again."
        : `We could not delete ${failures.length} saved pictures. Some pages remain. Try again.`,
    );
  }
}
