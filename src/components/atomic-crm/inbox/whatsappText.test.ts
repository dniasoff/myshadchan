import { describe, expect, it } from "vitest";
import { hasResumeLikeText, parseWhatsAppText } from "./whatsappText";

describe("hasResumeLikeText", () => {
  it("rejects a WhatsApp picture footer after removing its boilerplate", () => {
    expect(
      hasResumeLikeText(
        "Photo from Ronit\nSent from WhatsApp\nhttps://wa.me/972501234567",
      ),
    ).toBe(false);
  });

  it("rejects short text even when it contains a resume field word", () => {
    expect(hasResumeLikeText("Sarah Cohen\nAge: 24")).toBe(false);
  });

  it("accepts a longer resume-shaped capture", () => {
    expect(
      hasResumeLikeText(
        "Sarah Cohen\nAge: 24\nHeight: 5'5\"\nLocation: Brooklyn\nEducation: Seminary and college\nOccupation: Teacher",
      ),
    ).toBe(true);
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
