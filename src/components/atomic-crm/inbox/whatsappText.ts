export type WhatsAppTextPart = {
  text: string;
  bold: boolean;
};

const WHATSAPP_FOOTER_LINE =
  /^\s*(?:photo\s+from\b.*|sent\s+from\s+whatsapp\b.*|(?:https?:\/\/)?(?:www\.)?wa\.me\/\S+.*)\s*$/iu;
const WHATSAPP_LINK = /(?:https?:\/\/)?(?:www\.)?wa\.me\/\S+/giu;
const RESUME_FIELD_HINT =
  /\b(?:age|height|born|location|city|school|seminary|education|occupation|profession|work|job|reference|references|phone|email|single|married|shadchan|community|family|learning|interests?|looking\s+for|male|female)\b/iu;

/**
 * Return whether captured text looks like an actual resume rather than the
 * short footer Android/iOS adds when a picture is shared from WhatsApp.
 *
 * This is deliberately a local, fail-closed heuristic. It never changes the
 * captured text and it is only used to avoid offering a misleading automatic
 * read or Photo promotion; a person can still review the capture and choose
 * the manual Photo action.
 */
export function hasResumeLikeText(source: string | null | undefined): boolean {
  const cleaned = (source ?? "")
    .split(/\r?\n/u)
    .filter((line) => !WHATSAPP_FOOTER_LINE.test(line))
    .join("\n")
    .replace(WHATSAPP_LINK, " ")
    .replace(/\s+/gu, " ")
    .trim();

  return cleaned.length >= 60 && RESUME_FIELD_HINT.test(cleaned);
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
