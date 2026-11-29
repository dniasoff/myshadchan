import { describe, expect, it } from "vitest";
import {
  hasResumeLikeText,
  isPureWhatsAppShareFooter,
  parseWhatsAppText,
} from "./whatsappText";

describe("hasResumeLikeText", () => {
  it("rejects a WhatsApp picture footer after removing its boilerplate", () => {
    expect(
      hasResumeLikeText(
        "Photo from Ronit\nSent from WhatsApp\nhttps://wa.me/972501234567",
      ),
    ).toBe(false);
  });

  it("keeps compact resume text on the normal read path", () => {
    expect(hasResumeLikeText("Sarah Cohen\nAge: 24")).toBe(true);
  });

  it("accepts a compact resume-shaped capture", () => {
    expect(hasResumeLikeText("Miriam Cohen\nAge: 24\nBrooklyn")).toBe(true);
  });

  it("accepts a longer resume-shaped capture", () => {
    expect(
      hasResumeLikeText(
        "Sarah Cohen\nAge: 24\nHeight: 5'5\"\nLocation: Brooklyn\nEducation: Seminary and college\nOccupation: Teacher",
      ),
    ).toBe(true);
  });

  it("strips timestamps while identifying a real WhatsApp footer", () => {
    const footer =
      "11/29/2026, 3:45 PM\nPhoto from Ronit Miller\nSent from WhatsApp\nwa.me/17327669090";

    expect(isPureWhatsAppShareFooter(footer)).toBe(true);
    expect(hasResumeLikeText(footer)).toBe(false);
  });

  it("keeps short and unknown-format leftovers on the normal read path", () => {
    expect(isPureWhatsAppShareFooter("Jane Doe")).toBe(false);
    expect(hasResumeLikeText("Jane Doe")).toBe(true);

    expect(isPureWhatsAppShareFooter("Ari Levi")).toBe(false);
    expect(
      isPureWhatsAppShareFooter("Image shared by Ronit via WhatsApp"),
    ).toBe(false);
    expect(hasResumeLikeText("Image shared by Ronit via WhatsApp")).toBe(true);
  });
});

describe("parseWhatsAppText", () => {
  it("preserves the source while exposing paired bold runs", () => {
    const source = "*Sarah Cohen*\nAge: 24\n<not html>";

    expect(parseWhatsAppText(source)).toEqual({
      parts: [
        { text: "Sarah Cohen", bold: true },
        { text: "\nAge: 24\n<not html>", bold: false },
      ],
      firstBoldText: "Sarah Cohen",
    });
  });

  it("leaves unpaired markers as literal text", () => {
    const source = "Name *not finished\nsecond line";

    expect(parseWhatsAppText(source)).toEqual({
      parts: [{ text: source, bold: false }],
      firstBoldText: null,
    });
  });
});
