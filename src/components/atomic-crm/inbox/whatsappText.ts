export type WhatsAppTextPart = {
  text: string;
  bold: boolean;
};

const WHATSAPP_FOOTER_LINE =
  /^\s*(?:photo\s+from\b.*|sent\s+from\s+whatsapp\b.*|(?:https?:\/\/)?(?:www\.)?wa\.me\/\S+.*)\s*$/iu;
const WHATSAPP_LINK = /(?:https?:\/\/)?(?:www\.)?wa\.me\/\S+/giu;
const WHATSAPP_TIMESTAMP_LINE =
  /^\s*\[?\s*(?:\d{1,2}[:.]\d{2}(?:\s*[ap]m)?|\d{1,2}[/-]\d{1,2}(?:[/-]\d{2,4})?(?:,\s*\d{1,2}[:.]\d{2}(?:\s*[ap]m)?)?)\s*\]?\s*$/iu;

function stripWhatsAppShareJunk(source: string | null | undefined): string {
  return (source ?? "")
    .split(/\r?\n/u)
    .filter(
      (line) =>
        !WHATSAPP_FOOTER_LINE.test(line) && !WHATSAPP_TIMESTAMP_LINE.test(line),
    )
    .join("\n")
    .replace(WHATSAPP_LINK, " ")
    .replace(/\s+/gu, " ")
    .trim();
}

/**
 * Return true only when the supplied capture is clearly just share-sheet
 * boilerplate. This intentionally does not try to prove that text is a full
 * resume: compact or unfamiliar resume text must keep the normal reader and
 * retry path.
 */
export function isPureWhatsAppShareFooter(
  source: string | null | undefined,
): boolean {
  if (!(source ?? "").trim()) return false;

  const cleaned = stripWhatsAppShareJunk(source);
  if (!cleaned) return true;

  const words = cleaned.match(/[\p{L}\p{N}]+/gu) ?? [];
  const letters = cleaned.match(/\p{L}/gu) ?? [];
  return words.length < 3 || letters.length === 0;
}

/**
 * Return whether captured text contains enough meaningful content to leave
 * on the normal resume-reading path. This is deliberately broad: it is safer
 * to let uncertain text be read (and retried) than to claim a resume is in a
 * picture when it may actually be in the text.
 *
 * It never changes the captured text. The stricter no-resume branch uses
 * isPureWhatsAppShareFooter and also requires an actual picture attachment.
 */
export function hasResumeLikeText(source: string | null | undefined): boolean {
  return Boolean((source ?? "").trim()) && !isPureWhatsAppShareFooter(source);
}

/**
 * Render only WhatsApp's paired `*bold*` marker. The returned text is still
 * plain data; callers must render it as text (React does that by default), so
 * pasted HTML and script-looking strings are never interpreted as markup.
 */
export function parseWhatsAppText(source: string): {
  parts: WhatsAppTextPart[];
  firstBoldText: string | null;
} {
  const parts: WhatsAppTextPart[] = [];
  let plain = "";
  let firstBoldText: string | null = null;
  let index = 0;

  const flushPlain = () => {
    if (plain) {
      parts.push({ text: plain, bold: false });
      plain = "";
    }
  };

  while (index < source.length) {
    if (source[index] === "*" && source[index + 1] !== "*") {
      const close = source.indexOf("*", index + 1);
      if (close > index + 1 && source[close + 1] !== "*") {
        flushPlain();
        const text = source.slice(index + 1, close);
        parts.push({ text, bold: true });
        if (firstBoldText === null) firstBoldText = text;
        index = close + 1;
        continue;
      }
    }
    plain += source[index];
    index += 1;
  }
  flushPlain();

  return { parts, firstBoldText };
}
