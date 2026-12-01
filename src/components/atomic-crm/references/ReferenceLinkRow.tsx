import { useEffect, useRef, useState } from "react";
import type { ReactElement, ReactNode } from "react";
import { useTranslate } from "ra-core";
import { MessageSquare } from "lucide-react";

import { Button } from "@/components/ui/button";

import type { ReferenceLinkSummary } from "../types";
import { CallCaptureSheet } from "./CallCaptureSheet";
import { CallStatusChip } from "./CallStatusChip";
import { getCallStatusDescriptor } from "./callStatus";
import { ReferenceNoteEditor } from "./ReferenceNoteEditor";
import { ReferencePhoneActions } from "./ReferencePhoneActions";
import { splitPhoneValue } from "./phoneLinks";

export type ReferenceRowIdentity = {
  name: string;
  relationship?: string | null;
  phone?: string | null;
};

const phoneActionsClassName = (phone?: string | null): string => {
  const phoneValue = splitPhoneValue(phone);
  return phoneValue.hadExplicitSeparator && phoneValue.parts.length > 1
    ? ""
    : "sm:flex-row sm:items-center sm:justify-between";
};

/**
 * The shared linked-reference row used by resume references and Reference
 * calls. Keep call capture, notes, phone actions, and call state in one place
 * so the two entry points cannot drift apart.
 */
export const ReferenceLinkRow = ({
  reference,
  link,
  rowIndex,
  nameContent,
  badge,
}: {
  reference: ReferenceRowIdentity;
  link: ReferenceLinkSummary;
  rowIndex?: number;
  nameContent?: (name: string) => ReactNode;
  badge?: ReactNode;
}): ReactElement => {
  const translate = useTranslate();
  const [isNoteOpen, setIsNoteOpen] = useState(false);
  const [isCallCaptureOpen, setIsCallCaptureOpen] = useState(false);
  const noteTriggerRef = useRef<HTMLButtonElement>(null);
  const manualLogTriggerRef = useRef<HTMLButtonElement>(null);
  const didOpenNote = useRef(false);

  useEffect(() => {
    if (isNoteOpen) {
      didOpenNote.current = true;
    } else if (didOpenNote.current) {
      didOpenNote.current = false;
      requestAnimationFrame(() => noteTriggerRef.current?.focus());
    }
  }, [isNoteOpen]);

  const displayRelationship =
    link.effective_relationship || reference.relationship;
  const displayPhone = link.reference_phone || reference.phone;
  const displayName =
    asText(link.reference_name_en) ||
    asText(link.reference_name_he) ||
    reference.name;
  const noteExists = Boolean(link.what_they_said?.trim());
  const noteAriaLabel = `${translate("crm.entity360.resume.readable.noteOpen", {
    name: displayName,
    _: "Open note for %{name}",
  })}${
    noteExists
      ? `; ${translate("crm.entity360.resume.readable.noteSavedAria", {
          _: "note saved",
        })}`
      : ""
  }`;

  const callStatus = getCallStatusDescriptor(link.call_status);
  const lastCallAt = [...(link.conversation_log ?? [])].sort((a, b) =>
    a.at < b.at ? 1 : a.at > b.at ? -1 : 0,
  )[0]?.at;
  // Omitting timeZone deliberately uses the browser's local timezone, matching
  // the user's own call history rather than a fixed server timezone.
  const formattedCallDate = lastCallAt
    ? new Intl.DateTimeFormat("en-US", {
        month: "short",
        day: "numeric",
        hour: "numeric",
        minute: "2-digit",
      }).format(new Date(lastCallAt))
    : null;

  return (
    <article
      className="min-w-0 rounded-xl border p-3 outline-none"
      data-reference-row-index={rowIndex}
      tabIndex={-1}
    >
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <p dir="auto" className="break-words text-sm font-semibold">
            {nameContent ? nameContent(displayName) : displayName}
          </p>
          {badge ? <div className="mt-1">{badge}</div> : null}
          {displayRelationship ? (
            <p
              dir="auto"
              className="mt-1 break-words text-sm text-muted-foreground"
            >
              {displayRelationship}
            </p>
          ) : null}
          <ReferencePhoneActions
            phone={displayPhone}
            referenceName={displayName}
            referenceLink={link}
            manualLogRef={manualLogTriggerRef}
            onManualLog={() => setIsCallCaptureOpen(true)}
            className={phoneActionsClassName(displayPhone)}
          />
        </div>
        <Button
          ref={noteTriggerRef}
          type="button"
          variant="outline"
          aria-label={noteAriaLabel}
          aria-expanded={isNoteOpen}
          aria-haspopup="dialog"
          className="relative min-h-11 min-w-11 shrink-0 gap-1.5 px-3"
          onClick={() => setIsNoteOpen(true)}
        >
          <MessageSquare className="size-4" aria-hidden="true" />
          <span>Notes</span>
          {noteExists ? (
            <span
              className="absolute right-1 top-1 size-2 rounded-full bg-primary"
              aria-hidden="true"
            />
          ) : null}
        </Button>
      </div>
      <div className="mt-3 flex flex-wrap items-center gap-2 text-xs">
        {callStatus.id === "not_started" ? (
          <span className="text-muted-foreground">Not logged</span>
        ) : (
          <>
            <CallStatusChip status={link.call_status} />
            {formattedCallDate ? (
              <span className="text-muted-foreground">
                Last call: {formattedCallDate}
              </span>
            ) : null}
            <span aria-label="Logged" className="font-semibold text-primary">
              ✓
            </span>
          </>
        )}
      </div>
      <ReferenceNoteEditor
        link={link}
        referenceName={displayName}
        open={isNoteOpen}
        onOpenChange={setIsNoteOpen}
      />
      <CallCaptureSheet
        link={link}
        open={isCallCaptureOpen}
        onOpenChange={(open) => {
          setIsCallCaptureOpen(open);
          if (!open) {
            requestAnimationFrame(() => manualLogTriggerRef.current?.focus());
          }
        }}
      />
    </article>
  );
};

const asText = (value?: string | null): string => value?.trim() ?? "";
