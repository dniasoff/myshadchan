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
 * Upload the replacement before removing the old paper note, but clean up the
 * replacement if the old row/object cannot be removed.
 */
export async function replaceReferencePaperFile(
  upload: () => Promise<EntityFile>,
  removePrevious: () => Promise<void>,
  rollbackUpload: (uploaded: EntityFile) => Promise<void>,
): Promise<EntityFile> {
  const uploaded = await upload();
  try {
    await removePrevious();
  } catch (error) {
    try {
      await rollbackUpload(uploaded);
    } catch (rollbackError) {
      console.error(
        "Reference paper replacement rollback failed",
        rollbackError,
      );
    }
    throw error;
  }
  return uploaded;
}

/**
 * Upload a set of replacement pages before removing any previous pages. Any
 * failure removes every new row/object that was created by this operation.
 */
export async function replaceReferencePaperFiles(
  uploads: readonly (() => Promise<EntityFile>)[],
  removePrevious: readonly (() => Promise<void>)[],
  rollbackUpload: (uploaded: EntityFile) => Promise<void>,
): Promise<EntityFile[]> {
  const uploaded: EntityFile[] = [];
  try {
    for (const upload of uploads) uploaded.push(await upload());
    for (const remove of removePrevious) await remove();
    return uploaded;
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
}
