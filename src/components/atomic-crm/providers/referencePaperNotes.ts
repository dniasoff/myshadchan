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
