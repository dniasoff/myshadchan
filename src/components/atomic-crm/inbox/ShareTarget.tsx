import { useCallback, useEffect, useRef, useState } from "react";
import { Check } from "lucide-react";
import type { Identifier } from "ra-core";
import {
  Form,
  useDataProvider,
  useGetList,
  useNotify,
  useTranslate,
} from "ra-core";
import { useNavigate, useSearchParams } from "react-router";

import { AutocompleteInput } from "@/components/admin/autocomplete-input";
import { SaveButton } from "@/components/admin/form";
import { ReferenceInput } from "@/components/admin/reference-input";
import { FormToolbar } from "@/components/admin/simple-form";
import { TextInput } from "@/components/admin/text-input";
import { cn } from "@/lib/utils";

import type { CrmDataProvider } from "../providers/types";
import type {
  CreateShidduchInput,
  InboxItem,
  InboxSource,
  Single,
} from "../types";
import { createShadchanInline } from "../shidduchim/createShadchanInline";
import { INBOX_PRIMARY_CTA_CLASS, INBOX_SOURCE_META } from "./inboxMeta";
import { LinkToShidduchSearch } from "./LinkToShidduchSearch";
import { SuggestedByFields } from "./SuggestedByFields";
import {
  resolveSuggestedByValues,
  suggestedByPhoneForName,
} from "./suggestedBy";
import {
  suggestedByNameFromInboxItem,
  suggestedByPhoneFromInboxItem,
  hasResumeDocumentAttachment,
  useResolveInboxItem,
} from "./useResolveInboxItem";
import { useParseResume } from "./useParseResume";
import { isPureWhatsAppShareFooter, parseWhatsAppText } from "./whatsappText";
import {
  uploadSharedFiles,
  applyParsedResumeFields,
  deriveShareSource,
  removeSharedFilesBestEffort,
  SHARE_RECOVERY_FAILURE_COPY,
  SHARE_UPLOAD_FAILURE_COPY,
} from "./ShareTarget.helpers";

/**
 * Story 10.1 (Task 1): must match `src/sw.ts`'s own copy of these three
 * literals exactly — that file's own header explains why they cannot be
 * imported from one shared module (it is a separate build, the service
 * worker bundle, not the app bundle this file ships in). Keep both in sync
 * if either changes.
 *
 * The leading "/" is load-bearing, not stylistic: `Cache.match()` parses a
 * bare string key as a URL, and a key without one (e.g. "<uuid>:manifest")
 * gets its UUID read as a URL SCHEME by the real Cache API, which rejects it
 * — `src/sw.ts`'s own header comment has the full reproduction.
 */
const SHARE_TARGET_CACHE = "share-target-inbox";
const SHARE_ORPHANED_ATTACHMENTS_KEY = "myshadchan.share.orphaned-attachments";
const shareTargetManifestKey = (shareKey: string) =>
  `/share-target-inbox/${shareKey}/manifest`;
const shareTargetFileKey = (shareKey: string, index: number) =>
  `/share-target-inbox/${shareKey}/${index}`;

function rememberOrphanedShareAttachments(paths: string[]): void {
  const record = { recordedAt: new Date().toISOString(), paths };
  try {
    const existing = window.sessionStorage.getItem(
      SHARE_ORPHANED_ATTACHMENTS_KEY,
    );
    const records = existing ? JSON.parse(existing) : [];
    const nextRecords = Array.isArray(records) ? records : [];
    window.sessionStorage.setItem(
      SHARE_ORPHANED_ATTACHMENTS_KEY,
      JSON.stringify([...nextRecords, record].slice(-20)),
    );
  } catch (storageError) {
    console.error("ShareTarget.orphanedAttachments.sessionStorage.error", {
      paths,
      storageError,
    });
  }
}

/** The three source choices AC 2 renders — a plain three-way toggle, not a
 * new resource. `InboxSource` also has `"email"`/`"upload"`/`"shadchan"`,
 * none reachable from a share sheet. */
type ShareSourceTab = Extract<
  InboxSource,
  "whatsapp" | "sms" | "photo" | "upload"
>;
const SOURCE_TABS: ShareSourceTab[] = ["whatsapp", "sms", "photo", "upload"];

/** The exact `{title, type, path, src}` shape `postmark/
 * extractAndUploadAttachments.ts` writes for an emailed attachment (AD-6:
 * one attachment shape across channels, one renderer). Declared locally
 * rather than imported from `../types` — `InboxItem.attachments` is
 * `unknown[] | null` there today; a specific shape is still assignable to
 * it either way, so this file does not need to wait on that type changing. */
type SharedAttachment = {
  title: string;
  type: string;
  path: string;
  src: string;
  size: number;
};

/** One image thumbnail in the preview panel. The filename travels WITH
 * the object URL because the preview list is filtered to images before
 * it is mapped — so its indices no longer line up with `files`, and the
 * name cannot be recovered by position at render time. */
type SharedImagePreview = { url: string; name: string };

type SharedFileManifestEntry = {
  name: string;
  type: string;
  kind?: "image" | "resume";
};

/** The result of trying to read back whatever `src/sw.ts` stashed in the
 * Cache API for one share. `failed` is true whenever the capture is
 * incomplete — no Cache API support, no manifest, or one or more files
 * missing from the cache — so the caller can tell the user something was
 * lost instead of silently uploading a placeholder in its place (review
 * fix F5, MEDIUM). */
type SharedFilesResult = { files: File[]; failed: boolean };

function isPictureFile(file: File): boolean {
  const type = (file.type ?? "").trim().toLowerCase();
  return (
    type.startsWith("image/") ||
    /\.(gif|heic|heif|jpeg|jpg|png|webp)$/iu.test(file.name)
  );
}

/** Task 1's counterpart read: the `fetch` handler in `src/sw.ts` stores each
 * shared file (plus a small JSON manifest recording name/type, since a
 * cached `Response` carries bytes and a content-type but no filename) and
 * redirects here with `?shareKey=…`. Reading it back rebuilds real `File`s;
 * the cache entries are deleted immediately after so a page refresh never
 * re-imports the same files.
 *
 * Review fix (F5, MEDIUM): a missing cache entry (e.g. the browser evicted
 * it under storage pressure between the worker's write and this read) used
 * to be papered over with `new Blob([], …)` — a fabricated, empty file
 * silently uploaded and recorded as if it were the user's real photo, with
 * nothing telling them. A missing entry is now simply DROPPED, and `failed`
 * tells the caller to say so.
 */
async function readSharedFiles(shareKey: string): Promise<SharedFilesResult> {
  if (typeof caches === "undefined") return { files: [], failed: true };
  const cache = await caches.open(SHARE_TARGET_CACHE);
  const manifestResponse = await cache.match(shareTargetManifestKey(shareKey));
  if (!manifestResponse) return { files: [], failed: true };
  const manifest = (await manifestResponse.json()) as SharedFileManifestEntry[];
  const results = await Promise.all(
    manifest.map(async (entry, index) => {
      const fileResponse = await cache.match(
        shareTargetFileKey(shareKey, index),
      );
      if (!fileResponse) return null;
      const blob = await fileResponse.blob();
      return new File([blob], entry.name, { type: entry.type });
    }),
  );
  await Promise.all([
    cache.delete(shareTargetManifestKey(shareKey)),
    ...manifest.map((_, index) =>
      cache.delete(shareTargetFileKey(shareKey, index)),
    ),
  ]);
  const files = results.filter((file): file is File => file !== null);
  return { files, failed: files.length < manifest.length };
}

/**
 * PWA share-target landing (Epic 2, mockup `isShare`; Story 10.1 replaces
 * the auto-file-and-redirect body this used to have). Android/WhatsApp/SMS
 * share a redt straight into the app; `public/manifest.json`'s
 * `share_target` (now Level 2, POST) routes text AND files through
 * `src/sw.ts`'s `fetch` handler to this screen, which lets the user set the
 * source, resolve who sent it and who it's for, optionally link it to an
 * existing suggestion instead of creating a new one, or skip straight to
 * the Inbox — never losing the capture (AC 6).
 */
export const ShareTarget = () => {
  const [searchParams] = useSearchParams();
  const dataProvider = useDataProvider<CrmDataProvider>();
  const { resolveAsNewShidduch, resolveAsLinkToExisting } =
    useResolveInboxItem();
  const { parse } = useParseResume();
  const navigate = useNavigate();
  const notify = useNotify();
  const translate = useTranslate();
  const handled = useRef(false);

  const title = searchParams.get("title") ?? "";
  const text = searchParams.get("text") ?? "";
  const url = searchParams.get("url") ?? "";
  const shareKey = searchParams.get("shareKey");
  // Keep the source byte-for-byte. The separate emptiness check below is only
  // for deciding whether a capture exists; it must never change what is saved.
  const rawText = [title, text, url]
    .filter((value) => value.length > 0)
    .join("\n");
  const hasRawText = rawText.trim().length > 0;
  const parsedTextResumeRef = useRef<Awaited<ReturnType<typeof parse>> | null>(
    null,
  );
  const shareReadPromise = useRef<Promise<Awaited<
    ReturnType<typeof parse>
  > | null> | null>(null);
  const shareReadStarted = useRef(false);
  const [shareReadState, setShareReadState] = useState<
    | "idle"
    | "reading"
    | "saved"
    | "skipped"
    | "failed"
    | "unavailable"
    | "no_resume_text"
  >("idle");

  // `null` = still resolving from the Cache API (only when a `shareKey` was
  // handed off); an empty array covers both "no shareKey" and "no files".
  const [files, setFiles] = useState<File[] | null>(null);
  const hasSharedPicture = files?.some(isPictureFile) ?? false;
  const hasNoResumeText =
    hasSharedPicture && hasRawText && isPureWhatsAppShareFooter(rawText);
  const [sourceTab, setSourceTab] = useState<ShareSourceTab | null>(null);
  const [singleId, setSingleId] = useState<Identifier | null>(null);
  const [isSaving, setIsSaving] = useState(false);
  const [shareCaptureFailure, setShareCaptureFailure] = useState<{
    message: string;
    retryable: boolean;
  } | null>(null);
  // {url, name}, not a bare url: the filename is the ONLY description a
  // screen-reader user can be given of what they are about to file, and
  // a photo shared with no accompanying text leaves the preview panel
  // otherwise empty. The list is filtered before it is mapped, so the
  // indices do not line up with `files` — the name has to travel with
  // the object URL rather than being looked up later.
  const [imagePreviews, setImagePreviews] = useState<SharedImagePreview[]>([]);

  // AC 1: read the shared file(s) back exactly once per landing. Review fix
  // (F5, MEDIUM): a partial or total read failure now surfaces as a warning
  // instead of silently uploading a fabricated placeholder in its place —
  // the share still lands (never AC 6's "nothing is ever lost"), just
  // without the file(s) that couldn't be recovered.
  useEffect(() => {
    if (handled.current) return;
    handled.current = true;

    if (!shareKey) {
      setFiles([]);
      return;
    }
    void readSharedFiles(shareKey).then(({ files: readFiles, failed }) => {
      setFiles(readFiles);
      if (failed) {
        notify(
          translate("crm.inbox.share.fileReadError", {
            _: "Couldn't load the shared file — you can still file this without it.",
          }),
          { type: "warning" },
        );
      }
    });
  }, [shareKey, notify, translate]);

  // AC 2: document shares are labelled as shared files, not photos. Images
  // retain the existing Photo source, while a PDF/Word share is persisted as
  // an Upload source and shown with the calm "Shared file" label below.
  // set once, the moment `files` first resolves; never overridden after,
  // so the user's own tab choice (AC 2: "changeable before saving") sticks.
  useEffect(() => {
    if (files === null || sourceTab !== null) return;
    setSourceTab(
      files.length === 0
        ? "whatsapp"
        : files.some((file) => !file.type.startsWith("image/"))
          ? "upload"
          : "photo",
    );
  }, [files, sourceTab]);

  // No worker/query-string share landed here at all (a direct, un-shared
  // visit to /#/share) — nothing to file, matching the previous
  // auto-redirect's fast path.
  useEffect(() => {
    if (files !== null && files.length === 0 && !hasRawText) {
      navigate("/inbox_items", { replace: true });
    }
  }, [files, hasRawText, navigate]);

  // Image thumbnails (Task 4: "a preview of the raw text or image(s)").
  // Revoked on every recompute so a re-share never leaks the previous set.
  useEffect(() => {
    const previews = (files ?? [])
      .filter((file) => file.type.startsWith("image/"))
      .map((file) => ({ url: URL.createObjectURL(file), name: file.name }));
    setImagePreviews(previews);
    return () => {
      previews.forEach((preview) => URL.revokeObjectURL(preview.url));
    };
  }, [files]);

  // AC 4: a household with exactly one single needs no picker — nothing to
  // disambiguate. `ShidduchInputs.tsx`'s own `single_id` ReferenceInput
  // excludes archived singles the same way (2.5 AC-8).
  const { data: singles } = useGetList<Single>("singles", {
    filter: { "status@neq": "archived" },
    pagination: { page: 1, perPage: 50 },
    sort: { field: "first_name_en", order: "ASC" },
  });

  useEffect(() => {
    if (singleId == null && singles && singles.length === 1) {
      setSingleId(singles[0].id);
    }
  }, [singles, singleId]);

  // AC 3's inline "+ Add a shadchan" (FR78): the shared helper (review fix
  // F4) also wired through `InboxResolveDialog.tsx` and `ShidduchCreate.tsx`
  // now — one function, not a divergent copy per screen.
  const handleCreateShadchan = createShadchanInline(dataProvider);

  /** Task 4: "creates the inbox_items row first" — shared by "Save" and by
   * every "Link" press in `LinkToShidduchSearch`, so the raw capture (and
   * any shared photo) is preserved identically no matter which resolve path
   * runs next, including a bare "Skip".
   *
   * Story 10.6: the row is created BEFORE uploading files, so a failed DB
   * write never leaves orphaned storage objects. Files are uploaded into a
   * row-scoped path (`{accountId}/inbox/{inboxItemId}/{uuid}{ext}`); the
   * same row is then updated with the attachment metadata. */
  const createInboxItem = useCallback(async (): Promise<InboxItem> => {
    const derivedSource: ShareSourceTab = deriveShareSource(files ?? []);
    const { data } = await dataProvider.create<InboxItem>("inbox_items", {
      data: {
        source: sourceTab ?? derivedSource,
        raw_text: hasRawText ? rawText : null,
        attachments: null,
        status: "unresolved",
      },
    });
    const item = data;

    if (files && files.length > 0) {
      let uploadedAttachments: SharedAttachment[] = [];
      let partialUploadedAttachments: SharedAttachment[] = [];
      let cleanupFailedAttachments: SharedAttachment[] = [];
      let partialCleanupAttempted = false;
      try {
        uploadedAttachments = await uploadSharedFiles(
          files,
          item.id,
          async (uploaded) => {
            partialUploadedAttachments = uploaded;
            partialCleanupAttempted = true;
            cleanupFailedAttachments = await removeSharedFilesBestEffort(
              uploaded,
              (path) => dataProvider.removeInboxAttachment(path),
            );
          },
        );
        const { data: updated } = await dataProvider.update<InboxItem>(
          "inbox_items",
          {
            id: item.id,
            data: {
              attachments:
                uploadedAttachments.length > 0 ? uploadedAttachments : null,
            },
            previousData: item,
          },
        );
        return updated ?? item;
      } catch (error) {
        const cleanupCandidates =
          partialUploadedAttachments.length > 0
            ? partialUploadedAttachments
            : uploadedAttachments;
        if (!partialCleanupAttempted && cleanupCandidates.length > 0) {
          cleanupFailedAttachments = await removeSharedFilesBestEffort(
            cleanupCandidates,
            (path) => dataProvider.removeInboxAttachment(path),
          );
        }
        if (cleanupFailedAttachments.length > 0) {
          let recoverySaved = false;
          for (let attempt = 0; attempt < 2 && !recoverySaved; attempt += 1) {
            try {
              await dataProvider.update<InboxItem>("inbox_items", {
                id: item.id,
                data: { attachments: cleanupFailedAttachments },
                previousData: item,
              });
              recoverySaved = true;
            } catch (cleanupError) {
              if (attempt === 1) {
                console.error(
                  "ShareTarget.orphanedAttachments",
                  cleanupFailedAttachments.map((attachment) => attachment.path),
                  cleanupError,
                );
              }
            }
          }
          if (!recoverySaved) {
            const orphanedPaths = cleanupFailedAttachments.map(
              (attachment) => attachment.path,
            );
            rememberOrphanedShareAttachments(orphanedPaths);
            console.error(
              "ShareTarget.orphanedAttachments.recoveryFailed",
              `Failed to persist cleanup paths: ${orphanedPaths.join(", ")}`,
            );
          }
          setShareCaptureFailure({
            message: SHARE_RECOVERY_FAILURE_COPY,
            retryable: false,
          });
        } else {
          let rowDeleted = false;
          try {
            await dataProvider.delete("inbox_items", {
              id: item.id,
              previousData: item,
            });
            rowDeleted = true;
          } catch (cleanupError) {
            console.error("ShareTarget.rowCleanup.error", cleanupError);
          }
          setShareCaptureFailure({
            message: rowDeleted
              ? SHARE_UPLOAD_FAILURE_COPY
              : SHARE_RECOVERY_FAILURE_COPY,
            retryable: rowDeleted,
          });
        }
        throw error;
      }
    }

    return item;
  }, [dataProvider, files, hasRawText, rawText, sourceTab]);

  // Review fix (F6, MEDIUM): Save, every "Link" press, and Skip each used
  // to call `createInboxItem()` independently. Any sequence that runs more
  // than one of them for the SAME share — a link that fails after the row
  // was already created, followed by Save or Skip; a double click; two
  // resolve paths racing — created a second `inbox_items` row and
  // re-uploaded the shared photo a second time. `getOrCreateInboxItem`
  // caches the first SUCCESSFUL creation so every later call reuses the
  // same item instead of making a new one; a failed attempt clears the
  // cache so the next click gets a genuine retry rather than being stuck
  // replaying the same rejection.
  const createdItemRef = useRef<Promise<InboxItem> | null>(null);
  const getOrCreateInboxItem = useCallback((): Promise<InboxItem> => {
    if (!createdItemRef.current) {
      createdItemRef.current = createInboxItem().catch((error: unknown) => {
        createdItemRef.current = null;
        throw error;
      });
    }
    return createdItemRef.current;
  }, [createInboxItem]);

  // The row is created as soon as automatic reading starts. Keep its source
  // in step with a later tab choice so the persisted capture reflects what
  // Ronit selected, not whichever tab happened to be derived first.
  const latestSourceTabRef = useRef<ShareSourceTab | null>(sourceTab);
  latestSourceTabRef.current = sourceTab;
  const sourceSyncPromiseRef = useRef(Promise.resolve());
  const syncCreatedItemSource = useCallback(() => {
    const queued = sourceSyncPromiseRef.current.then(async () => {
      const cached = createdItemRef.current;
      if (!cached) return;
      const item = await cached;
      const nextSource = latestSourceTabRef.current;
      if (!nextSource || item.source === nextSource) return;
      const { data: updated } = await dataProvider.update<InboxItem>(
        "inbox_items",
        {
          id: item.id,
          data: { source: nextSource },
          previousData: item,
        },
      );
      createdItemRef.current = Promise.resolve(
        updated ?? { ...item, source: nextSource },
      );
    });
    sourceSyncPromiseRef.current = queued.catch((error: unknown) => {
      setShareCaptureFailure({
        message: "Couldn't update where this share came from. Try again.",
        retryable: true,
      });
      console.error("ShareTarget.sourceUpdate.error", error);
    });
    return queued;
  }, [dataProvider]);

  useEffect(() => {
    if (sourceTab !== null) {
      void syncCreatedItemSource().catch(() => undefined);
    }
  }, [sourceTab, syncCreatedItemSource]);

  const getOrCreateAndSyncInboxItem = useCallback(async () => {
    const item = await getOrCreateInboxItem();
    await syncCreatedItemSource();
    return createdItemRef.current ? await createdItemRef.current : item;
  }, [getOrCreateInboxItem, syncCreatedItemSource]);

  const readSharedText = useCallback(async () => {
    if (!hasRawText || hasNoResumeText || files === null) return;
    if (shareReadPromise.current) return shareReadPromise.current;
    setShareReadState("reading");
    const promise = (async () => {
      try {
        const item = await getOrCreateAndSyncInboxItem();
        if (hasResumeDocumentAttachment(item)) {
          setShareReadState("skipped");
          return null;
        }
        const result = await parse(item);
        parsedTextResumeRef.current = result;
        setShareReadState("saved");
        return result;
      } catch (error) {
        const message = error instanceof Error ? error.message : "";
        setShareReadState(
          /monthly|entitled|allowance|available/i.test(message)
            ? "unavailable"
            : "failed",
        );
        return null;
      } finally {
        shareReadPromise.current = null;
      }
    })();
    shareReadPromise.current = promise;
    return promise;
  }, [files, getOrCreateAndSyncInboxItem, hasNoResumeText, hasRawText, parse]);

  // The helper intentionally closes over the one-shot capture promise. The
  // ref guard prevents a render-driven effect retry from reading twice.
  useEffect(() => {
    if (files !== null && hasRawText && !shareReadStarted.current) {
      shareReadStarted.current = true;
      if (hasNoResumeText) {
        setShareReadState("no_resume_text");
        // The capture must still be saved, but this path intentionally never
        // calls the paid reader.
        void getOrCreateAndSyncInboxItem().catch(() => undefined);
      } else {
        void readSharedText();
      }
    }
  }, [
    files,
    getOrCreateAndSyncInboxItem,
    hasNoResumeText,
    hasRawText,
    readSharedText,
  ]);

  const retryShareCapture = () => {
    setShareCaptureFailure(null);
    shareReadStarted.current = false;
    if (hasNoResumeText) {
      setShareReadState("no_resume_text");
      void getOrCreateAndSyncInboxItem().catch(() => undefined);
    } else if (hasRawText) {
      void readSharedText();
    } else {
      void getOrCreateAndSyncInboxItem().catch(() => undefined);
    }
  };

  const resolveSingleId = (): Identifier | null => {
    if (singleId != null) return singleId;
    if (singles && singles.length === 1) return singles[0].id;
    return null;
  };

  const handleSave = async (values: Record<string, unknown>) => {
    const resolvedSingleId = resolveSingleId();
    if (resolvedSingleId == null) {
      notify(
        translate("crm.inbox.share.pickSingleError", {
          _: "Choose which single this is for",
        }),
        { type: "error" },
      );
      return;
    }
    setIsSaving(true);
    try {
      const item = await getOrCreateAndSyncInboxItem();
      const suggestedBy = await resolveSuggestedByValues(values);
      const suggestedByName =
        suggestedBy.suggestedByName ?? suggestedByNameFromInboxItem(item);
      const input: CreateShidduchInput = {
        single_id: resolvedSingleId,
        shadchan_id: suggestedBy.shadchanId,
        suggested_by_name: suggestedByName,
        // ShareTarget has no capture-time From field today. If a future or
        // resumed item already carries a phone, preserve it; otherwise the
        // filing field remains genuinely optional rather than invented.
        suggested_by_phone:
          suggestedBy.suggestedByName != null
            ? suggestedByPhoneForName(
                suggestedByName,
                suggestedBy.suggestedByPhone,
              )
            : suggestedByPhoneFromInboxItem(item),
        origin: "channel",
        initial_state: "new",
        visibility: "shared",
        redt_date: item.created_at.split("T")[0],
        name_en:
          typeof values.name_en === "string" && values.name_en.trim()
            ? values.name_en.trim()
            : null,
      };
      let textDraft = parsedTextResumeRef.current;
      if (!textDraft && shareReadPromise.current) {
        textDraft = await shareReadPromise.current;
      }
      // Once the automatic read has settled unsuccessfully, filing must keep
      // the exact Inbox capture as-is. A Save click is not an implicit retry:
      // retrying here would make a second model request after a transient
      // failure. The visible Try again action is the explicit retry path.
      if (
        hasRawText &&
        !hasResumeDocumentAttachment(item) &&
        !textDraft &&
        shareReadState === "idle"
      ) {
        try {
          textDraft = await parse(item);
          parsedTextResumeRef.current = textDraft;
        } catch {
          // The Inbox capture remains the source of truth. Filing manually is
          // still available when automatic reading is unavailable.
        }
      }
      if (textDraft) {
        const manuallyEnteredName = input.name_en ?? null;
        applyParsedResumeFields(
          input,
          textDraft.fields,
          manuallyEnteredName,
          parseWhatsAppText(item.raw_text ?? "").firstBoldText,
        );
      }
      await resolveAsNewShidduch(
        item,
        input,
        hasRawText && !hasResumeDocumentAttachment(item)
          ? {
              rawDraft: textDraft?.rawDraft ?? null,
              sections: textDraft?.sections ?? null,
            }
          : undefined,
      );
      notify(
        translate("crm.inbox.share.saved", { _: "Filed as a suggestion" }),
        {
          type: "info",
        },
      );
      navigate("/inbox_items", { replace: true });
    } catch (error) {
      notify(
        error instanceof Error
          ? error.message
          : translate("crm.inbox.share.saveError", {
              _: "Couldn't file that share",
            }),
        { type: "error" },
      );
    } finally {
      setIsSaving(false);
    }
  };

  // Review fix (F6, MEDIUM): now guarded by `isSaving` exactly like Save and
  // Skip — Save/Skip/every other "Link" row were still clickable while a
  // link was in flight, which could race two resolve paths against the
  // same freshly-created item.
  const handleLinkToExisting = async (shidduchimId: Identifier) => {
    setIsSaving(true);
    try {
      const item = await getOrCreateAndSyncInboxItem();
      await resolveAsLinkToExisting(item, shidduchimId);
      notify(
        translate("crm.inbox.share.linked", {
          _: "Linked to the existing suggestion",
        }),
        { type: "info" },
      );
      navigate("/inbox_items", { replace: true });
    } catch (error) {
      notify(
        error instanceof Error
          ? error.message
          : translate("crm.inbox.share.saveError", {
              _: "Couldn't file that share",
            }),
        { type: "error" },
      );
    } finally {
      setIsSaving(false);
    }
  };

  // AC 6: always available, and behaves exactly as before this story — a
  // bare unresolved row, nothing ever lost.
  const handleSkip = async () => {
    setIsSaving(true);
    try {
      await getOrCreateAndSyncInboxItem();
      notify(
        translate("crm.inbox.share.skipped", { _: "Shared to your inbox" }),
        {
          type: "info",
        },
      );
      navigate("/inbox_items", { replace: true });
    } catch (error) {
      notify(
        error instanceof Error
          ? error.message
          : translate("crm.inbox.share.saveError", {
              _: "Couldn't file that share",
            }),
        { type: "error" },
      );
    } finally {
      setIsSaving(false);
    }
  };

  const sharedDocumentCount = (files ?? []).filter(
    (file) => !file.type.startsWith("image/"),
  ).length;

  if (files === null || sourceTab === null) {
    return (
      <div className="grid min-h-[40vh] place-items-center text-sm text-muted-foreground">
        {translate("crm.inbox.share.loading", { _: "Filing what you shared…" })}
      </div>
    );
  }

  return (
    <div className="mx-auto flex max-w-2xl flex-col gap-6 p-4 sm:p-6">
      <h1 className="font-display text-2xl font-semibold tracking-tight">
        {translate("crm.inbox.share.title", { _: "File this share" })}
      </h1>

      {/* AC 2: source tabs — a plain three-way toggle, no new resource. */}
      <div
        role="tablist"
        aria-label={translate("crm.inbox.share.sourceLabel", {
          _: "Where this came from",
        })}
        className="flex gap-2"
      >
        {SOURCE_TABS.map((tab) => {
          const meta = INBOX_SOURCE_META[tab];
          const Icon = meta.icon;
          const isActive = sourceTab === tab;
          const sourceLabel = tab === "upload" ? "Shared file" : meta.label;
          return (
            <button
              key={tab}
              type="button"
              role="tab"
              aria-selected={isActive}
              onClick={() => setSourceTab(tab)}
              className={cn(
                "inline-flex min-h-11 items-center gap-1.5 rounded-xl border px-3 py-2 text-sm font-medium transition-colors",
                isActive
                  ? "border-primary bg-primary/10 text-primary"
                  : "border-border text-muted-foreground hover:text-foreground",
              )}
            >
              <Icon className="size-4" aria-hidden="true" />
              {translate(`crm.inbox.source_${tab}`, { _: sourceLabel })}
              {isActive ? (
                <Check className="size-3.5" aria-hidden="true" />
              ) : null}
            </button>
          );
        })}
      </div>

      {/* Task 4: "a preview of the raw text or image(s)". */}
      <div className="rounded-2xl border border-border bg-secondary/60 p-4">
        {rawText ? (
          <p
            className="whitespace-pre-wrap break-words text-sm leading-relaxed text-foreground"
            dir="auto"
          >
            {parseWhatsAppText(rawText).parts.map((part, index) =>
              part.bold ? (
                <strong key={index}>{part.text}</strong>
              ) : (
                <span key={index}>{part.text}</span>
              ),
            )}
          </p>
        ) : imagePreviews.length === 0 ? (
          <p className="text-sm text-muted-foreground">
            {translate("crm.inbox.share.noPreview", {
              _: "No text — see the attached file.",
            })}
          </p>
        ) : null}
        {hasRawText ? (
          <div
            role="status"
            aria-live="polite"
            aria-busy={shareReadState === "reading"}
            className="mt-3 rounded-xl border border-border bg-background/60 p-3 text-sm"
          >
            <p className="font-medium">
              {shareReadState === "reading"
                ? "Reading the text now…"
                : shareReadState === "saved"
                  ? "Resume tab saved"
                  : shareReadState === "skipped"
                    ? "Resume file ready"
                    : shareReadState === "no_resume_text"
                      ? "This message has no resume text. The resume is in the picture."
                      : shareReadState === "failed"
                        ? "We couldn’t read the text yet."
                        : shareReadState === "unavailable"
                          ? "Automatic reading is not available right now."
                          : "Reading this text into the Resume tab starts automatically."}
            </p>
            <p className="text-muted-foreground">
              {shareReadState === "no_resume_text"
                ? "Your original text is still saved."
                : shareReadState === "saved"
                  ? "You can review and edit the suggestion before filing."
                  : shareReadState === "skipped"
                    ? "Automatic text reading is skipped because a resume file is attached."
                    : "Your original text is still saved."}
            </p>
            {(shareReadState === "failed" ||
              shareReadState === "unavailable") &&
            shareCaptureFailure?.retryable !== false ? (
              <button
                type="button"
                className="mt-2 min-h-11 rounded-lg border px-3 text-sm font-medium"
                onClick={() => {
                  shareReadStarted.current = false;
                  void readSharedText();
                }}
              >
                Try again
              </button>
            ) : null}
          </div>
        ) : null}
        {shareCaptureFailure ? (
          <div
            role="alert"
            className="mt-3 rounded-xl border border-destructive/40 bg-destructive/5 p-3 text-sm"
          >
            <p className="font-medium">{shareCaptureFailure.message}</p>
            {shareCaptureFailure.retryable ? (
              <button
                type="button"
                className="mt-2 min-h-11 rounded-lg border px-3 text-sm font-medium"
                onClick={retryShareCapture}
              >
                Try again
              </button>
            ) : null}
          </div>
        ) : null}
        {sharedDocumentCount > 0 ? (
          <p className="text-sm text-muted-foreground">
            {sharedDocumentCount} shared file
            {sharedDocumentCount === 1 ? "" : "s"} ready to file as a resume.
          </p>
        ) : null}
        {imagePreviews.length > 0 ? (
          <>
            <p className="mt-2 text-sm text-muted-foreground">
              {translate("crm.inbox.share.photoCount", {
                smart_count: imagePreviews.length,
                _: "%{smart_count} photo ready to file |||| %{smart_count} photos ready to file",
              })}
            </p>
            <div className="mt-2 flex flex-wrap gap-2">
              {imagePreviews.map((preview) => (
                <img
                  key={preview.url}
                  src={preview.url}
                  alt={preview.name}
                  className="h-24 w-24 rounded-lg object-cover"
                />
              ))}
            </div>
          </>
        ) : null}
      </div>

      <Form
        onSubmit={handleSave}
        mode="onBlur"
        defaultValues={{
          suggested_by_name: "",
          suggested_by_phone: "",
          name_en: parseWhatsAppText(rawText).firstBoldText ?? "",
        }}
      >
        <div className="flex flex-col gap-4">
          {/* AC 3: shadchan typeahead + inline "+ Add a shadchan". */}
          <ReferenceInput
            source="shadchan_id"
            reference="shadchanim"
            filter={{ "archived_at@is": null }}
          >
            <AutocompleteInput
              label={translate("crm.inbox.share.shadchanLabel", {
                _: "Shadchan",
              })}
              helperText={translate("crm.inbox.share.shadchanHelper", {
                _: "Optional — who suggested this match",
              })}
              onCreate={handleCreateShadchan}
            />
          </ReferenceInput>

          <SuggestedByFields />

          <TextInput
            source="name_en"
            label={
              parseWhatsAppText(rawText).firstBoldText
                ? "Suggested name"
                : "Name of the person"
            }
            dir="auto"
            helperText={
              parseWhatsAppText(rawText).firstBoldText
                ? "Taken from the first bold words. You can change it."
                : false
            }
          />

          {/* AC 4: a pill picker, shown only when there is more than one
              single to disambiguate. */}
          {singles && singles.length > 1 ? (
            <div className="flex flex-col gap-2">
              <span className="text-xs font-semibold uppercase tracking-[0.06em] text-muted-foreground">
                {translate("crm.inbox.share.singleLabel", {
                  _: "Which single is this for?",
                })}
              </span>
              <div className="flex flex-wrap gap-2">
                {singles.map((single) => {
                  const label =
                    [single.first_name_en, single.last_name_en]
                      .filter(Boolean)
                      .join(" ") || `#${single.id}`;
                  const isActive = singleId === single.id;
                  return (
                    <button
                      key={String(single.id)}
                      type="button"
                      onClick={() => setSingleId(single.id)}
                      className={cn(
                        "min-h-11 rounded-full border px-3 py-1.5 text-sm font-medium transition-colors",
                        isActive
                          ? "border-primary bg-primary/10 text-primary"
                          : "border-border text-muted-foreground hover:text-foreground",
                      )}
                    >
                      {label}
                    </button>
                  );
                })}
              </div>
            </div>
          ) : null}

          {/* AC 5: link to an existing suggestion instead of creating one. */}
          <div className="flex flex-col gap-2">
            <span className="text-xs font-semibold uppercase tracking-[0.06em] text-muted-foreground">
              {translate("crm.inbox.share.linkLabel", {
                _: "Or link to an existing suggestion",
              })}
            </span>
            <LinkToShidduchSearch
              onLink={handleLinkToExisting}
              disabled={
                isSaving ||
                shareReadState === "reading" ||
                shareCaptureFailure !== null
              }
            />
          </div>

          <FormToolbar>
            <div className="flex flex-row justify-between gap-2">
              <button
                type="button"
                onClick={() => void handleSkip()}
                disabled={
                  isSaving ||
                  shareReadState === "reading" ||
                  shareCaptureFailure !== null
                }
                className="inline-flex h-11 items-center rounded-xl px-4 text-sm font-medium text-muted-foreground hover:text-foreground"
              >
                {translate("crm.inbox.share.skip", {
                  _: "Skip — drop it in my Inbox",
                })}
              </button>
              <SaveButton
                label={translate("crm.inbox.share.save", {
                  _: "Save & review",
                })}
                className={INBOX_PRIMARY_CTA_CLASS}
                disabled={
                  isSaving ||
                  shareReadState === "reading" ||
                  shareCaptureFailure !== null
                }
              />
            </div>
          </FormToolbar>
        </div>
      </Form>
    </div>
  );
};

ShareTarget.path = "/share";
