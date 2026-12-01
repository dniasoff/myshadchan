import {
  withLifecycleCallbacks,
  type GetListResult,
  type Identifier,
  type RaRecord,
  type ResourceCallbacks,
} from "ra-core";
import fakeRestDataProvider from "ra-data-fakerest";

import type {
  Account,
  AccountMember,
  AddEducationInput,
  AddResumeReferenceInput,
  AddResumeReferenceResult,
  AddRedtInput,
  AiEntitlementInfo,
  ChildGrant,
  ChildGrantAccessLevel,
  ChildGrantPreview,
  Connection,
  ConnectionInvitePreview,
  DemoOnboardingState,
  ContextMember,
  CreateReferenceForShidduchInput,
  CreateShidduchInput,
  CreateThreadInput,
  EntityFile,
  EntityTargetType,
  InboxAttachment,
  InboxItem,
  Invite,
  InvitableRole,
  InvitePreview,
  LinkReferenceInput,
  Listing,
  LogReferenceCallInput,
  MatchReferenceInput,
  MergeResolution,
  Member,
  MemberFormData,
  MyContext,
  MyPersona,
  Persona,
  PipelineState,
  RedtViaConnectionInput,
  Reference,
  ReferenceLink,
  ReferenceMatchCandidate,
  ReferenceMergePreview,
  Resume,
  ResumePhoto,
  ShareAccessLog,
  ShareLink,
  Shadchan,
  Shidduch,
  ShidduchCatch,
  ShidduchEducation,
  Thread,
  ThreadParticipant,
  ThreadVisibility,
} from "../../types";
import { ENTITY_TARGET_TYPES } from "../../types";
import {
  MAX_CHILD_PAPERS,
  validateChildDocument,
} from "../../singles/ChildDocuments/childDocuments";
import { ENTITY_FILE_DELETE_CHANGED_MESSAGE } from "../entityFileDeleteErrors";
import {
  buildResumeInboxStoragePath,
  toResumeInboxPickerItem,
} from "../../resumes/resumeInbox";
import {
  canDeleteInboxItem,
  getSafeInboxAttachmentExtension,
  getRemovableInboxAttachmentPaths,
  hasValidInboxAttachmentPaths,
  isInboxAttachmentPurgePath,
  type InboxAttachmentPurge,
  type InboxDeleteResult,
} from "../../inbox/inboxDelete";
import {
  assertSingleTarget,
  deleteEntityFile as deleteEntityFileImpl,
  signEntityFileUrl as signEntityFileUrlImpl,
  uploadEntityFile as uploadEntityFileImpl,
} from "./internal/entityFiles";
import type {
  EntityFileDeleteTokenParams,
  ReplaceEntityFileParams,
} from "../supabase/entityFiles";
import { copyInboxAttachmentsToEntityFiles as copyInboxAttachmentsToEntityFilesImpl } from "./internal/inboxAttachments";
import type { CopyInboxAttachmentsParams } from "./internal/inboxAttachments";
import type {
  EntityFileBlobUrls,
  UploadEntityFileParams,
} from "./internal/entityFiles";
import {
  attachInboxAttachmentToResumeFile as attachInboxAttachmentToResumeFileImpl,
  readResume as readResumeImpl,
  removeResumeFile as removeResumeFileImpl,
  signResumeFileUrl as signResumeFileUrlImpl,
  rereadResume as rereadResumeImpl,
  uploadResumeFile as uploadResumeFileImpl,
} from "./internal/resumes";
import type {
  AttachInboxAttachmentToResumeFileParams,
  ResumeFileBlobUrls,
  UploadResumeFileParams,
} from "./internal/resumes";
import {
  copyInboxAttachmentToResumePhoto as copyInboxAttachmentToResumePhotoImpl,
  hideResumePhoto as hideResumePhotoImpl,
  findResumePhotoBySource as findResumePhotoBySourceImpl,
  restoreResumePhoto as restoreResumePhotoImpl,
  signResumePhotoUrl as signResumePhotoUrlImpl,
  uploadResumePhoto as uploadResumePhotoImpl,
} from "./internal/resumePhotos";
import { suggestedByPhoneSearchDigits } from "../../inbox/suggestedBy";
import type {
  ResumePhotoBlobUrls,
  FindResumePhotoBySourceParams,
  CopyInboxAttachmentToResumePhotoParams,
  UploadResumePhotoParams,
} from "./internal/resumePhotos";
import {
  INITIAL_PIPELINE_STATES,
  isValidTransition,
  PIPELINE_TRANSITIONS,
  SINGLE_VISIBLE_STATES,
} from "../../shidduchim/pipelineStates";
import type { ConfigurationContextValue } from "../../root/ConfigurationContext";
import { UNENTITLED_AI } from "../commons/aiEntitlement";
import type { CrmDataProvider } from "../types";
import type { InboxResolutionUpdateParams } from "../supabase/inboxResolution";
import type {
  ShidduchReadState,
  ShidduchStoragePurgeResult,
} from "../../shidduchim/shidduchLifecycle";
import {
  authProvider as defaultAuthProvider,
  USER_STORAGE_KEY,
} from "./authProvider";
import generateData from "./dataGenerator";
import { applyShowcaseOverlay } from "./dataGenerator/showcase";
import { SEEDED_FILE_BLOBS } from "./dataGenerator/fileAssets";
import type { Db } from "./dataGenerator/types";
import { withSupabaseFilterAdapter } from "./internal/supabaseAdapter";
import { resolveContextMembership } from "./internal/accountMemberships";
import {
  addResumeReferenceToShidduch,
  createReferenceForShidduch,
  linkReferenceToShidduch,
  logReferenceCall,
  computeDiligenceProgress,
} from "./internal/referenceLinks";
import { matchReferenceOnEntry } from "./internal/referenceMatch";
import { addPersona, getMyPersonas } from "./internal/personas";
import { removePersona } from "./internal/removePersona";
import {
  removePersonaAdmin,
  restorePersonaAdmin,
} from "./internal/removePersonaAdmin";
import { getMyContexts, switchActiveContext } from "./internal/contexts";
import { createInvite, revokeInvite } from "./internal/invites";
import {
  createConnectionInvite,
  revokeConnectionInvite,
  previewConnectionInvite,
  acceptConnectionInvite,
  endConnection,
} from "./internal/connections";
import {
  createChildGrant as createChildGrantImpl,
  revokeChildGrant as revokeChildGrantImpl,
  previewChildGrant as previewChildGrantImpl,
  acceptChildGrant as acceptChildGrantImpl,
  severChildGrant as severChildGrantImpl,
  regrantChildGrant as regrantChildGrantImpl,
  updateChildGrantAccess as updateChildGrantAccessImpl,
} from "./internal/grants";
import {
  createMessage,
  createThread,
  createThreadParticipant,
  markThreadRead as markThreadReadImpl,
  setThreadVisibility as setThreadVisibilityImpl,
} from "./internal/threads";
import { redtViaConnection as redtViaConnectionImpl } from "./internal/redting";
import { trustSenderAndRelease } from "./internal/trustedSenders";
import type {
  TrustSenderParams,
  TrustSenderResult,
} from "./internal/trustedSenders";
import {
  assertListingInsertNotLocked,
  consentToRepublishListing as consentToRepublishListingImpl,
  lockListingOnSingleWithdrawal,
} from "./internal/listingWithdrawal";
import { stampShareLinkDefaults } from "./internal/shareLinks";
import {
  catchShidduch,
  computeShidduchCatchCount,
} from "./internal/shidduchCatch";
import {
  assertNoKnownHalachicConflict,
  hasKnownHalachicConflict,
} from "./internal/halachicEligibility";
import {
  mergeReferences,
  previewReferenceMerge,
} from "./internal/referenceMerge";
import {
  enrichReferenceLinks,
  enrichReferences,
} from "./internal/referenceSummary";
import {
  getAnalyticsSummary as getAnalyticsSummaryImpl,
  getCounterMetrics as getCounterMetricsImpl,
  setAnalyticsEnabled as setAnalyticsEnabledImpl,
} from "./internal/analytics";
import type {
  AnalyticsEventsSummaryRow,
  CounterMetrics,
} from "../../analytics/types";

export interface CreateFakeRestDataProviderOptions {
  db?: Db;
  latency?: number;
  authProvider?: Pick<typeof defaultAuthProvider, "getIdentity">;
  silent?: boolean;
  /** Start this isolated provider with the full official showcase graph. */
  showcase?: boolean;
}

const cloneFakeRestValue = <T>(value: T): T => {
  if (typeof structuredClone === "function") return structuredClone(value);
  return JSON.parse(JSON.stringify(value)) as T;
};

const cloneDbCollections = (source: Db): Db => {
  const copy = { ...source } as Db;
  const target = copy as unknown as Record<string, unknown>;
  for (const key of Object.keys(source)) {
    const value = (source as unknown as Record<string, unknown>)[key];
    if (Array.isArray(value)) target[key] = value.map(cloneFakeRestValue);
  }
  return copy;
};

const randomShowcaseToken = (): string => {
  const cryptoApi = globalThis.crypto;
  if (!cryptoApi?.randomUUID) {
    throw new Error("FakeRest showcase requires Web Crypto for bearer tokens");
  }
  return `${cryptoApi.randomUUID()}${cryptoApi.randomUUID()}`;
};

const randomShowcaseHash = (): string =>
  randomShowcaseToken().replaceAll("-", "").slice(0, 64);

const prepareShowcaseInstance = (showcaseDb: Db): void => {
  const now = Date.now();
  const expiresInDays = (days: number): string =>
    new Date(now + days * 24 * 60 * 60 * 1000).toISOString();

  showcaseDb.invites = showcaseDb.invites.map((invite) => ({
    ...invite,
    token: randomShowcaseToken(),
    expires_at: expiresInDays(invite.status === "pending" ? 14 : 30),
    email: invite.email.replace(/@[^@]+$/, "@demo.invalid"),
  }));
  showcaseDb.connection_invites = showcaseDb.connection_invites.map(
    (invite) => ({
      ...invite,
      token_hash: randomShowcaseHash(),
      expires_at: expiresInDays(invite.status === "pending" ? 14 : 30),
    }),
  );
  showcaseDb.child_grants = showcaseDb.child_grants.map((grant) => ({
    ...grant,
    token_hash: randomShowcaseHash(),
    expires_at: expiresInDays(grant.status === "pending" ? 14 : 30),
  }));
  showcaseDb.share_links = showcaseDb.share_links.map((share) => ({
    ...share,
    token: randomShowcaseToken(),
    expires_at: expiresInDays(21),
  }));
};

const processConfigLogo = async (logo: any): Promise<string> => {
  if (typeof logo === "string") return logo;
  if (logo?.rawFile instanceof File) {
    return (await convertFileToBase64(logo)) as string;
  }
  return logo?.src ?? "";
};

/**
 * FakeRest mirror of the database's structural guarantees on `interactions`
 * (AD-3). Postgres enforces these with CHECK constraints and a revoked DELETE
 * grant; without the same rules here, demo mode would happily accept rows the
 * real backend rejects, and the demo would teach the wrong thing.
 *
 *   scope 'shidduch' + target 'reference'          -> must carry a reference_link_id
 *   scope 'shidduch' + target 'shidduch'           -> the target IS the parent, no link
 *   scope 'account'  + target 'reference'          -> no shidduch context, no link
 *   scope 'account'  + target 'shadchan'/'single'  -> always account-scoped (Story 3.5,
 *                                                      contract §8): neither entity has one
 *                                                      shidduch parent to derive visibility
 *                                                      from, so there is no fourth state.
 */
const assertValidInteraction = (data: {
  target_type?: string;
  scope?: string;
  reference_link_id?: unknown;
}) => {
  const targetType = data.target_type ?? "reference";
  const scope = data.scope ?? "account";
  const hasLink = data.reference_link_id != null;

  if (scope !== "shidduch" && scope !== "account") {
    throw new Error(`invalid interaction scope: ${scope}`);
  }
  if (!ENTITY_TARGET_TYPES.includes(targetType as EntityTargetType)) {
    throw new Error(`invalid interaction target_type: ${targetType}`);
  }

  const valid =
    (scope === "shidduch" && targetType === "reference" && hasLink) ||
    (scope === "shidduch" && targetType === "shidduch" && !hasLink) ||
    (scope === "account" && targetType === "reference" && !hasLink) ||
    (scope === "account" &&
      (targetType === "shadchan" || targetType === "single") &&
      !hasLink);

  if (!valid) {
    throw new Error(
      "an interaction must declare which parent its visibility derives from: " +
        `scope=${scope}, target_type=${targetType}, ` +
        `reference_link_id=${hasLink ? "set" : "null"}`,
    );
  }
};

export const createDataProvider = ({
  db = generateData(),
  latency = 300,
  authProvider,
  silent = false,
  showcase = false,
}: CreateFakeRestDataProviderOptions = {}): CrmDataProvider => {
  const baselineSnapshot = cloneDbCollections(db);
  const createPreparedShowcaseSnapshot = (): Db => {
    const snapshot = applyShowcaseOverlay(baselineSnapshot);
    prepareShowcaseInstance(snapshot);
    return snapshot;
  };
  if (showcase) db = cloneDbCollections(createPreparedShowcaseSnapshot());
  const baseDataProvider = fakeRestDataProvider(db, !silent, latency);
  // Demo / onboarding (Stage B): mirrors accounts.demo for the FakeRest
  // session. A showcase provider is already seeded; ordinary test providers
  // remain a clean baseline until seedDemo() is called.
  let fakeDemo = showcase;
  // Starts affirmed in the browser demo: `make start-demo` exists to show the
  // product, and a consent screen in front of it teaches nothing. The real
  // client is the one that must ask, and `age_affirmation_pending()` is what
  // makes it.
  let fakeAgeAffirmed = true;
  let demoOnboardingState: DemoOnboardingState | null = null;
  // Context switcher (2.4 AC-6): mirrors member_state.active_account_id for
  // the FakeRest session. Story 2.1 added no fakerest member_state
  // emulation ("it changes no src/ file"), so this story is the first
  // consumer and adds the minimal fake state itself — no fake table, just
  // this closure-local variable, written only by switchActiveContext below.
  let activeAccountId: Identifier | null = null;
  const primaryAccountId = (nextDb: Db): Identifier =>
    nextDb.accounts.find((account) => Number(account.id) === 1)?.id ??
    nextDb.accounts.find((account) => account.kind === "household")?.id ??
    1;
  if (showcase) activeAccountId = primaryAccountId(db);
  const getIdentity = async () =>
    authProvider?.getIdentity?.() ?? defaultAuthProvider.getIdentity?.();

  // Files tab (Story 3.7): the AD-10 mirror's in-memory "bytes" — see
  // ./internal/entityFiles.ts. One map per createDataProvider() session, so
  // a fresh demo/test session never sees a previous one's blob URLs.
  const entityFileBlobUrls: EntityFileBlobUrls = new Map();
  const finalizedEntityFileDeletes = new Set<string>();

  // Inbox captures use the private `attachments` bucket in production. The
  // demo keeps the same metadata shape and holds the bytes in object URLs.
  const inboxAttachmentBlobUrls = new Map<string, string>();
  // FakeRest mirror of public.inbox_attachment_purge. The map is session-local
  // but durable across a failed Storage attempt and drained on later loads.
  const inboxAttachmentPurge = new Map<string, InboxAttachmentPurge>();
  let nextInboxAttachmentPurgeId = 1;
  const shidduchStoragePurge = new Map<
    string,
    {
      id: number;
      account_id: Identifier;
      bucket: string;
      storage_path: string;
      kind: "object" | "prefix";
      not_before: number;
      sweeps_remaining: number;
    }
  >();
  let nextShidduchStoragePurgeId = 1;
  // FakeRest has no trigger-backed history table, so retain the same
  // server-owned stage history in this provider session. Undo rows point back
  // to their forward row just like shidduch_stage_transitions.undo_of_id.
  const shidduchUndoMoves = new Map<
    string,
    Array<{
      from: PipelineState;
      to: PipelineState;
      previousCloseReason: string | null;
      producedCloseReason: string | null;
      undoOf: number | null;
      undone: boolean;
    }>
  >();

  // Resume tab (Story 5.3): the same in-memory "bytes" idea, kept in its own
  // map (a different bucket, `documents`, in the real backend) — see
  // ./internal/resumes.ts.
  const resumeFileBlobUrls: ResumeFileBlobUrls = new Map();
  const removedResumeFilePaths = new Set<string>();

  // Photo tab (Story 5.4): the same in-memory "bytes" idea again, its own
  // map (a different `photos/` prefix of the same `documents` bucket in the
  // real backend) — see ./internal/resumePhotos.ts.
  const resumePhotoBlobUrls: ResumePhotoBlobUrls = new Map();

  // Richer demo data (seed_demo plan): if the generated Db included seeded
  // files, pre-populate the in-memory blob maps so those files can be signed
  // and downloaded in the demo without a separate upload round-trip.
  const seededBlobs = (db as any)[SEEDED_FILE_BLOBS];
  if (seededBlobs) {
    seededBlobs.resumeFiles?.forEach((url: string, path: string) =>
      resumeFileBlobUrls.set(path, url),
    );
    seededBlobs.resumePhotos?.forEach((url: string, path: string) =>
      resumePhotoBlobUrls.set(path, url),
    );
    seededBlobs.entityFiles?.forEach((url: string, path: string) =>
      entityFileBlobUrls.set(path, url),
    );
  }

  const fakeRestResources = Object.keys(baselineSnapshot).filter((key) =>
    Array.isArray(
      (baselineSnapshot as unknown as Record<string, unknown>)[key],
    ),
  );

  const resetBlobMap = (map: Map<string, string>, nextDb: Db, key: string) => {
    for (const url of map.values()) {
      if (url.startsWith("blob:")) URL.revokeObjectURL(url);
    }
    map.clear();
    const nextBlobs = (nextDb as any)[SEEDED_FILE_BLOBS];
    nextBlobs?.[key]?.forEach((url: string, path: string) =>
      map.set(path, url),
    );
  };

  const resetInboxAttachmentBlobUrls = () => {
    for (const url of inboxAttachmentBlobUrls.values()) {
      if (url.startsWith("blob:")) URL.revokeObjectURL(url);
    }
    inboxAttachmentBlobUrls.clear();
    inboxAttachmentPurge.clear();
    nextInboxAttachmentPurgeId = 1;
  };

  const restoreBlobMap = (
    map: Map<string, string>,
    snapshot: Map<string, string>,
  ) => {
    map.clear();
    for (const [path, url] of snapshot) map.set(path, url);
  };

  // Demo seed/clear is a lifecycle transaction from the app's perspective.
  // The underlying FakeRest provider is asynchronous, so a second call must
  // wait for the first one instead of interleaving collection replacement.
  let demoLifecycleTail: Promise<void> = Promise.resolve();
  const withDemoLifecycleLock = async <T>(operation: () => Promise<T>) => {
    const previous = demoLifecycleTail;
    let release!: () => void;
    demoLifecycleTail = new Promise<void>((resolve) => {
      release = resolve;
    });
    await previous;
    try {
      return await operation();
    } finally {
      release();
    }
  };

  /**
   * FakeRest's Database copies rows into private Collections at construction,
   * so changing the source Db arrays alone is not a lifecycle operation.
   * Rebuild every collection through the underlying provider while retaining
   * the provider/database instance used by the mounted app.
   */
  const applyFakeRestGraph = async (nextDb: Db): Promise<void> => {
    for (const resource of fakeRestResources) {
      const current = await baseDataProvider.getList(resource, {
        filter: {},
        pagination: { page: 1, perPage: 100_000 },
        sort: { field: "id", order: "ASC" },
      });
      if (current.data.length > 0) {
        await baseDataProvider.deleteMany(resource, {
          ids: current.data.map((row: any) => row.id),
        });
      }
    }
    const nextRecord = nextDb as unknown as Record<string, unknown>;
    for (const resource of fakeRestResources) {
      for (const row of (nextRecord[resource] as any[]) ?? []) {
        await baseDataProvider.create(resource, {
          data: cloneFakeRestValue(row),
        });
      }
    }

    const currentRecord = db as unknown as Record<string, unknown>;
    for (const resource of fakeRestResources) {
      currentRecord[resource] = ((nextRecord[resource] as any[]) ?? []).map(
        cloneFakeRestValue,
      );
    }
  };

  const snapshotFakeRestGraph = async (): Promise<Db> => {
    const snapshot = cloneDbCollections(db);
    const snapshotRecord = snapshot as unknown as Record<string, unknown>;
    const currentCollections = await Promise.all(
      fakeRestResources.map(
        async (resource) =>
          [
            resource,
            await baseDataProvider.getList(resource, {
              filter: {},
              pagination: { page: 1, perPage: 100_000 },
              sort: { field: "id", order: "ASC" },
            }),
          ] as const,
      ),
    );
    for (const [resource, current] of currentCollections) {
      snapshotRecord[resource] = current.data.map((row: any) =>
        cloneFakeRestValue(row),
      );
    }
    return snapshot;
  };

  const replaceFakeRestGraph = async (nextDb: Db): Promise<void> => {
    // Snapshot the live FakeRest collections, not only the source arrays. The
    // mounted provider may contain customer-created rows and those must be
    // part of an atomic lifecycle rollback too.
    const previousDb = await snapshotFakeRestGraph();
    const previousEntityFiles = new Map(entityFileBlobUrls);
    const previousInboxAttachments = new Map(inboxAttachmentBlobUrls);
    const previousInboxAttachmentPurge = new Map(inboxAttachmentPurge);
    const previousNextInboxAttachmentPurgeId = nextInboxAttachmentPurgeId;
    const previousResumeFiles = new Map(resumeFileBlobUrls);
    const previousResumePhotos = new Map(resumePhotoBlobUrls);
    const previousActiveAccountId = activeAccountId;
    try {
      // Stage the complete target graph before changing lifecycle flags. If a
      // collection mutation rejects, the old graph and all session state are
      // restored before the error reaches the caller.
      const stagedDb = cloneDbCollections(nextDb);
      await applyFakeRestGraph(stagedDb);
      resetInboxAttachmentBlobUrls();
      resetBlobMap(entityFileBlobUrls, stagedDb, "entityFiles");
      resetBlobMap(resumeFileBlobUrls, stagedDb, "resumeFiles");
      resetBlobMap(resumePhotoBlobUrls, stagedDb, "resumePhotos");
      activeAccountId = primaryAccountId(stagedDb);
    } catch (error) {
      try {
        await applyFakeRestGraph(previousDb);
      } catch (rollbackError) {
        console.error("fakerest.demoLifecycle.rollback.error", rollbackError);
      }
      const currentRecord = db as unknown as Record<string, unknown>;
      const previousRecord = previousDb as unknown as Record<string, unknown>;
      for (const resource of fakeRestResources) {
        currentRecord[resource] = (
          (previousRecord[resource] as any[]) ?? []
        ).map(cloneFakeRestValue);
      }
      restoreBlobMap(entityFileBlobUrls, previousEntityFiles);
      restoreBlobMap(inboxAttachmentBlobUrls, previousInboxAttachments);
      inboxAttachmentPurge.clear();
      for (const [key, row] of previousInboxAttachmentPurge) {
        inboxAttachmentPurge.set(key, row);
      }
      nextInboxAttachmentPurgeId = previousNextInboxAttachmentPurgeId;
      restoreBlobMap(resumeFileBlobUrls, previousResumeFiles);
      restoreBlobMap(resumePhotoBlobUrls, previousResumePhotos);
      activeAccountId = previousActiveAccountId;
      throw error;
    }
  };

  // Emulate the shidduchim_summary view (AD-10 FakeRest mirror): enrich each
  // shidduch with its shadchan name ("via {shadchan}"), single names, and
  // reference count, joining the in-memory tables.
  const enrichShidduchim = async (rows: any[]) => {
    if (rows.length === 0) return rows;
    const [
      { data: shadchanim },
      { data: singles },
      { data: allShidduchim },
      refLinksResult,
      redtsResult,
    ] = await Promise.all([
      baseDataProvider.getList("shadchanim", {
        filter: { "archived_at@is": null },
        pagination: { page: 1, perPage: 10_000 },
        sort: { field: "id", order: "ASC" },
      }),
      baseDataProvider.getList("singles", {
        filter: {},
        pagination: { page: 1, perPage: 10_000 },
        sort: { field: "id", order: "ASC" },
      }),
      // The whole account's shidduchim, so catch_count can compare each row
      // against every other suggestion (mirrors shidduchim_catch_summary).
      baseDataProvider.getList("shidduchim", {
        filter: {},
        pagination: { page: 1, perPage: 10_000 },
        sort: { field: "id", order: "ASC" },
      }),
      baseDataProvider
        .getList("reference_links", {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        })
        .catch(() => ({ data: [] as any[] })),
      baseDataProvider
        .getList("redts", {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        })
        .catch(() => ({ data: [] as any[] })),
    ]);
    const shadchanById = new Map(
      shadchanim
        .filter((shadchan: any) => shadchan.archived_at == null)
        .map((s: any) => [s.id, s]),
    );
    const singleById = new Map(singles.map((c: any) => [c.id, c]));
    const refLinks = refLinksResult.data;
    const redts = redtsResult.data;
    return rows.map((row: any) => {
      const sh = shadchanById.get(row.shadchan_id);
      const firstShadchan = shadchanById.get(row.first_suggested_by);
      const c = singleById.get(row.single_id);
      return {
        ...row,
        first_suggested_by: firstShadchan ? row.first_suggested_by : null,
        shadchan_name: sh?.name ?? null,
        shadchan_name_he: sh?.name_he ?? null,
        single_first_name_en: c?.first_name_en ?? null,
        single_first_name_he: c?.first_name_he ?? null,
        single_last_name_en: c?.last_name_en ?? null,
        single_last_name_he: c?.last_name_he ?? null,
        nb_references: refLinks.filter((rl: any) => rl.shidduchim_id === row.id)
          .length,
        nb_redts: redts.filter((r: any) => r.shidduchim_id === row.id).length,
        catch_count: computeShidduchCatchCount(
          row,
          (allShidduchim as any[]).filter(
            (candidate: any) =>
              String(candidate.account_id) === String(row.account_id) &&
              candidate.archived_at == null,
          ),
        ),
      };
    });
  };

  // Story 3.6 — the FakeRest resolver behind both the actor_member_id
  // create-path stamp below and enrichInteractions()'s can_moderate: "the
  // demo caller's own identity plus their active membership in the
  // currently active account", the emulation counterpart of
  // `current_member_id()`.
  const resolveCallerMembership = async (): Promise<{
    userId: string;
    membership: AccountMember | null;
  } | null> => {
    const identity = await getIdentity();
    if (identity == null) return null;
    const userId = String(identity.id);
    const membership = await resolveContextMembership(
      baseDataProvider,
      userId,
      activeAccountId,
    );
    return { userId, membership };
  };

  // Files tab (Story 3.7): the FakeRest mirror of `current_context_id()` —
  // "the caller's currently active account", falling back to 1 only when no
  // identity/membership resolves at all (mirrors createShidduchImpl's own
  // `single?.account_id ?? 1` fallback below).
  const resolveCurrentAccountId = async (): Promise<Identifier> => {
    const caller = await resolveCallerMembership();
    return caller?.membership?.account_id ?? activeAccountId ?? 1;
  };

  const requireCallerMembership = async (): Promise<{
    userId: string;
    membership: AccountMember;
  }> => {
    const caller = await resolveCallerMembership();
    if (!caller?.membership) {
      throw new Error("No active account context");
    }
    return { userId: caller.userId, membership: caller.membership };
  };

  const assertEntityFileMutationRole = (role: AccountMember["role"]): void => {
    if (
      role !== "parent_admin" &&
      role !== "self_manager" &&
      role !== "helper" &&
      role !== "shadchan"
    ) {
      throw new Error("entity file changes are not available to this role");
    }
  };

  const assertResumeUploadRole = (role: AccountMember["role"]): void => {
    if (role !== "parent_admin" && role !== "self_manager") {
      throw new Error(
        'new row violates row-level security policy for table "resumes"',
      );
    }
  };

  const requireEntityFileMutationMembership = async (): Promise<{
    userId: string;
    membership: AccountMember;
  }> => {
    const caller = await requireCallerMembership();
    assertEntityFileMutationRole(caller.membership.role);
    return caller;
  };

  const getAcceptedGrantSingleIds = async (
    accountId: Identifier,
  ): Promise<Set<string>> => {
    const { data: grants } = await baseDataProvider.getList<ChildGrant>(
      "child_grants",
      {
        filter: {
          grantee_account_id: accountId,
          status: "accepted",
        },
        pagination: { page: 1, perPage: 10_000 },
        sort: { field: "id", order: "ASC" },
      },
    );
    return new Set(grants.map((grant) => String(grant.target_single_id)));
  };

  const assertCanViewShidduch = async (current: any): Promise<void> => {
    const caller = await requireCallerMembership();
    const sameAccount =
      String(current.account_id) === String(caller.membership.account_id);
    if (sameAccount) {
      if (caller.membership.role !== "single") return;
      const { data: single } = await baseDataProvider.getOne("singles", {
        id: current.single_id,
      });
      if (
        String(single?.account_id) === String(caller.membership.account_id) &&
        String(single?.member_id) === String(caller.membership.id)
      ) {
        return;
      }
    } else if (caller.membership.role !== "single") {
      const grantedSingleIds = await getAcceptedGrantSingleIds(
        caller.membership.account_id,
      );
      if (grantedSingleIds.has(String(current.single_id))) return;
    }
    throw new Error("shidduch not found in the active context");
  };

  const pageRows = <T>(rows: T[], params: any) => {
    const page = params.pagination?.page ?? 1;
    const perPage = params.pagination?.perPage ?? 25;
    const start = (page - 1) * perPage;
    return { data: rows.slice(start, start + perPage), total: rows.length };
  };

  const matchesShidduchSearch = (row: any, query: string): boolean => {
    const terms = query.toLocaleLowerCase().trim().split(/\s+/).filter(Boolean);
    if (terms.length === 0) return true;

    const textFields = [
      row.suggested_by_name,
      row.shadchan_name,
      row.shadchan_name_he,
      row.name_en,
      row.name_he,
      row.person,
      row.single_first_name_en,
      row.single_first_name_he,
      row.single_last_name_en,
      row.single_last_name_he,
      row.father_en,
      row.father_he,
      row.mother_en,
      row.mother_he,
      row.location_en,
      row.location_he,
    ]
      .filter((value): value is string => typeof value === "string")
      .map((value) => value.toLocaleLowerCase());
    if (
      terms.some((term) => textFields.some((value) => value.includes(term)))
    ) {
      return true;
    }

    const queryDigits = suggestedByPhoneSearchDigits(query);
    const phoneDigits = suggestedByPhoneSearchDigits(row.suggested_by_phone);
    return queryDigits !== "" && phoneDigits.includes(queryDigits);
  };

  const findBaseRow = async <T extends RaRecord<Identifier>>(
    resource: string,
    id: Identifier,
  ): Promise<T | undefined> => {
    const { data } = await baseDataProvider.getList<T>(resource, {
      filter: { id },
      pagination: { page: 1, perPage: 1 },
      sort: { field: "id", order: "ASC" },
    });
    return data[0];
  };

  // FakeRest has no database RLS, so these readers deliberately reconstruct
  // the account/accepted-grant boundaries before any summary enrichment. This
  // keeps the demo honest about the same standalone shadchan, household, and
  // child-grant contexts that Postgres enforces.
  const getVisibleShidduchim = async (params: any) => {
    const caller = await resolveCallerMembership();
    if (!caller?.membership) return { data: [] as any[], total: 0 };
    const membership = caller.membership;
    const { q, ...filter } = params.filter ?? {};
    const hasSearch = typeof q === "string" && q.trim() !== "";
    const { data: rows } = await baseDataProvider.getList("shidduchim", {
      ...params,
      filter,
      pagination: { page: 1, perPage: 10_000 },
    });
    const [{ data: singles }, grantedSingleIds] = await Promise.all([
      baseDataProvider.getList("singles", {
        filter: {},
        pagination: { page: 1, perPage: 10_000 },
        sort: { field: "id", order: "ASC" },
      }),
      getAcceptedGrantSingleIds(membership.account_id),
    ]);
    const ownSingleIds = new Set(
      singles
        .filter(
          (single: any) =>
            String(single.account_id) === String(membership.account_id) &&
            String(single.member_id) === String(membership.id),
        )
        .map((single: any) => String(single.id)),
    );
    const singleById = new Map(
      singles.map((single: any) => [String(single.id), single]),
    );
    const visible = rows.filter((row: any) => {
      if (
        membership.role === "single" &&
        (row.visibility !== "shared" ||
          !SINGLE_VISIBLE_STATES[row.pipeline_state as PipelineState])
      ) {
        return false;
      }
      const single = singleById.get(String(row.single_id));
      if (
        single &&
        hasKnownHalachicConflict(single, {
          gender: row.person_gender,
          kohen_status: row.kohen_status,
          marital_status: row.marital_status,
        })
      ) {
        return false;
      }
      if (String(row.account_id) === String(membership.account_id)) {
        return (
          membership.role !== "single" ||
          ownSingleIds.has(String(row.single_id))
        );
      }
      return (
        membership.role !== "single" &&
        grantedSingleIds.has(String(row.single_id))
      );
    });
    return hasSearch
      ? { data: visible, total: visible.length }
      : pageRows(visible, params);
  };

  const getVisibleSingles = async (params: any) => {
    const caller = await resolveCallerMembership();
    if (!caller?.membership) return { data: [] as any[], total: 0 };
    const membership = caller.membership;
    const { data: rows } = await baseDataProvider.getList("singles", {
      ...params,
      pagination: { page: 1, perPage: 10_000 },
    });
    const grantedSingleIds = await getAcceptedGrantSingleIds(
      membership.account_id,
    );
    const visible = rows.filter((row: any) => {
      if (String(row.account_id) === String(membership.account_id)) {
        return membership.role !== "single"
          ? true
          : String(row.member_id) === String(membership.id);
      }
      return (
        membership.role !== "single" && grantedSingleIds.has(String(row.id))
      );
    });
    return pageRows(visible, params);
  };

  const getVisibleAccountRows = async (resource: string, params: any) => {
    const caller = await resolveCallerMembership();
    if (!caller?.membership) return { data: [] as any[], total: 0 };
    if (
      caller.membership.role === "single" &&
      (resource === "references" ||
        resource === "references_summary" ||
        resource === "reference_links" ||
        resource === "reference_links_summary")
    ) {
      return { data: [] as any[], total: 0 };
    }
    const accountId = caller.membership.account_id;
    const { data: rows } = await baseDataProvider.getList(resource, {
      ...params,
      pagination: { page: 1, perPage: 10_000 },
    });
    const visible = rows.filter((row: any) => {
      // Production account-scoped rows always carry account_id. FakeRest's
      // older demo fixtures may omit it, so only an explicit foreign account
      // is cross-account data; an absent value remains visible in the caller's
      // local fixture while preserving the RLS boundary for named accounts.
      const accountMatches =
        resource === "tasks" &&
        (row.account_id === null || row.account_id === undefined)
          ? true
          : String(row.account_id) === String(accountId);
      return (
        accountMatches && (resource !== "shadchanim" || row.archived_at == null)
      );
    });
    return pageRows(visible, params);
  };

  // `entity_files` is protected by account RLS in Postgres and the Files tab
  // is unavailable to the `single` role. Keep both the raw catalog and the
  // summary view on the same read boundary in FakeRest; custom lifecycle
  // methods intentionally use the base provider so they can inspect a row
  // before applying their own mutation checks.
  const getVisibleEntityFileRows = async (params: any) => {
    const caller = await resolveCallerMembership();
    if (!caller?.membership || caller.membership.role === "single") {
      return { data: [] as EntityFile[], total: 0 };
    }
    const { data: rows } = await baseDataProvider.getList<EntityFile>(
      "entity_files",
      {
        ...params,
        pagination: { page: 1, perPage: 10_000 },
      },
    );
    const visible = rows.filter(
      (row) => String(row.account_id) === String(caller.membership?.account_id),
    );
    return pageRows(visible, params);
  };

  const filterVisibleSingleOwnedRows = async <
    T extends {
      account_id: Identifier;
      single_id: Identifier;
      visible_to_manager: boolean;
    },
  >(
    rows: T[],
  ): Promise<T[]> => {
    const caller = await resolveCallerMembership();
    const membership = caller?.membership;
    if (!membership) return [];

    const { data: singles } = await baseDataProvider.getList("singles", {
      filter: {},
      pagination: { page: 1, perPage: 10_000 },
      sort: { field: "id", order: "ASC" },
    });
    const ownSingleIds = new Set(
      singles
        .filter(
          (single: any) =>
            String(single.account_id) === String(membership.account_id) &&
            String(single.member_id) === String(membership.id),
        )
        .map((single: any) => String(single.id)),
    );

    return rows.filter((row) => {
      if (String(row.account_id) !== String(membership.account_id)) {
        return false;
      }
      if (ownSingleIds.has(String(row.single_id))) return true;
      return (
        row.visible_to_manager === true &&
        (membership.role === "parent_admin" ||
          membership.role === "self_manager")
      );
    });
  };

  // Story 12.3 (AD-10 FakeRest mirror): emulates `public.context_members` —
  // the ACTIVE `account_members` of the caller's ACTIVE context, joined to
  // `members` on `user_id` (never `account_members.id`, which is re-minted
  // on an archive/re-add round-trip — the same reasoning the real view's
  // own comment carries). `id` on the returned rows is `members.id`, the
  // same identity key `tasks.member_id` holds.
  const resolveContextMembers = async (): Promise<ContextMember[]> => {
    const [{ data: accountMembers }, { data: members }, accountId, caller] =
      await Promise.all([
        baseDataProvider.getList<AccountMember>("account_members", {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        }),
        baseDataProvider.getList<Member>("members", {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        }),
        resolveCurrentAccountId(),
        resolveCallerMembership(),
      ]);
    const memberByUserId = new Map(members.map((m) => [m.user_id, m]));

    return accountMembers
      .filter(
        (am) =>
          am.status === "active" && String(am.account_id) === String(accountId),
      )
      .map((am): ContextMember | null => {
        const profile = am.user_id ? memberByUserId.get(am.user_id) : undefined;
        // No matching members row — cannot happen for seeded/created data
        // (every account_members write has a member with the same
        // user_id), but skipped defensively rather than surfacing a row
        // with no resolvable id (ContextMember.id must be members.id).
        if (!profile) return null;
        const fullName = `${profile.first_name} ${profile.last_name}`.trim();
        return {
          id: profile.id,
          account_id: am.account_id,
          user_id: am.user_id ?? "",
          role: am.role,
          full_name: fullName || null,
          is_self: caller?.userId != null && am.user_id === caller.userId,
        };
      })
      .filter((row): row is ContextMember => row != null)
      .sort((a, b) => Number(a.id) - Number(b.id));
  };

  // Mirrors `public.is_owning_membership_role()` (02_functions.sql). Kept as
  // a local one-line predicate rather than imported from
  // `providers/commons/roleAuthority.ts`, which this story does not own.
  const isOwningMembershipRole = (role: string): boolean =>
    role === "parent_admin" || role === "self_manager";

  // Emulate the interactions_summary view (Story 3.6, AD-10 FakeRest
  // mirror): resolve each row's author_name and can_moderate the same way
  // the Postgres view and the UPDATE policy's moderation clause do, so a
  // note's author byline and edit/delete controls render correctly in demo
  // mode too. can_moderate mirrors `kind not in ('note', 'single_input') or
  // (kind = 'note' and can_moderate_note(...))` — never can_moderate_note()
  // alone (review fix, 3-6), and never on the `single_input` branch at all
  // (Story 6.4 review fix: this mirror still had the pre-6.4 shape, `kind <>
  // 'note' or can_moderate_note(...)`, so `row.kind !== "note"` alone made
  // canModerate true for every `single_input` row regardless of caller —
  // the demo UI offered an edit/delete control that this same file's own
  // `update()` guard unconditionally refuses, throwing instead of the
  // control simply not rendering. The real `interactions_summary` view had
  // the identical drift, fixed the same way in 03_views.sql) — see the
  // `canModerate` computation below.
  //
  // On the note-kind branch, can_moderate for a null actor_member_id follows
  // the SQL exactly: false on the author branch (there is no membership row
  // to match), true only if the demo caller holds an owning role in their
  // active context. Every legacy, authorless demo row
  // (dataGenerator/references.ts) is therefore moderatable by owners only,
  // never by its nominal "author" — there is none to compare against. This
  // is a demo-only mirror of a real production gap acknowledged in Story
  // 3.6's "Review Fix Notes" (S5): the same NULL-author shape exists for
  // real notes written before 3.5's actor_member_id-stamping trigger
  // landed, and — unlike this demo generator's non-note rows — a real such
  // note IS kind = 'note', so it is frozen to owning-role members only
  // until someone with an owning role touches it.
  const enrichInteractions = async (rows: any[]): Promise<any[]> => {
    if (rows.length === 0) return [];
    const [{ data: accountMembers }, { data: members }, caller] =
      await Promise.all([
        baseDataProvider.getList<AccountMember>("account_members", {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        }),
        baseDataProvider.getList<Member>("members", {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        }),
        resolveCallerMembership(),
      ]);
    const membershipById = new Map(accountMembers.map((am) => [am.id, am]));
    const memberByUserId = new Map(members.map((m) => [m.user_id, m]));
    const callerOwnsCurrentContext =
      caller?.membership != null &&
      isOwningMembershipRole(caller.membership.role);

    return rows.map((row: any) => {
      const authorMembership =
        row.actor_member_id != null
          ? membershipById.get(row.actor_member_id)
          : undefined;

      // Mirrors `members`' own RLS: an author's name resolves only while
      // they hold an ACTIVE membership of THIS row's account — an author
      // who has since left the account yields `author_name: null`, never a
      // stale name.
      const authorIsActiveHere =
        authorMembership != null &&
        accountMembers.some(
          (am) =>
            am.status === "active" &&
            am.user_id === authorMembership.user_id &&
            String(am.account_id) === String(row.account_id),
        );
      const authorUserId = authorMembership?.user_id;
      const authorProfile =
        authorIsActiveHere && authorUserId != null
          ? memberByUserId.get(authorUserId)
          : undefined;
      const authorName = authorProfile
        ? `${authorProfile.first_name} ${authorProfile.last_name}`.trim()
        : "";

      // Mirrors can_moderate_note(): the caller wrote it (matched on
      // user_id, NEVER on actor_member_id — an archived-and-re-added author
      // keeps a different membership id for the same person), or the
      // caller holds an owning role in their currently active context.
      const isAuthor =
        authorMembership != null &&
        caller != null &&
        authorMembership.user_id === caller.userId;

      // Mirrors the UPDATE policy's moderation clause (05_policies.sql):
      // `kind not in ('note', 'single_input') or (kind = 'note' and
      // can_moderate_note(...))`. A row this enricher ever sees has already
      // passed the same account-scope visibility every other RLS-emulating
      // enricher here relies on, so for a kind that is neither `note` nor
      // `single_input` (call_logged, status_change, merge, link_created,
      // link_removed) the real policy lets ANY account member update it —
      // can_moderate must be `true` outright on that branch, not gated
      // behind isAuthor/callerOwnsCurrentContext. `single_input` reaches
      // neither branch (Story 6.4 AC 3: append-only for every role,
      // including its own author and a parent_admin) — can_moderate is
      // `false` there unconditionally, the one case this predicate is NOT
      // `row.kind !== "note"`.
      const canModerate =
        (row.kind !== "note" && row.kind !== "single_input") ||
        (row.kind === "note" && (isAuthor || callerOwnsCurrentContext));

      return {
        ...row,
        author_name: authorName || null,
        can_moderate: canModerate,
      };
    });
  };

  // Emulate the entity_files_summary view (Story 3.7, AD-10 FakeRest
  // mirror): resolve each row's uploaded_by_name the same user_id-keyed way
  // enrichInteractions resolves author_name above.
  const enrichEntityFiles = async (rows: any[]): Promise<any[]> => {
    if (rows.length === 0) return [];
    const [{ data: accountMembers }, { data: members }] = await Promise.all([
      baseDataProvider.getList<AccountMember>("account_members", {
        filter: {},
        pagination: { page: 1, perPage: 10_000 },
        sort: { field: "id", order: "ASC" },
      }),
      baseDataProvider.getList<Member>("members", {
        filter: {},
        pagination: { page: 1, perPage: 10_000 },
        sort: { field: "id", order: "ASC" },
      }),
    ]);
    const membershipById = new Map(accountMembers.map((am) => [am.id, am]));
    const memberByUserId = new Map(members.map((m) => [m.user_id, m]));

    return rows.map((row: any) => {
      const uploaderMembership =
        row.uploaded_by_member_id != null
          ? membershipById.get(row.uploaded_by_member_id)
          : undefined;
      const uploaderProfile =
        uploaderMembership?.user_id != null
          ? memberByUserId.get(uploaderMembership.user_id)
          : undefined;
      const uploadedByName = uploaderProfile
        ? `${uploaderProfile.first_name} ${uploaderProfile.last_name}`.trim()
        : "";

      return {
        ...row,
        uploaded_by_name: uploadedByName || null,
      };
    });
  };

  // Emulate the singles_summary view (E6 FakeRest mirror): add each single's
  // total suggestion count and "open" (still-in-triage) count by grouping the
  // in-memory shidduchim. Mirrors the SQL: open = new/look_into/not_sure.
  // Applied on the base "singles" resource because withSupabaseFilterAdapter
  // strips the "_summary" suffix before it reaches here (same reason the
  // shidduchim/references enrichers key off their base resource name).
  const OPEN_PIPELINE_STATES = new Set<PipelineState>([
    "new",
    "look_into",
    "not_sure",
  ]);
  const enrichSinglesSummary = async (rows: any[]) => {
    if (rows.length === 0) return rows;
    const { data: shidduchim } = await getVisibleShidduchim({
      filter: {},
      pagination: { page: 1, perPage: 10_000 },
      sort: { field: "id", order: "ASC" },
    });
    return rows.map((single: any) => {
      const forSingle = shidduchim.filter(
        (s: any) =>
          s.single_id === single.id &&
          String(s.account_id) === String(single.account_id),
      );
      return {
        ...single,
        total_shidduchim: forSingle.length,
        open_shidduchim: forSingle.filter((s: any) =>
          OPEN_PIPELINE_STATES.has(s.pipeline_state),
        ).length,
      };
    });
  };

  // Emulate the shadchan_stats view (E5 FakeRest mirror): per shadchan, count
  // suggestions attributed to it (shidduchim.shadchan_id), those that moved
  // past 'new', and those that reached 'yes'. Keyed on the shadchan's id so
  // getOne("shadchan_stats", { id }) resolves like the Postgres view.
  //
  // last_redt_date/nb_open_singles (Story 5.9, RULING 8) mirror the widened
  // view exactly: the latest redt_date among this shadchan's shidduchim
  // (null when there are none — no coalesce to a fabricated date), and the
  // count of DISTINCT singles among those shidduchim still in an open
  // pipeline state (reusing OPEN_PIPELINE_STATES, the same set
  // enrichSinglesSummary above uses, never a second "open" definition).
  const computeShadchanStats = async (shadchanim: any[]) => {
    if (shadchanim.length === 0) return shadchanim;
    const { data: shidduchim } = await getVisibleShidduchim({
      filter: {},
      pagination: { page: 1, perPage: 10_000 },
      sort: { field: "id", order: "ASC" },
    });
    return shadchanim.map((sh: any) => {
      const forShadchan = shidduchim.filter(
        (s: any) =>
          s.shadchan_id === sh.id &&
          String(s.account_id) === String(sh.account_id),
      );
      const openSingleIds = new Set(
        forShadchan
          .filter((s: any) => OPEN_PIPELINE_STATES.has(s.pipeline_state))
          .map((s: any) => s.single_id),
      );
      const lastRedtDate = forShadchan.reduce<string | null>(
        (latest: string | null, s: any) =>
          !latest || (s.redt_date && s.redt_date > latest)
            ? (s.redt_date ?? latest)
            : latest,
        null,
      );
      return {
        id: sh.id,
        account_id: sh.account_id,
        nb_suggestions: forShadchan.length,
        nb_progressed: forShadchan.filter(
          (s: any) => s.pipeline_state !== "new",
        ).length,
        nb_reached_yes: forShadchan.filter(
          (s: any) => s.pipeline_state === "yes",
        ).length,
        last_redt_date: lastRedtDate,
        nb_open_singles: openSingleIds.size,
      };
    });
  };

  // FakeRest mirror of refresh_shidduch_redt_summary(): recompute a shidduch's
  // redt_date (= latest), shadchan_id (= latest redt's shadchan), and
  // first_suggested_by/at (= earliest) from its redt history.
  const recomputeShidduchRedtSummary = async (shidduchId: Identifier) => {
    const { data: redts } = await baseDataProvider.getList("redts", {
      filter: { shidduchim_id: shidduchId },
      pagination: { page: 1, perPage: 10_000 },
      sort: { field: "id", order: "ASC" },
    });
    if (redts.length === 0) return;
    const byDate = [...redts].sort(
      (a: any, b: any) =>
        a.redt_date.localeCompare(b.redt_date) || Number(a.id) - Number(b.id),
    );
    const first = byDate[0];
    const last = byDate[byDate.length - 1];
    const { data: shidduch } = await baseDataProvider.getOne("shidduchim", {
      id: shidduchId,
    });
    await baseDataProvider.update("shidduchim", {
      id: shidduchId,
      data: {
        redt_date: last.redt_date,
        shadchan_id: last.shadchan_id ?? null,
        first_suggested_by: first.shadchan_id ?? null,
        first_suggested_at: `${first.redt_date}T00:00:00.000Z`,
      },
      previousData: shidduch,
    });
  };

  // The SOLE INSERT path into shidduchim (AD-4 invariant 1) — FakeRest mirror of
  // the create_shidduch RPC. Validates the initial state and resolves the
  // account from the single so account_id is always populated. Used by both
  // the createShidduch method and the create() override below.
  const createShidduchImpl = async (
    input: CreateShidduchInput,
  ): Promise<Shidduch> => {
    const caller = await requireCallerMembership();
    const initialState: PipelineState = input.initial_state ?? "new";
    if (!INITIAL_PIPELINE_STATES.includes(initialState)) {
      throw new Error(
        `invalid initial pipeline_state: ${initialState} (decision states are reachable only from look_into)`,
      );
    }
    const { data: single } = await baseDataProvider.getOne("singles", {
      id: input.single_id,
    });
    if (
      !single ||
      String(single.account_id) !== String(caller.membership.account_id)
    ) {
      throw new Error("single not found in the active account");
    }
    if (
      caller.membership.role === "single" &&
      String(single.member_id) !== String(caller.membership.id)
    ) {
      throw new Error("a single may only manage their own profile");
    }
    if (input.shadchan_id != null) {
      const { data: shadchan } = await baseDataProvider.getOne("shadchanim", {
        id: input.shadchan_id,
      });
      if (
        !shadchan ||
        String(shadchan.account_id) !== String(caller.membership.account_id) ||
        shadchan.archived_at != null
      ) {
        throw new Error("shadchan not found in the active account");
      }
    }
    assertNoKnownHalachicConflict(
      {
        gender: single.gender,
        kohen_status: single.kohen_status,
        marital_status: single.marital_status,
      },
      {
        gender: input.person_gender,
        kohen_status: input.kohen_status,
        marital_status: input.marital_status,
      },
    );
    const now = new Date().toISOString();
    const { data } = await baseDataProvider.create("shidduchim", {
      data: {
        account_id: caller.membership.account_id,
        single_id: input.single_id,
        shadchan_id: input.shadchan_id ?? null,
        suggested_by_name: input.suggested_by_name ?? null,
        suggested_by_phone: input.suggested_by_phone ?? null,
        name_en: input.name_en ?? null,
        name_he: input.name_he ?? null,
        father_en: input.father_en ?? null,
        father_he: input.father_he ?? null,
        mother_en: input.mother_en ?? null,
        mother_he: input.mother_he ?? null,
        dob: input.dob ?? null,
        background: input.background ?? null,
        marital_status: input.marital_status ?? null,
        person_gender: input.person_gender ?? null,
        kohen_status: input.kohen_status ?? "unknown",
        existing_children_note: input.existing_children_note ?? null,
        seminary_en: input.seminary_en ?? null,
        seminary_he: input.seminary_he ?? null,
        shul_en: input.shul_en ?? null,
        shul_he: input.shul_he ?? null,
        location_en: input.location_en ?? null,
        location_he: input.location_he ?? null,
        age: input.age ?? null,
        height: input.height ?? null,
        pipeline_state: initialState,
        first_suggested_by: input.shadchan_id ?? null,
        first_suggested_at: now,
        redt_date: input.redt_date ?? now.split("T")[0],
        close_reason: null,
        origin: input.origin ?? "manual",
        owner_member_id: null,
        visibility: input.visibility ?? "shared",
        index: 0,
        created_at: now,
      },
    });
    // Record the first redt event so the redt history starts at creation.
    await baseDataProvider.create("redts", {
      data: {
        account_id: caller.membership.account_id,
        shidduchim_id: (data as Shidduch).id,
        shadchan_id: input.shadchan_id ?? null,
        redt_date: input.redt_date ?? now.split("T")[0],
        note: null,
        created_at: now,
      },
    });
    // Record the headline seminary/yeshiva as the first school (kind by gender).
    if (input.seminary_en || input.seminary_he) {
      await baseDataProvider.create("shidduch_education", {
        data: {
          account_id: caller.membership.account_id,
          shidduchim_id: (data as Shidduch).id,
          kind: single?.gender === "male" ? "seminary" : "yeshiva",
          name_en: input.seminary_en ?? null,
          name_he: input.seminary_he ?? null,
          start_year: null,
          end_year: null,
          created_at: now,
        },
      });
    }
    return data as Shidduch;
  };

  const assertCanEditShidduch = async (
    current: any,
    next: any,
  ): Promise<void> => {
    const caller = await requireCallerMembership();
    const sameAccount =
      String(current.account_id) === String(caller.membership.account_id);
    let allowed = false;

    if (sameAccount) {
      if (caller.membership.role === "single") {
        const { data: single } = await baseDataProvider.getOne("singles", {
          id: current.single_id,
        });
        allowed =
          String(single?.member_id) === String(caller.membership.id) &&
          String(single?.account_id) === String(caller.membership.account_id);
      } else {
        allowed = true;
      }
    } else if (caller.membership.role !== "single") {
      const { data: grants } = await baseDataProvider.getList<ChildGrant>(
        "child_grants",
        {
          filter: {
            target_single_id: current.single_id,
            grantee_account_id: caller.membership.account_id,
            status: "accepted",
            access_level: "edit",
          },
          pagination: { page: 1, perPage: 100 },
          sort: { field: "id", order: "ASC" },
        },
      );
      allowed = grants.some(
        (grant) =>
          String(grant.proposer_account_id) === String(current.account_id),
      );
    }

    if (!allowed) {
      throw new Error("You do not have permission to edit this suggestion");
    }
    if (
      (next.account_id !== undefined &&
        String(next.account_id) !== String(current.account_id)) ||
      (next.single_id !== undefined &&
        String(next.single_id) !== String(current.single_id))
    ) {
      throw new Error(
        "A suggestion cannot be moved between accounts or singles",
      );
    }

    const { data: single } = await baseDataProvider.getOne("singles", {
      id: current.single_id,
    });
    if (!single) throw new Error("single not found for this suggestion");
    for (const field of ["shadchan_id", "first_suggested_by"] as const) {
      const shadchanId = next[field];
      if (shadchanId == null) continue;
      const { data: shadchan } = await baseDataProvider.getOne("shadchanim", {
        id: shadchanId,
      });
      if (
        !shadchan ||
        String(shadchan.account_id) !== String(current.account_id) ||
        shadchan.archived_at != null
      ) {
        throw new Error(`${field} must belong to the current account`);
      }
    }
    assertNoKnownHalachicConflict(
      {
        gender: single.gender,
        kohen_status: single.kohen_status,
        marital_status: single.marital_status,
      },
      {
        gender: next.person_gender,
        kohen_status: next.kohen_status,
        marital_status: next.marital_status,
      },
    );
  };

  const assertCanEditSingle = async (
    current: any,
    next: any,
  ): Promise<void> => {
    const caller = await requireCallerMembership();
    const sameAccount =
      String(current.account_id) === String(caller.membership.account_id);
    if (!sameAccount) throw new Error("single not found in the active account");
    if (
      caller.membership.role === "single" &&
      String(current.member_id) !== String(caller.membership.id)
    ) {
      throw new Error("a single may only manage their own profile");
    }
    if (
      next.account_id !== undefined &&
      String(next.account_id) !== String(current.account_id)
    ) {
      throw new Error("a single cannot be moved between accounts");
    }

    const changedEligibilityFact = [
      "gender",
      "kohen_status",
      "marital_status",
    ].some(
      (field) => next[field] !== undefined && next[field] !== current[field],
    );
    if (!changedEligibilityFact) return;

    const { data: linked } = await baseDataProvider.getList("shidduchim", {
      filter: { single_id: current.id },
      pagination: { page: 1, perPage: 10_000 },
      sort: { field: "id", order: "ASC" },
    });
    const target = { ...current, ...next };
    for (const shidduch of linked) {
      assertNoKnownHalachicConflict(target, shidduch);
    }
  };

  const drainInboxAttachmentPurge = async (): Promise<InboxDeleteResult> => {
    const caller = await requireCallerMembership();
    if (caller.membership.role === "single") {
      throw new Error("Inbox attachment purge is not available to this role");
    }
    const accountId = caller.membership.account_id;
    const allItems: InboxItem[] = [];
    for (let page = 1; ; page += 1) {
      const { data } = await baseDataProvider.getList<InboxItem>(
        "inbox_items",
        {
          filter: {},
          pagination: { page, perPage: 1_000 },
          sort: { field: "id", order: "ASC" },
        },
      );
      allItems.push(...data);
      if (data.length < 1_000) break;
    }

    const referencedPaths = new Set(
      allItems
        .filter((item) => String(item.account_id) === String(accountId))
        .flatMap(
          (item) =>
            item.attachments?.flatMap((attachment) =>
              typeof attachment.path === "string" ? [attachment.path] : [],
            ) ?? [],
        ),
    );
    const acknowledgedKeys: string[] = [];
    for (const [key, row] of inboxAttachmentPurge) {
      if (String(row.account_id) !== String(accountId)) continue;
      if (referencedPaths.has(row.storage_path)) {
        inboxAttachmentPurge.delete(key);
        continue;
      }
      if (!isInboxAttachmentPurgePath(row.storage_path, accountId)) continue;
      const src = inboxAttachmentBlobUrls.get(row.storage_path);
      if (src?.startsWith("blob:")) URL.revokeObjectURL(src);
      inboxAttachmentBlobUrls.delete(row.storage_path);
      acknowledgedKeys.push(key);
    }
    for (const key of acknowledgedKeys) inboxAttachmentPurge.delete(key);
    return {
      purgePending: [...inboxAttachmentPurge.values()].some(
        (row) => String(row.account_id) === String(accountId),
      ),
    };
  };

  const drainShidduchStoragePurge =
    async (): Promise<ShidduchStoragePurgeResult> => {
      const caller = await requireCallerMembership();
      if (caller.membership.role === "single") {
        throw new Error("Shidduch storage purge is not available to this role");
      }
      const accountId = caller.membership.account_id;
      const pending = [...shidduchStoragePurge.entries()].filter(
        ([, row]) =>
          String(row.account_id) === String(accountId) &&
          row.not_before <= Date.now(),
      );
      const acknowledged: string[] = [];
      for (const [key, row] of pending) {
        const blobMap =
          row.bucket === "documents"
            ? row.storage_path.includes("/photos/")
              ? resumePhotoBlobUrls
              : resumeFileBlobUrls
            : row.bucket === "entity-files"
              ? entityFileBlobUrls
              : inboxAttachmentBlobUrls;
        const paths =
          row.kind === "prefix"
            ? [...blobMap.keys()].filter((path) =>
                path.startsWith(row.storage_path),
              )
            : [row.storage_path];
        for (const path of paths) {
          const src = blobMap.get(path);
          if (src?.startsWith("blob:")) URL.revokeObjectURL(src);
          blobMap.delete(path);
        }
        if (row.kind === "prefix" && row.sweeps_remaining > 0) {
          row.sweeps_remaining -= 1;
          row.not_before = Date.now() + 24 * 60 * 60 * 1000;
          continue;
        }
        acknowledged.push(key);
      }
      for (const key of acknowledged) shidduchStoragePurge.delete(key);
      return {
        purgePending: [...shidduchStoragePurge.values()].some(
          (row) => String(row.account_id) === String(accountId),
        ),
      };
    };

  // Keep the in-memory conditional update atomic even when the base FakeRest
  // provider has an artificial latency. Without this queue, two callers could
  // both finish their GET before either PATCH, which would not mirror the
  // database CAS contract used by the live provider.
  let inboxResolutionQueue: Promise<void> = Promise.resolve();

  const dataProviderWithCustomMethod: CrmDataProvider = {
    ...baseDataProvider,
    updateInboxItemResolution(
      params: InboxResolutionUpdateParams,
    ): Promise<InboxItem | null> {
      const operation = inboxResolutionQueue.then(async () => {
        const { data: current } = await baseDataProvider.getOne<InboxItem>(
          "inbox_items",
          { id: params.id },
        );
        if (!current || current.status !== params.status) return null;
        if (
          params.expectedResolutionAttemptId !== undefined &&
          current.resolution_attempt_id !== params.expectedResolutionAttemptId
        ) {
          return null;
        }
        const lockAcquiredAt = (
          current.resolution_input as { lock_acquired_at?: unknown } | null
        )?.lock_acquired_at;
        if (
          params.expectedLockAcquiredAt !== undefined &&
          lockAcquiredAt !== params.expectedLockAcquiredAt
        ) {
          return null;
        }
        if (params.expectedLockAcquiredAtIsNull && lockAcquiredAt != null) {
          return null;
        }
        if (
          params.staleBefore !== undefined &&
          (typeof lockAcquiredAt !== "string" ||
            lockAcquiredAt >= params.staleBefore)
        ) {
          return null;
        }
        const { data } = await baseDataProvider.update<InboxItem>(
          "inbox_items",
          {
            id: params.id,
            data: params.data,
            previousData: current,
          },
        );
        return data ?? null;
      });
      inboxResolutionQueue = operation.then(
        () => undefined,
        () => undefined,
      );
      return operation;
    },
    async getList(resource: string, params: any) {
      if (resource === "inbox_items" && params.meta?.resumeInboxPicker) {
        const result = await baseDataProvider.getList<InboxItem>(
          resource,
          params,
        );
        return {
          ...result,
          data: result.data.map(toResumeInboxPickerItem),
        } as GetListResult<any>;
      }
      if (resource === "single_notes" || resource === "single_preferences") {
        const page = params.pagination?.page ?? 1;
        const perPage = params.pagination?.perPage ?? 25;
        const { data } = await baseDataProvider.getList(resource, {
          ...params,
          pagination: { page: 1, perPage: 10_000 },
        });
        const visible = await filterVisibleSingleOwnedRows(data);
        const start = (page - 1) * perPage;
        return {
          data: visible.slice(start, start + perPage),
          total: visible.length,
        };
      }
      if (resource === "shidduchim" || resource === "shidduchim_summary") {
        const { data, total } = await getVisibleShidduchim(params);
        const enriched = await enrichShidduchim(data);
        const query = params.filter?.q;
        if (typeof query === "string" && query.trim() !== "") {
          return pageRows(
            enriched.filter((row: any) => matchesShidduchSearch(row, query)),
            params,
          );
        }
        return { data: enriched, total };
      }
      // Emulate the references_summary / reference_links_summary views
      // (AD-10 FakeRest mirror) the same way shidduchim_summary is emulated
      // above: fetch the raw rows, then join in the computed fields.
      if (resource === "references" || resource === "references_summary") {
        const { data, total } = await getVisibleAccountRows(
          "references",
          params,
        );
        return { data: await enrichReferences(baseDataProvider, data), total };
      }
      if (
        resource === "reference_links" ||
        resource === "reference_links_summary"
      ) {
        const archiveFilter = params.filter?.["shidduch_archived_at@is"];
        const baseParams =
          archiveFilter === undefined
            ? params
            : {
                ...params,
                filter: Object.fromEntries(
                  Object.entries(params.filter ?? {}).filter(
                    ([key]) => key !== "shidduch_archived_at@is",
                  ),
                ),
              };
        const { data, total } = await getVisibleAccountRows(
          "reference_links",
          baseParams,
        );
        const enriched = await enrichReferenceLinks(baseDataProvider, data);
        const visible =
          archiveFilter === null
            ? enriched.filter((row) => row.shidduch_archived_at == null)
            : enriched;
        return {
          data: visible,
          total: archiveFilter === null ? visible.length : total,
        };
      }
      // Per-single pipeline counts (E6) — the singles roster reads the
      // singles_summary view, which the adapter has already collapsed to
      // "singles" here (see enrichSinglesSummary).
      if (resource === "singles") {
        const { data, total } = await getVisibleSingles(params);
        return { data: await enrichSinglesSummary(data), total };
      }
      if (resource === "shadchanim") {
        return getVisibleAccountRows("shadchanim", params);
      }
      // Mirror production task visibility (account scope/RLS) for reminders.
      if (resource === "tasks") {
        return getVisibleAccountRows("tasks", params);
      }
      if (resource === "outbound_share_history") {
        const caller = await resolveCallerMembership();
        if (
          caller?.membership?.role !== "parent_admin" &&
          caller?.membership?.role !== "self_manager"
        ) {
          return { data: [], total: 0 };
        }
        return getVisibleAccountRows(resource, params);
      }
      // Per-shadchan productivity counts (E5). "shadchan_stats" does not end in
      // "_summary", so the adapter leaves it intact and it arrives here as-is.
      if (resource === "shadchan_stats") {
        const { data, total } = await getVisibleAccountRows(
          "shadchanim",
          params,
        );
        return { data: await computeShadchanStats(data), total };
      }
      // Emulate the interactions_summary view (Story 3.6 AD-10 FakeRest
      // mirror) the same way references_summary is emulated above.
      if (resource === "interactions" || resource === "interactions_summary") {
        const { data: rows } = await baseDataProvider.getList("interactions", {
          ...params,
          filter: params.filter ?? {},
          pagination: { page: 1, perPage: 10_000 },
        });
        const caller = await resolveCallerMembership();
        if (!caller?.membership) return { data: [], total: 0 };
        const accountRows = rows.filter(
          (row: any) =>
            String(row.account_id) === String(caller.membership?.account_id),
        );
        const visible =
          caller.membership.role === "single"
            ? accountRows.filter(
                (row: any) =>
                  row.kind === "single_input" &&
                  String(row.actor_member_id) === String(caller.membership?.id),
              )
            : accountRows;
        const page = params.pagination?.page ?? 1;
        const perPage = params.pagination?.perPage ?? 25;
        const start = (page - 1) * perPage;
        return {
          data: await enrichInteractions(visible.slice(start, start + perPage)),
          total: visible.length,
        };
      }
      // Emulate entity_files_summary (Story 3.7 AD-10 FakeRest mirror) the
      // same way interactions_summary is emulated above.
      if (resource === "entity_files" || resource === "entity_files_summary") {
        const { data } = await getVisibleEntityFileRows(params);
        const visible =
          resource === "entity_files_summary"
            ? data.filter((row: EntityFile) => row.deleted_at == null)
            : data;
        return {
          data: await enrichEntityFiles(visible),
          total: visible.length,
        };
      }
      // Story 12.3 (Task 2): "context_members" does NOT end in "_summary" —
      // the adapter's suffix strip would otherwise collapse
      // "context_members_summary" onto the raw "account_members" table
      // (the same reasoning "shadchan_stats" above documents). It is
      // computed, not stored, so there is no `db.context_members` table.
      if (resource === "context_members") {
        const rows = await resolveContextMembers();
        return { data: rows, total: rows.length };
      }
      // Emulate the analytics_events_summary view (Story 15.2, AD-10 FakeRest mirror)
      if (
        resource === "analytics_events" ||
        resource === "analytics_events_summary"
      ) {
        const summary = await getAnalyticsSummaryImpl(
          baseDataProvider,
          activeAccountId as number,
        );
        return { data: [summary], total: 1 };
      }
      return baseDataProvider.getList(resource, params);
    },
    async getMany(resource: string, params: any) {
      if (resource === "single_notes" || resource === "single_preferences") {
        const { data } = await baseDataProvider.getMany(resource, params);
        return { data: await filterVisibleSingleOwnedRows(data) } as any;
      }
      if (resource === "shidduchim" || resource === "shidduchim_summary") {
        const { data: rows } = await getVisibleShidduchim({
          filter: params.meta?.shidduchActiveOnly
            ? { "archived_at@is": null }
            : {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        });
        const wantedIds = new Set(
          (params.ids ?? []).map((id: Identifier) => String(id)),
        );
        return {
          data: rows.filter((row: any) => wantedIds.has(String(row.id))),
        };
      }
      if (resource === "singles") {
        const { data: rows } = await getVisibleSingles({
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        });
        const wantedIds = new Set(
          (params.ids ?? []).map((id: Identifier) => String(id)),
        );
        return {
          data: rows.filter((row: any) => wantedIds.has(String(row.id))),
        };
      }
      if (
        resource === "shadchanim" ||
        resource === "references" ||
        resource === "reference_links"
      ) {
        const { data: rows } = await getVisibleAccountRows(resource, {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        });
        const wantedIds = new Set(
          (params.ids ?? []).map((id: Identifier) => String(id)),
        );
        return {
          data: rows.filter((row: any) => wantedIds.has(String(row.id))),
        };
      }
      // Story 12.3 (Task 6): `useGetList`'s own cache warm-up can issue a
      // `getMany` for a resource it already holds a `getList` result for —
      // "context_members" has no `db` table for the default `getMany` to
      // read, so it needs the same emulation as getList above.
      if (resource === "context_members") {
        const rows = await resolveContextMembers();
        const wantedIds = new Set(
          (params.ids ?? []).map((id: Identifier) => String(id)),
        );
        return {
          data: rows.filter((row) => wantedIds.has(String(row.id))),
        } as any;
      }
      return baseDataProvider.getMany(resource, params);
    },
    async getOne(resource: string, params: any) {
      if (resource === "single_notes" || resource === "single_preferences") {
        const { data } = await baseDataProvider.getOne(resource, params);
        const [visible] = await filterVisibleSingleOwnedRows([data]);
        if (!visible) throw new Error(`${resource} record not found`);
        return { data: visible } as any;
      }
      if (resource === "shidduchim" || resource === "shidduchim_summary") {
        const { data: rows } = await getVisibleShidduchim({
          filter: { id: params.id },
          pagination: { page: 1, perPage: 1 },
          sort: { field: "id", order: "ASC" },
        });
        const row = rows[0];
        if (!row) throw new Error("shidduch record not found");
        const [enriched] = await enrichShidduchim([row]);
        return { data: enriched };
      }
      if (resource === "references" || resource === "references_summary") {
        const { data: rows } = await getVisibleAccountRows("references", {
          filter: { id: params.id },
          pagination: { page: 1, perPage: 1 },
          sort: { field: "id", order: "ASC" },
        });
        const row = rows[0];
        if (!row) throw new Error("references record not found");
        const [enriched] = await enrichReferences(baseDataProvider, [row]);
        return { data: enriched };
      }
      if (
        resource === "reference_links" ||
        resource === "reference_links_summary"
      ) {
        const { data: rows } = await getVisibleAccountRows("reference_links", {
          filter: { id: params.id },
          pagination: { page: 1, perPage: 1 },
          sort: { field: "id", order: "ASC" },
        });
        const row = rows[0];
        if (!row) throw new Error("reference link record not found");
        const [enriched] = await enrichReferenceLinks(baseDataProvider, [row]);
        return { data: enriched };
      }
      if (resource === "shadchanim") {
        const { data: rows } = await getVisibleAccountRows("shadchanim", {
          filter: { id: params.id },
          pagination: { page: 1, perPage: 1 },
          sort: { field: "id", order: "ASC" },
        });
        const row = rows[0];
        if (!row) throw new Error("shadchan record not found");
        return { data: row };
      }
      if (resource === "shadchan_stats") {
        const { data: rows } = await getVisibleAccountRows("shadchanim", {
          filter: { id: params.id },
          pagination: { page: 1, perPage: 1 },
          sort: { field: "id", order: "ASC" },
        });
        const row = rows[0];
        if (!row) throw new Error("shadchan record not found");
        const [stats] = await computeShadchanStats([row]);
        return { data: stats };
      }
      if (resource === "interactions" || resource === "interactions_summary") {
        const { data } = await baseDataProvider.getOne("interactions", params);
        const [enriched] = await enrichInteractions([data]);
        return { data: enriched };
      }
      if (resource === "entity_files" || resource === "entity_files_summary") {
        const { data: rows } = await getVisibleEntityFileRows({
          filter: { id: params.id },
          pagination: { page: 1, perPage: 1 },
          sort: { field: "id", order: "ASC" },
        });
        const data = rows[0];
        if (
          !data ||
          (resource === "entity_files_summary" && data.deleted_at != null)
        ) {
          throw new Error("Entity file not found");
        }
        const [enriched] = await enrichEntityFiles([data]);
        return { data: enriched };
      }
      return baseDataProvider.getOne(resource, params);
    },
    // Generic RPC handler for FakeRest — mirrors the Supabase provider's
    // ability to call Postgres functions via rpc().
    async rpc(fnName: string, args: Record<string, unknown>) {
      if (fnName === "shidduch_diligence_progress") {
        const shidduchimId = args.p_shidduchim_id as number;
        return computeDiligenceProgress(baseDataProvider, shidduchimId);
      }
      if (fnName === "demo_delivery_history") {
        // Match the server RPC's active-run/simulated-only contract. FakeRest
        // has no worker queue, so these are local receipts, never dispatches.
        if (!fakeDemo) return [];
        const messageEvents = (db.message_notifications ?? [])
          .filter((row) => row.simulated)
          .map((row) => ({
            event_type: "message" as const,
            status: row.status,
            simulated: true,
            occurred_at: row.sent_at ?? row.created_at,
            resource: "message",
          }));
        const reminderEvents = (db.task_notifications ?? [])
          .filter((row) => row.simulated)
          .map((row) => ({
            event_type: "reminder" as const,
            status: row.status,
            simulated: true,
            occurred_at: row.sent_at ?? row.created_at,
            resource: "task",
          }));
        const shareEvents = (db.share_access_log ?? [])
          .filter((row) => row.simulated === true)
          .map((row) => ({
            event_type: "share" as const,
            status: "accessed",
            simulated: true,
            occurred_at: row.accessed_at,
            resource: row.resource,
          }));
        return [...messageEvents, ...reminderEvents, ...shareEvents].sort(
          (a, b) => String(b.occurred_at).localeCompare(String(a.occurred_at)),
        );
      }
      throw new Error(`FakeRest RPC not implemented: ${fnName}`);
    },
    async create(resource: string, params: any) {
      if (resource === "shidduchim") {
        return { data: await createShidduchImpl(params.data ?? {}) } as any;
      }
      if (resource === "interactions") {
        assertValidInteraction(params.data ?? {});
        // Server-set, unconditionally overwritten — mirrors
        // set_interaction_actor_member_id() (Story 3.5): a client can never
        // attribute a row to another member, including by omission.
        const caller = await resolveCallerMembership();
        // Story 6.4 (AC 1/AC 7): mirrors "Single adds input on a visible
        // suggestion" (05_policies.sql) — only a single-role session may
        // create a `single_input` row. The policy's own visibility join
        // (own single, shared, single-visible pipeline state) is real RLS
        // enforced only at the database; this FakeRest mirror stops at the
        // role check, the narrow parity Task 4 asks for.
        if (
          params.data?.kind === "single_input" &&
          caller?.membership?.role !== "single"
        ) {
          throw new Error(
            "only a single may add their own input on a suggestion",
          );
        }
        return baseDataProvider.create(resource, {
          ...params,
          data: {
            ...params.data,
            actor_member_id: caller?.membership?.id ?? null,
          },
        });
      }
      if (resource === "outbound_share_history") {
        const caller = await resolveCallerMembership();
        const membership = caller?.membership;
        if (
          !membership ||
          (membership.role !== "parent_admin" &&
            membership.role !== "self_manager")
        ) {
          throw new Error("only a manager may record an outbound share");
        }
        const { data: singles } = await baseDataProvider.getList("singles", {
          filter: { id: params.data?.single_id },
          pagination: { page: 1, perPage: 1 },
        });
        const targetSingle = singles[0] as any;
        if (
          !targetSingle ||
          String(targetSingle.account_id) !== String(membership.account_id) ||
          (membership.role === "self_manager" &&
            String(targetSingle.member_id) !== String(membership.id))
        ) {
          throw new Error("manager may only record an owned single handoff");
        }
        const { data: shadchanim } = await baseDataProvider.getList(
          "shadchanim",
          {
            filter: {
              id: params.data?.shadchan_id,
              "archived_at@is": null,
            },
            pagination: { page: 1, perPage: 1 },
          },
        );
        const targetShadchan = shadchanim[0] as any;
        if (
          !targetShadchan ||
          String(targetShadchan.account_id) !== String(membership.account_id) ||
          targetShadchan.archived_at != null
        ) {
          throw new Error("outbound share recipient is outside the account");
        }
        return baseDataProvider.create(resource, {
          ...params,
          data: {
            ...params.data,
            account_id: membership.account_id,
            actor_member_id: membership.id,
            created_at: new Date().toISOString(),
          },
        });
      }
      // Story 7.1 (AC-4, AC-8): the ThreadPanel composer's own
      // dataProvider.create("messages", { thread_id, body }) call needs the
      // same server-stamped account_id/connection_id/sender_member_id
      // set_message_defaults() copies from the parent thread, and the same
      // participant gate the real INSERT policy enforces — see
      // ./internal/threads.ts's createMessage(). Cast to `any`: this
      // override's return type is a per-resource union DataProvider's own
      // generic `create<RecordType>` signature cannot express, exactly like
      // `params: any` above.
      if (resource === "messages") {
        const message = await createMessage(
          baseDataProvider,
          getIdentity,
          () => activeAccountId,
          params.data ?? {},
        );
        return { data: message } as any;
      }
      // Story 7.1 (AC-2, AC-8): defense-in-depth parity for a direct
      // dataProvider.create("thread_participants", …) — no built UI calls
      // this today (create_thread() seeds every participant this story's
      // SPA needs), but the real INSERT policy exists for exactly this case
      // (Dev Notes, "Why the INSERT policy still matters") and this mirror
      // matches it.
      if (resource === "thread_participants") {
        const participant = await createThreadParticipant(
          baseDataProvider,
          getIdentity,
          () => activeAccountId,
          params.data ?? {},
        );
        return { data: participant } as any;
      }
      // Review fix (F3): mirrors the amended "Single listings insert"
      // policy's added lock check (Story 9.3, AC-2) — a plain re-INSERT
      // for a single who withdrew and has not consented again must be
      // refused here too, or `make start-demo` never exercises the
      // "must consent again" branch of `PublishSingleListingSection.tsx`
      // at all (Task 6's "emulate the lock explicitly" covered the delete
      // trigger and the consent RPC, but not this insert-side check).
      // Runs BEFORE the account_id-stamping block below, against whichever
      // account_id will actually end up on the row (the caller's own, if
      // already set — never the case in practice, since `useListingUpsert`
      // deliberately omits it — otherwise the one `resolveCurrentAccountId()`
      // is about to stamp).
      if (
        resource === "listings" &&
        params.data?.listing_type === "single" &&
        params.data?.single_id != null
      ) {
        await assertListingInsertNotLocked(
          baseDataProvider,
          params.data.single_id,
          params.data.account_id ?? (await resolveCurrentAccountId()),
        );
      }
      // Story 9.1: mirrors set_account_id_default() (02_functions.sql) —
      // PublishShadchanListingSection.tsx never sends account_id itself
      // (same "the client never has to trust a client-sent account_id"
      // posture as medical_notes/shidduchim_external_links above), so
      // FakeRest has to stamp it the same way the real BEFORE INSERT
      // trigger does, or every listing this demo creates would come back
      // with no account_id at all and the panel's own
      // `getList("listings", { filter: { account_id } })` re-read would
      // never find it.
      if (resource === "listings" && params.data?.account_id == null) {
        return baseDataProvider.create(resource, {
          ...params,
          data: {
            ...params.data,
            account_id: await resolveCurrentAccountId(),
          },
        });
      }
      // Story 9.5 (AC-2) — see ./internal/shareLinks.ts's own doc comment.
      if (resource === "share_links") {
        return baseDataProvider.create(resource, {
          ...params,
          data: await stampShareLinkDefaults(
            baseDataProvider,
            getIdentity,
            () => activeAccountId,
            params.data ?? {},
          ),
        });
      }
      if (resource === "entity_files") {
        const data = params.data ?? {};
        const accountId = data.account_id ?? (await resolveCurrentAccountId());
        if (data.target_type === "single") {
          const { membership } = await requireEntityFileMutationMembership();
          if (String(accountId) !== String(membership.account_id)) {
            throw new Error("entity file account context mismatch");
          }
          await assertSingleTarget(baseDataProvider, data.target_id, accountId);
          if (data.slot !== "paper_1" && data.slot !== "paper_2") {
            throw new Error("Choose an available paper slot before uploading.");
          }
          const sizeBytes = Number(data.size_bytes);
          const validationError = validateChildDocument({
            name: String(data.file_name ?? ""),
            size: sizeBytes,
            type: String(data.mime_type ?? ""),
          } as File);
          if (validationError) throw new Error(validationError);
          const { data: existing } = await baseDataProvider.getList<EntityFile>(
            "entity_files",
            {
              filter: {
                account_id: accountId,
                target_type: "single",
                target_id: data.target_id,
              },
              pagination: { page: 1, perPage: 100 },
              sort: { field: "id", order: "ASC" },
            },
          );
          const now = Date.now();
          const active = existing.filter(
            (candidate) =>
              candidate.deleted_at == null ||
              (candidate.delete_undo_until != null &&
                new Date(candidate.delete_undo_until).getTime() >= now),
          );
          if (
            active.filter((candidate) => candidate.slot != null).length >=
            MAX_CHILD_PAPERS
          ) {
            throw new Error("You can store up to 2 papers.");
          }
          if (active.some((candidate) => candidate.slot === data.slot)) {
            throw new Error("That paper slot is already in use.");
          }
        }
        return baseDataProvider.create(resource, {
          ...params,
          data: { ...data, account_id: accountId },
        });
      }
      return baseDataProvider.create(resource, params);
    },
    async update(resource: string, params: any) {
      if (resource === "accounts") {
        const caller = await requireCallerMembership();
        const { data: current } = await baseDataProvider.getOne("accounts", {
          id: params.id,
        });
        if (
          !current ||
          caller.membership.role === "single" ||
          String(current.id) !== String(caller.membership.account_id)
        ) {
          throw new Error("You do not have permission to update this account");
        }
        return baseDataProvider.update(resource, {
          ...params,
          previousData: current,
        });
      }
      if (resource === "shidduchim") {
        const { data: current } = await baseDataProvider.getOne("shidduchim", {
          id: params.id,
        });
        const next = { ...current, ...(params.data ?? {}) };
        await assertCanEditShidduch(current, next);
        return baseDataProvider.update(resource, {
          ...params,
          previousData: current,
        });
      }
      if (resource === "singles") {
        const { data: current } = await baseDataProvider.getOne("singles", {
          id: params.id,
        });
        const next = { ...current, ...(params.data ?? {}) };
        await assertCanEditSingle(current, next);
        return baseDataProvider.update(resource, {
          ...params,
          previousData: current,
        });
      }
      if (resource === "interactions") {
        const previous = params.previousData ?? {};
        // Story 6.4 (AC 3): a `single_input` row is append-only for every
        // role, including its own author and a `parent_admin` — mirrors the
        // real UPDATE policy's `kind not in ('note', 'single_input') or
        // (kind = 'note' and can_moderate_note(...))` clause, which never
        // admits `single_input` on either branch. Checked on the STORED
        // kind (previousData), never `params.data.kind` — kind is also not
        // client-writable in Postgres (06_grants.sql's column grant is
        // `body, metadata, deleted_at` only), so a payload can never change
        // a row INTO or OUT of this kind at update time either way.
        if (previous.kind === "single_input") {
          throw new Error(
            "a single's input is append-only and cannot be edited after submission",
          );
        }
        // The structural columns are not client-writable in Postgres
        // (column-level UPDATE is revoked), so they are not writable here.
        const structural = [
          "scope",
          "reference_link_id",
          "target_type",
          "target_id",
          "account_id",
        ] as const;
        for (const column of structural) {
          if (
            params.data?.[column] !== undefined &&
            params.data[column] !== previous[column]
          ) {
            throw new Error(
              `interactions.${column} cannot be changed after the fact`,
            );
          }
        }
      }
      if (resource === "entity_files") {
        const { data: current } = await baseDataProvider.getOne<EntityFile>(
          "entity_files",
          { id: params.id },
        );
        const next = { ...current, ...(params.data ?? {}) } as EntityFile;
        if (current.target_type === "single" || next.target_type === "single") {
          const { membership } = await requireEntityFileMutationMembership();
          if (
            String(current.account_id) !== String(membership.account_id) ||
            String(next.account_id) !== String(membership.account_id)
          ) {
            throw new Error("entity file account context mismatch");
          }
        }
        const touchesTargetGuard = [
          "account_id",
          "target_type",
          "target_id",
          "storage_path",
          "file_name",
          "mime_type",
          "size_bytes",
          "slot",
        ].some((field) => params.data?.[field] !== undefined);
        const legacyUnslottedUpdate =
          current.target_type === "single" &&
          current.slot == null &&
          next.target_type === "single" &&
          next.slot == null &&
          String(next.account_id) === String(current.account_id) &&
          String(next.target_id) === String(current.target_id) &&
          next.storage_path === current.storage_path;
        if (
          touchesTargetGuard &&
          next.target_type === "single" &&
          !legacyUnslottedUpdate
        ) {
          if (next.slot !== "paper_1" && next.slot !== "paper_2") {
            throw new Error("Choose an available paper slot before uploading.");
          }
          const validationError = validateChildDocument({
            name: String(next.file_name ?? ""),
            size: Number(next.size_bytes),
            type: String(next.mime_type ?? ""),
          } as File);
          if (validationError) throw new Error(validationError);
          const { data: existing } = await baseDataProvider.getList<EntityFile>(
            "entity_files",
            {
              filter: {
                account_id: next.account_id,
                target_type: "single",
                target_id: next.target_id,
              },
              pagination: { page: 1, perPage: 100 },
              sort: { field: "id", order: "ASC" },
            },
          );
          const now = Date.now();
          const active = existing.filter(
            (candidate) =>
              String(candidate.id) !== String(params.id) &&
              (candidate.deleted_at == null ||
                (candidate.delete_undo_until != null &&
                  new Date(candidate.delete_undo_until).getTime() >= now)),
          );
          if (
            active.filter((candidate) => candidate.slot != null).length >=
            MAX_CHILD_PAPERS
          ) {
            throw new Error("You can store up to 2 papers.");
          }
          if (active.some((candidate) => candidate.slot === next.slot)) {
            throw new Error("That paper slot is already in use.");
          }
        }
        return baseDataProvider.update(resource, {
          ...params,
          previousData: current,
        });
      }
      return baseDataProvider.update(resource, params);
    },
    async updateMany(resource: string, params: any) {
      if (resource === "shidduchim" || resource === "singles") {
        throw new Error("bulk updates are not supported for this resource");
      }
      return baseDataProvider.updateMany(resource, params);
    },
    async delete(resource: string, params: any) {
      if (resource === "shidduchim" || resource === "singles") {
        const { data: current } = await baseDataProvider.getOne(resource, {
          id: params.id,
        });
        if (resource === "shidduchim") {
          await assertCanEditShidduch(current, current);
        } else {
          await assertCanEditSingle(current, current);
        }
      }
      if (resource === "interactions") {
        // DELETE is revoked on interactions in Postgres: the diligence timeline
        // is append-only. Removing a whole conversation means deleting its
        // reference_link, which takes its own log with it.
        throw new Error(
          "the diligence timeline is append-only; delete the reference link instead",
        );
      }
      const result = await baseDataProvider.delete(resource, params);
      // Story 9.3: FakeRest has no triggers, so the AFTER DELETE lock trigger
      // (lock_listing_on_single_withdrawal, 02_functions.sql) gets called
      // explicitly here, right after the delete succeeds — same "hand-written
      // FakeRest twin" convention as every other Postgres-only behavior in
      // this file. `result.data` is the row `database.removeOne()` just
      // removed (ra-data-fakerest's own delete shape), never
      // `params.previousData` — a caller is not required to supply it.
      if (resource === "listings") {
        await lockListingOnSingleWithdrawal(
          baseDataProvider,
          getIdentity,
          () => activeAccountId,
          result.data as Listing,
        );
      }
      return result;
    },
    memberUpdate: async (
      id: Identifier,
      data: Partial<MemberFormData>,
    ): Promise<Member> => {
      const { data: previousData } = await dataProvider.getOne<Member>(
        "members",
        {
          id,
        },
      );

      if (!previousData) {
        throw new Error("User not found");
      }

      const { data: member } = await dataProvider.update<Member>("members", {
        id,
        data,
        previousData,
      });
      return { ...member, user_id: member.id.toString() };
    },
    // The SOLE INSERT path into shidduchim (AD-4 invariant 1) — the reusable
    // primitive a future fileInboxItem() wraps. The board's create form calls
    // this directly; raw dataProvider.create("shidduchim") is never used by the UI.
    createShidduch: createShidduchImpl,
    // Story 7.1 (AC-1, AC-2, AC-7)/Story 7.4 (AC-1, AC-7) — FakeRest mirror
    // of create_thread(). The SOLE creation path for a thread and its
    // initial participants; see ./internal/threads.ts.
    //
    // Story 7.2 (AC-3, AC-4): when the caller omits `visibility`, resolve it
    // from the OWNING side's `default_thread_visibility` (AD-22; FR96/FR99)
    // here, before delegating — the same resolution `create_thread()` does
    // server-side (02_functions.sql), for AD-10 parity in the demo build.
    // Story 7.4 (AC-7): when `input.connection_id` is supplied, the owning
    // side is the connection's HOUSEHOLD account, never the caller's own
    // (shadchanus) account — FR99 gives families the default posture. An
    // explicit `visibility` always wins and is forwarded unchanged. If
    // identity, membership or (on the connection axis) the connection
    // itself cannot be resolved, `resolvedInput` stays exactly `input` and
    // `createThread()` below raises its own error, same as before this
    // story.
    createThread: async (input: CreateThreadInput): Promise<Thread> => {
      let resolvedInput = input;
      if (input.visibility == null) {
        const identity = await getIdentity();
        const membership = identity
          ? await resolveContextMembership(
              baseDataProvider,
              String(identity.id),
              activeAccountId,
            )
          : null;
        if (membership) {
          let defaultSourceAccountId: Identifier | null = membership.account_id;
          if (input.connection_id != null) {
            const { data: connection } =
              await baseDataProvider.getOne<Connection>("connections", {
                id: input.connection_id,
              });
            defaultSourceAccountId = connection?.household_account_id ?? null;
          }
          if (defaultSourceAccountId != null) {
            const { data: account } = await baseDataProvider.getOne<Account>(
              "accounts",
              { id: defaultSourceAccountId },
            );
            resolvedInput = {
              ...input,
              visibility: account.default_thread_visibility,
            };
          }
        }
      }
      return createThread(
        baseDataProvider,
        getIdentity,
        () => activeAccountId,
        resolvedInput,
      );
    },
    // Story 7.3 (AC-1, Task 3) — FakeRest mirror of set_thread_visibility();
    // see ./internal/threads.ts for the two refusals this reproduces.
    setThreadVisibility: (
      threadId: Identifier,
      visibility: ThreadVisibility,
    ): Promise<Thread> =>
      setThreadVisibilityImpl(
        baseDataProvider,
        getIdentity,
        () => activeAccountId,
        threadId,
        visibility,
      ),
    // Story 7.3 (Task 4) — FakeRest mirror of current_member_id(): "who am
    // I" in the account_members.id space, the same resolver
    // resolveCallerMembership() above already uses for sender_member_id
    // stamping and can_moderate. Exposed here for ThreadPanel.tsx's own
    // participation check (see supabase/dataProvider.ts's identical
    // getCurrentMemberId for why this id space, not getIdentity().id).
    async getCurrentMemberId(): Promise<Identifier | null> {
      const caller = await resolveCallerMembership();
      return caller?.membership?.id ?? null;
    },
    // Story 7.5 (AC-1, AC-2) — FakeRest mirror of mark_thread_read(); see
    // ./internal/threads.ts.
    markThreadRead: (threadId: Identifier): Promise<ThreadParticipant | null> =>
      markThreadReadImpl(
        baseDataProvider,
        getIdentity,
        () => activeAccountId,
        threadId,
      ),
    // The SOLE writer of pipeline_state (AD-4 invariant 2) — FakeRest mirror of
    // transition_shidduch. Enforces the transitions-as-data graph with the same
    // optimistic-concurrency check as Postgres.
    archiveShadchan: async (id: Identifier): Promise<void> => {
      const caller = await requireCallerMembership();
      if (
        caller.membership.role !== "parent_admin" &&
        caller.membership.role !== "self_manager"
      ) {
        throw new Error("You do not have permission to delete this shadchan");
      }
      const { data: current } = await baseDataProvider.getOne<Shadchan>(
        "shadchanim",
        { id },
      );
      if (
        !current ||
        String(current.account_id) !== String(caller.membership.account_id)
      ) {
        throw new Error("shadchan not found in the active context");
      }
      if (current.archived_at) {
        throw new Error("shadchan is already archived");
      }
      await baseDataProvider.update("shadchanim", {
        id,
        data: { archived_at: new Date().toISOString() },
        previousData: current,
      });
      const [{ data: tasks }, { data: notifications }] = await Promise.all([
        baseDataProvider.getList("tasks", {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        }),
        baseDataProvider.getList("task_notifications", {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        }),
      ]);
      for (const notification of notifications) {
        const task = tasks.find(
          (candidate) => String(candidate.id) === String(notification.task_id),
        );
        if (
          task?.target_type === "shadchan" &&
          String(task.target_id) === String(id) &&
          String(task.account_id) === String(caller.membership.account_id) &&
          (notification.status === "pending" ||
            notification.status === "sending")
        ) {
          await baseDataProvider.update("task_notifications", {
            id: notification.id,
            data: {
              status: "skipped",
              error: "shadchan archived",
              claimed_at: null,
              next_attempt_at: null,
            },
            previousData: notification,
          });
        }
      }
    },
    restoreShadchan: async (id: Identifier): Promise<void> => {
      const caller = await requireCallerMembership();
      if (
        caller.membership.role !== "parent_admin" &&
        caller.membership.role !== "self_manager"
      ) {
        throw new Error("You do not have permission to restore this shadchan");
      }
      const { data: current } = await baseDataProvider.getOne<Shadchan>(
        "shadchanim",
        { id },
      );
      if (
        !current ||
        String(current.account_id) !== String(caller.membership.account_id)
      ) {
        throw new Error("shadchan not found in the active context");
      }
      if (!current.archived_at) return;
      await baseDataProvider.update("shadchanim", {
        id,
        data: { archived_at: null },
        previousData: current,
      });
      const [{ data: tasks }, { data: notifications }] = await Promise.all([
        baseDataProvider.getList("tasks", {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        }),
        baseDataProvider.getList("task_notifications", {
          filter: {},
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        }),
      ]);
      for (const notification of notifications) {
        const task = tasks.find(
          (candidate) => String(candidate.id) === String(notification.task_id),
        );
        if (
          task?.target_type === "shadchan" &&
          String(task.target_id) === String(id) &&
          String(task.account_id) === String(caller.membership.account_id) &&
          notification.status === "skipped" &&
          notification.error === "shadchan archived"
        ) {
          await baseDataProvider.update("task_notifications", {
            id: notification.id,
            data: {
              status: "pending",
              error: null,
              claimed_at: null,
              next_attempt_at: null,
            },
            previousData: notification,
          });
        }
      }
    },
    archiveShidduch: async (id: Identifier): Promise<void> => {
      const caller = await requireCallerMembership();
      if (
        caller.membership.role !== "parent_admin" &&
        caller.membership.role !== "self_manager"
      ) {
        throw new Error("You do not have permission to archive this shidduch");
      }
      const { data: current } = await baseDataProvider.getOne<Shidduch>(
        "shidduchim",
        { id },
      );
      if (
        !current ||
        String(current.account_id) !== String(caller.membership.account_id)
      ) {
        throw new Error("shidduch not found in the active context");
      }
      if (current.archived_at) return;
      await baseDataProvider.update("shidduchim", {
        id,
        data: { archived_at: new Date().toISOString() },
        previousData: current,
      });
    },
    restoreShidduch: async (id: Identifier): Promise<void> => {
      const caller = await requireCallerMembership();
      if (
        caller.membership.role !== "parent_admin" &&
        caller.membership.role !== "self_manager"
      ) {
        throw new Error("You do not have permission to restore this shidduch");
      }
      const { data: current } = await baseDataProvider.getOne<Shidduch>(
        "shidduchim",
        { id },
      );
      if (
        !current ||
        String(current.account_id) !== String(caller.membership.account_id)
      ) {
        throw new Error("shidduch not found in the active context");
      }
      if (!current.archived_at) return;
      await baseDataProvider.update("shidduchim", {
        id,
        data: { archived_at: null },
        previousData: current,
      });
    },
    getShidduchReadState: async (
      id: Identifier,
    ): Promise<ShidduchReadState> => {
      const resumes = await baseDataProvider.getList<Resume>("resumes", {
        filter: { shidduchim_id: id },
        pagination: { page: 1, perPage: 100 },
        sort: { field: "id", order: "ASC" },
      });
      return {
        inProgress: resumes.data.some((resume) =>
          Boolean(
            (resume as Resume & { read_in_progress?: boolean })
              .read_in_progress,
          ),
        ),
      };
    },
    getResumeReadState: async (resumeId: Identifier, path: string) => {
      const { data: resume } = await baseDataProvider.getOne<Resume>(
        "resumes",
        {
          id: resumeId,
        },
      );
      return {
        inProgress: Boolean(
          resume &&
          (resume as Resume & { read_in_progress?: boolean })
            .read_in_progress &&
          (!(resume as Resume & { read_file_identity?: string })
            .read_file_identity ||
            (resume as Resume & { read_file_identity?: string })
              .read_file_identity === path),
        ),
      };
    },
    deleteShidduch: async (
      id: Identifier,
    ): Promise<ShidduchStoragePurgeResult> => {
      const caller = await requireCallerMembership();
      if (
        caller.membership.role !== "parent_admin" &&
        caller.membership.role !== "self_manager"
      ) {
        throw new Error("Could not delete. Nothing was changed.");
      }
      const { data: current } = await baseDataProvider.getOne<Shidduch>(
        "shidduchim",
        { id },
      );
      if (
        !current ||
        String(current.account_id) !== String(caller.membership.account_id)
      ) {
        throw new Error("Could not delete. Nothing was changed.");
      }
      const readState = await (async () => {
        const resumes = await baseDataProvider.getList<Resume>("resumes", {
          filter: { shidduchim_id: id },
          pagination: { page: 1, perPage: 100 },
          sort: { field: "id", order: "ASC" },
        });
        return resumes.data.some((resume) =>
          Boolean(
            (resume as Resume & { read_in_progress?: boolean })
              .read_in_progress,
          ),
        );
      })();
      if (readState) {
        throw new Error("Please wait: this resume is being made easy to read.");
      }

      const addQueue = (
        bucket: string,
        storagePath: unknown,
        kind: "object" | "prefix" = "object",
        notBefore = Date.now(),
      ) => {
        if (typeof storagePath !== "string" || storagePath.length === 0) return;
        const key = `${caller.membership.account_id}:${kind}:${bucket}:${storagePath}`;
        if (!shidduchStoragePurge.has(key)) {
          shidduchStoragePurge.set(key, {
            id: nextShidduchStoragePurgeId++,
            account_id: caller.membership.account_id,
            bucket,
            storage_path: storagePath,
            kind,
            not_before: notBefore,
            sweeps_remaining: kind === "prefix" ? 1 : 0,
          });
        }
      };
      const accountId = String(caller.membership.account_id);
      const shidduchId = String(id);
      const resumePrefix = `${accountId}/resumes/${shidduchId}/`;
      const photoPrefixes = [
        `${accountId}/photos/shared/${shidduchId}/`,
        `${accountId}/photos/private_parent/${shidduchId}/`,
      ];
      const entityFilePrefix = `${accountId}/shidduch/${shidduchId}/`;
      const isSafeOwnedPath = (bucket: string, storagePath: string) => {
        if (
          storagePath.includes("..") ||
          storagePath.includes("\\") ||
          storagePath.split("/").some((segment) => segment.length === 0)
        ) {
          return false;
        }
        if (bucket === "documents") {
          return (
            (storagePath.startsWith(resumePrefix) &&
              !storagePath.slice(resumePrefix.length).includes("/")) ||
            photoPrefixes.some(
              (prefix) =>
                storagePath.startsWith(prefix) &&
                !storagePath.slice(prefix.length).includes("/"),
            )
          );
        }
        return (
          bucket === "entity-files" &&
          storagePath.startsWith(entityFilePrefix) &&
          !storagePath.slice(entityFilePrefix.length).includes("/")
        );
      };
      const allResumeRows = await baseDataProvider.getList<Resume>("resumes", {
        filter: {},
        pagination: { page: 1, perPage: 1000 },
        sort: { field: "id", order: "ASC" },
      });
      const allResumes = allResumeRows.data;
      const resumes = allResumes.filter(
        (resume) => String(resume.shidduchim_id) === shidduchId,
      );
      const targetResumeIds = new Set(
        resumes.map((resume) => String(resume.id)),
      );
      const catalogedByOtherRow = new Set<string>();
      allResumes
        .filter((resume) => !targetResumeIds.has(String(resume.id)))
        .flatMap((resume) => resume.files ?? [])
        .forEach((file) => {
          if (typeof file.path === "string") catalogedByOtherRow.add(file.path);
        });
      const allPhotos = (
        await baseDataProvider.getList<ResumePhoto>("resume_photos", {
          filter: {},
          pagination: { page: 1, perPage: 1000 },
          sort: { field: "id", order: "ASC" },
        })
      ).data;
      allPhotos
        .filter((photo) => !targetResumeIds.has(String(photo.resume_id)))
        .forEach((photo) => catalogedByOtherRow.add(photo.path));
      const targetPhotos = allPhotos.filter((photo) =>
        targetResumeIds.has(String(photo.resume_id)),
      );
      const allEntityFiles = (
        await baseDataProvider.getList<EntityFile>("entity_files", {
          filter: {},
          pagination: { page: 1, perPage: 1000 },
          sort: { field: "id", order: "ASC" },
        })
      ).data;
      allEntityFiles
        .filter(
          (file) =>
            !(
              file.target_type === "shidduch" &&
              String(file.target_id) === shidduchId
            ),
        )
        .forEach((file) => catalogedByOtherRow.add(file.storage_path));
      const targetEntityFiles = allEntityFiles.filter(
        (file) =>
          file.target_type === "shidduch" &&
          String(file.target_id) === shidduchId,
      );
      const queueOwnedObject = (bucket: string, storagePath: unknown) => {
        if (
          typeof storagePath !== "string" ||
          !isSafeOwnedPath(bucket, storagePath) ||
          catalogedByOtherRow.has(storagePath)
        ) {
          return;
        }
        addQueue(bucket, storagePath);
      };
      for (const resume of resumes) {
        for (const file of resume.files ?? []) {
          queueOwnedObject("documents", file.path);
        }
      }
      targetPhotos.forEach((photo) =>
        queueOwnedObject("documents", photo.path),
      );
      targetEntityFiles.forEach((file) =>
        queueOwnedObject("entity-files", file.storage_path),
      );
      addQueue("documents", resumePrefix, "prefix");
      photoPrefixes.forEach((prefix) =>
        addQueue("documents", prefix, "prefix"),
      );
      addQueue("entity-files", entityFilePrefix, "prefix");

      const deleteRows = async (
        resource: string,
        filter: Record<string, unknown>,
      ) => {
        const { data: rows } = await baseDataProvider.getList<any>(resource, {
          filter,
          pagination: { page: 1, perPage: 1000 },
          sort: { field: "id", order: "ASC" },
        });
        for (const row of rows) {
          await baseDataProvider.delete(resource, {
            id: row.id,
            previousData: row,
          });
        }
      };
      for (const resume of resumes) {
        await deleteRows("resume_photos", { resume_id: resume.id });
      }
      for (const resource of [
        "resumes",
        "medical_notes",
        "reference_links",
        "redts",
        "shidduch_education",
        "shidduchim_external_links",
        "interactions",
        "identity_signals",
        "tasks",
      ]) {
        const filter =
          resource === "resumes"
            ? { shidduchim_id: id }
            : resource === "reference_links" ||
                resource === "redts" ||
                resource === "shidduch_education" ||
                resource === "medical_notes"
              ? { shidduchim_id: id }
              : resource === "shidduchim_external_links"
                ? { shidduchim_id: id }
                : resource === "interactions" ||
                    resource === "tasks" ||
                    resource === "identity_signals"
                  ? { target_type: "shidduch", target_id: id }
                  : { resume_id: id };
        await deleteRows(resource, filter);
      }
      await deleteRows("entity_files", {
        target_type: "shidduch",
        target_id: id,
      });
      await baseDataProvider.delete("shidduchim", {
        id,
        previousData: current,
      });
      return drainShidduchStoragePurge();
    },
    drainShidduchStoragePurge,
    transitionShidduch: async (
      id: Identifier,
      from: PipelineState,
      to: PipelineState,
      closeReason?: string,
    ): Promise<Shidduch> => {
      await requireCallerMembership();
      const { data: current } = await baseDataProvider.getOne("shidduchim", {
        id,
      });
      if (!current) {
        throw new Error(`shidduch ${id} not found`);
      }
      await assertCanEditShidduch(current, current);
      if (current.pipeline_state !== from) {
        throw new Error(
          `stale transition: shidduch ${id} is in state ${current.pipeline_state}, not ${from}`,
        );
      }
      if (from === to) {
        return current as Shidduch;
      }
      if (!isValidTransition(from, to)) {
        throw new Error(`illegal pipeline transition: ${from} -> ${to}`);
      }
      const isTerminal = !PIPELINE_TRANSITIONS.some((t) => t.from_state === to);
      const { data } = await baseDataProvider.update("shidduchim", {
        id,
        data: {
          pipeline_state: to,
          close_reason: isTerminal
            ? (closeReason ?? current.close_reason ?? null)
            : null,
        },
        previousData: current,
      });
      const history = shidduchUndoMoves.get(String(id)) ?? [];
      history.push({
        from,
        to,
        previousCloseReason: current.close_reason ?? null,
        producedCloseReason: (data as Shidduch).close_reason ?? null,
        undoOf: null,
        undone: false,
      });
      shidduchUndoMoves.set(String(id), history);
      return data as Shidduch;
    },
    undoShidduch: async (id: Identifier): Promise<Shidduch> => {
      const caller = await requireCallerMembership();
      const { data: current } = await baseDataProvider.getOne("shidduchim", {
        id,
      });
      if (!current || caller.membership.role === "single") {
        throw new Error(`undo is not available for shidduch ${id}`);
      }
      await assertCanEditShidduch(current, current);
      const history = shidduchUndoMoves.get(String(id)) ?? [];
      let moveIndex = -1;
      for (let index = history.length - 1; index >= 0; index -= 1) {
        const candidate = history[index];
        if (
          !candidate.undone &&
          candidate.undoOf === null &&
          String(current.pipeline_state) === String(candidate.to) &&
          (current.close_reason ?? null) === candidate.producedCloseReason
        ) {
          moveIndex = index;
          break;
        }
      }
      if (moveIndex < 0) return current as Shidduch;
      const move = history[moveIndex];
      const { data } = await baseDataProvider.update("shidduchim", {
        id,
        data: {
          pipeline_state: move.from,
          close_reason: move.previousCloseReason,
        },
        previousData: current,
      });
      move.undone = true;
      history.push({
        from: move.to,
        to: move.from,
        previousCloseReason: move.producedCloseReason,
        producedCloseReason: move.previousCloseReason,
        undoOf: moveIndex,
        undone: false,
      });
      shidduchUndoMoves.set(String(id), history);
      return data as Shidduch;
    },
    getLatestReversibleShidduchStage: async (
      id: Identifier,
    ): Promise<{
      from_state: PipelineState;
      to_state: PipelineState;
    } | null> => {
      const caller = await requireCallerMembership();
      if (caller.membership.role === "single") return null;
      const { data: current } = await baseDataProvider.getOne("shidduchim", {
        id,
      });
      if (!current) return null;
      await assertCanEditShidduch(current, current);
      const history = shidduchUndoMoves.get(String(id)) ?? [];
      let move: (typeof history)[number] | undefined;
      for (let index = history.length - 1; index >= 0; index -= 1) {
        const candidate = history[index];
        if (
          !candidate.undone &&
          candidate.undoOf === null &&
          String(current.pipeline_state) === String(candidate.to) &&
          (current.close_reason ?? null) === candidate.producedCloseReason
        ) {
          move = candidate;
          break;
        }
      }
      return move ? { from_state: move.from, to_state: move.to } : null;
    },
    // Append a redt (same or different shadchan, new date) — FakeRest mirror of
    // the add_redt RPC. Recomputes the shidduch's redt summary (redt_date =
    // latest) just like the Postgres trigger, then returns the refreshed row.
    addRedt: async (input: AddRedtInput): Promise<Shidduch> => {
      // getList (not getOne) so a missing id yields [] instead of throwing a
      // generic error — mirrors add_redt's "shidduch % not found".
      const { data: matches } = await baseDataProvider.getList("shidduchim", {
        filter: { id: input.shidduchim_id },
        pagination: { page: 1, perPage: 1 },
        sort: { field: "id", order: "ASC" },
      });
      const shidduch = matches[0];
      if (!shidduch) {
        throw new Error(`shidduch ${input.shidduchim_id} not found`);
      }
      await assertCanEditShidduch(shidduch, shidduch);
      if (input.shadchan_id != null) {
        const { data: shadchan } = await baseDataProvider.getOne("shadchanim", {
          id: input.shadchan_id,
        });
        if (
          !shadchan ||
          String(shadchan.account_id) !== String(shidduch.account_id) ||
          shadchan.archived_at != null
        ) {
          throw new Error("shadchan not found in the active context");
        }
      }
      const now = new Date().toISOString();
      await baseDataProvider.create("redts", {
        data: {
          account_id: shidduch.account_id,
          shidduchim_id: input.shidduchim_id,
          shadchan_id: input.shadchan_id ?? null,
          redt_date: input.redt_date ?? now.split("T")[0],
          note: input.note ?? null,
          created_at: now,
        },
      });
      await recomputeShidduchRedtSummary(input.shidduchim_id);
      const { data: refreshed } = await baseDataProvider.getOne("shidduchim", {
        id: input.shidduchim_id,
      });
      return refreshed as Shidduch;
    },
    // Link a school/seminary/yeshiva to a shidduch — FakeRest mirror of add_education.
    addEducation: async (
      input: AddEducationInput,
    ): Promise<ShidduchEducation> => {
      const { data: matches } = await baseDataProvider.getList("shidduchim", {
        filter: { id: input.shidduchim_id },
        pagination: { page: 1, perPage: 1 },
        sort: { field: "id", order: "ASC" },
      });
      const shidduch = matches[0];
      if (!shidduch) {
        throw new Error(`shidduch ${input.shidduchim_id} not found`);
      }
      await assertCanEditShidduch(shidduch, shidduch);
      const { data } = await baseDataProvider.create("shidduch_education", {
        data: {
          account_id: shidduch.account_id,
          shidduchim_id: input.shidduchim_id,
          kind: input.kind ?? "seminary",
          name_en: input.name_en ?? null,
          name_he: input.name_he ?? null,
          start_year: input.start_year ?? null,
          end_year: input.end_year ?? null,
          created_at: new Date().toISOString(),
        },
      });
      return data as ShidduchEducation;
    },
    // Dedupe "catch" (E3) -- FakeRest mirror of catch_shidduch(). Read-only,
    // nothing merges. FREE, never entitlement-gated (same as the Supabase side).
    catchShidduch: async (id: Identifier): Promise<ShidduchCatch> => {
      const shidduch = await findBaseRow<Shidduch>("shidduchim", id);
      if (!shidduch) throw new Error(`shidduch ${id} not found`);
      await assertCanViewShidduch(shidduch);
      return catchShidduch(baseDataProvider, id);
    },
    // ---------------------------------------------------------------------
    // References (FR20, FR39-43) -- FakeRest mirrors of the RPCs/edge function
    // in providers/supabase/dataProvider.ts. Match-on-entry is FREE and never
    // gated by subscription state, same as the Supabase side.
    // ---------------------------------------------------------------------
    matchReferenceOnEntry: async (
      input: MatchReferenceInput,
    ): Promise<ReferenceMatchCandidate[]> => {
      const caller = await requireCallerMembership();
      return matchReferenceOnEntry(
        baseDataProvider,
        input,
        caller.membership.account_id,
      );
    },
    linkReferenceToShidduch: async (
      input: LinkReferenceInput,
    ): Promise<ReferenceLink> => {
      const shidduch = await findBaseRow<Shidduch>(
        "shidduchim",
        input.shidduchim_id,
      );
      if (!shidduch) {
        throw new Error(`shidduch ${input.shidduchim_id} not found`);
      }
      await assertCanEditShidduch(shidduch, shidduch);
      const reference = await findBaseRow<Reference>(
        "references",
        input.reference_id,
      );
      if (
        !reference ||
        String(reference.account_id) !== String(shidduch.account_id)
      ) {
        throw new Error("reference not found in the active context");
      }
      return linkReferenceToShidduch(baseDataProvider, input);
    },
    createReferenceForShidduch: async (
      input: CreateReferenceForShidduchInput,
    ): Promise<Reference> => {
      const shidduch = await findBaseRow<Shidduch>(
        "shidduchim",
        input.shidduchim_id,
      );
      if (!shidduch) {
        throw new Error(`shidduch ${input.shidduchim_id} not found`);
      }
      await assertCanEditShidduch(shidduch, shidduch);
      return createReferenceForShidduch(baseDataProvider, input);
    },
    addResumeReferenceToShidduch: async (
      input: AddResumeReferenceInput,
    ): Promise<AddResumeReferenceResult> => {
      const shidduch = await findBaseRow<Shidduch>(
        "shidduchim",
        input.shidduchim_id,
      );
      if (!shidduch) {
        throw new Error(`shidduch ${input.shidduchim_id} not found`);
      }
      const caller = await requireCallerMembership();
      if (caller.membership.role === "single") {
        throw new Error("a single cannot create references");
      }
      await assertCanEditShidduch(shidduch, shidduch);
      return addResumeReferenceToShidduch(baseDataProvider, input);
    },
    logReferenceCall: async (
      input: LogReferenceCallInput,
    ): Promise<ReferenceLink> => {
      const link = await findBaseRow<ReferenceLink>(
        "reference_links",
        input.reference_link_id,
      );
      if (!link) {
        throw new Error(`reference link ${input.reference_link_id} not found`);
      }
      if (link.shidduchim_id == null) {
        throw new Error("reference link not found in the active context");
      }
      const shidduch = await findBaseRow<Shidduch>(
        "shidduchim",
        link.shidduchim_id,
      );
      if (
        !shidduch ||
        String(link.account_id) !== String(shidduch.account_id)
      ) {
        throw new Error("reference link not found in the active context");
      }
      await assertCanEditShidduch(shidduch, shidduch);
      return logReferenceCall(baseDataProvider, input);
    },
    previewReferenceMerge: async (
      loserId: Identifier,
      winnerId: Identifier,
    ): Promise<ReferenceMergePreview> => {
      const caller = await requireCallerMembership();
      const [loser, winner] = await Promise.all([
        findBaseRow<Reference>("references", loserId),
        findBaseRow<Reference>("references", winnerId),
      ]);
      if (
        !loser ||
        !winner ||
        String(loser.account_id) !== String(caller.membership.account_id) ||
        String(winner.account_id) !== String(caller.membership.account_id)
      ) {
        throw new Error("reference not found in the active context");
      }
      return previewReferenceMerge(baseDataProvider, loserId, winnerId);
    },
    mergeReferences: async (
      loserId: Identifier,
      winnerId: Identifier,
      resolutions: Record<string, MergeResolution> = {},
    ): Promise<Identifier> => {
      const caller = await requireCallerMembership();
      const [loser, winner] = await Promise.all([
        findBaseRow<Reference>("references", loserId),
        findBaseRow<Reference>("references", winnerId),
      ]);
      if (
        !loser ||
        !winner ||
        String(loser.account_id) !== String(caller.membership.account_id) ||
        String(winner.account_id) !== String(caller.membership.account_id)
      ) {
        throw new Error("reference not found in the active context");
      }
      return mergeReferences(baseDataProvider, loserId, winnerId, resolutions);
    },
    // ---------------------------------------------------------------------
    // Demo / onboarding (Stage B) -- the lifecycle mutates the existing
    // FakeRest Database rather than only toggling a flag.
    // ---------------------------------------------------------------------
    seedDemo: async (): Promise<{ seeded: boolean }> => {
      return withDemoLifecycleLock(async () => {
        // Build and prepare a new graph for every seed. Tokens, invite hashes,
        // and expiries are per-run state; retaining one prepared snapshot would
        // make a reseed reuse stale bearer material and timestamps.
        const previousDemo = fakeDemo;
        const previousOnboarding = demoOnboardingState;
        try {
          await replaceFakeRestGraph(createPreparedShowcaseSnapshot());
          fakeDemo = true;
          if (demoOnboardingState) {
            demoOnboardingState = {
              ...demoOnboardingState,
              state: "completed",
            };
          }
          return { seeded: true };
        } catch (error) {
          fakeDemo = previousDemo;
          demoOnboardingState = previousOnboarding;
          throw error;
        }
      });
    },
    clearDemo: async (
      _releaseDemoFlag: boolean,
    ): Promise<{ cleared: boolean; personaWarning?: string }> => {
      return withDemoLifecycleLock(async () => {
        const previousDemo = fakeDemo;
        const previousOnboarding = demoOnboardingState;
        try {
          await replaceFakeRestGraph(baselineSnapshot);
          fakeDemo = false;
          demoOnboardingState = null;
          return { cleared: true };
        } catch (error) {
          fakeDemo = previousDemo;
          demoOnboardingState = previousOnboarding;
          throw error;
        }
      });
    },
    currentAccountDemo: async (): Promise<boolean> => fakeDemo,
    prepareDemoOnboarding: async (): Promise<DemoOnboardingState> => {
      if (!demoOnboardingState) {
        demoOnboardingState = {
          state: "pending",
          account_id: null,
          attempts: 1,
        };
      } else {
        demoOnboardingState = {
          ...demoOnboardingState,
          state:
            demoOnboardingState.state === "completed" ? "completed" : "pending",
          attempts: demoOnboardingState.attempts + 1,
        };
      }
      return demoOnboardingState;
    },
    cancelDemoOnboarding: async (): Promise<void> => {
      if (demoOnboardingState?.state !== "completed")
        demoOnboardingState = null;
    },
    getDemoOnboardingState: async (): Promise<DemoOnboardingState | null> =>
      demoOnboardingState,
    // "What am I" (2.2 AC-8, 2.3 AC-9) -- FakeRest mirrors of
    // my_personas()/add_persona() in ./internal/personas.ts. Derive from the
    // in-memory account_members/singles tables, never a stub.
    // FakeRest mirror of the 18+ affirmation. Session-local rather than a
    // `members` column: the browser demo has no auth.users, and the property
    // worth mirroring is the SEQUENCE the gate depends on — pending until
    // affirmed, never pending again afterwards — not where the timestamp is
    // stored.
    ageAffirmationPending: (): Promise<boolean> =>
      Promise.resolve(!fakeAgeAffirmed),
    affirmAge: (): Promise<void> => {
      fakeAgeAffirmed = true;
      return Promise.resolve();
    },
    getMyPersonas: (): Promise<MyPersona[]> =>
      getMyPersonas(baseDataProvider, getIdentity),
    addPersona: (persona: Persona): Promise<void> =>
      addPersona(baseDataProvider, getIdentity, persona),
    // Persona lifecycle (2.5 AC-2) -- FakeRest mirror of remove_persona() in
    // ./internal/removePersona.ts. Shares the same closure-local
    // activeAccountId as switchActiveContext below for the AC-7
    // dangling-context handoff.
    removePersona: (persona: Persona): Promise<void> =>
      removePersona(
        baseDataProvider,
        getIdentity,
        persona,
        () => activeAccountId,
        (id) => {
          activeAccountId = id;
        },
      ),
    // Admin removal of another person (Story 13.2) -- FakeRest mirror of
    // remove_persona_admin() / restore_persona_admin() in
    // ./internal/removePersonaAdmin.ts.
    removePersonaAdmin: (
      targetAccountMemberId: Identifier,
      targetType: "member" | "single",
    ): Promise<void> =>
      removePersonaAdmin(
        baseDataProvider,
        getIdentity,
        targetAccountMemberId,
        targetType,
      ),
    restorePersonaAdmin: (
      targetAccountMemberId: Identifier,
      targetType: "member" | "single",
    ): Promise<void> =>
      restorePersonaAdmin(
        baseDataProvider,
        getIdentity,
        targetAccountMemberId,
        targetType,
      ),
    // Context switcher (2.4 AC-6) -- FakeRest mirrors of
    // my_contexts()/set_active_context() in ./internal/contexts.ts. Derive
    // from the in-memory account_members/accounts tables, never a stub.
    getMyContexts: (): Promise<MyContext[]> =>
      getMyContexts(baseDataProvider, getIdentity, () => activeAccountId),
    switchActiveContext: (accountId: Identifier): Promise<void> =>
      switchActiveContext(baseDataProvider, getIdentity, accountId, (id) => {
        activeAccountId = id;
      }),
    // Billing / AI entitlement (E4) -- FakeRest mirror of ai_entitlement().
    // Demo mode defaults to the FREE tier (unentitled) with a sample usage
    // number, so the Billing page renders realistically without a paid backend.
    // There is no client path to flip this to entitled, exactly as in Supabase.
    aiEntitlement: async (): Promise<AiEntitlementInfo> => ({
      ...UNENTITLED_AI,
      // A calm, non-zero sample so the usage meter has something to show in the
      // demo. Still plan 'free' / not entitled: the meter is illustrative only.
      resumes_used: 3,
    }),
    getConfiguration: async (): Promise<ConfigurationContextValue> => {
      const { data } = await baseDataProvider.getOne("configuration", {
        id: 1,
      });
      return (data?.config as ConfigurationContextValue) ?? {};
    },
    // Invite-only signup (Story 2.7) -- FakeRest mirror of get_invite_preview().
    // Story 2.8 adds an `invites` collection for the INVITER side
    // (InvitesSection.tsx's list/create/revoke) but deliberately does not
    // wire the invitee-side acceptance flow up to it: that flow also needs
    // OTP request/verify against `auth.users`, which 2.6/2.7 deliberately
    // never emulated in FakeRest. Every token honestly resolves to "not
    // found" rather than a stub success, which is what InviteAcceptance's
    // "this invite link isn't valid" branch is for.
    getInvitePreview: async (_token: string): Promise<InvitePreview | null> =>
      null,
    // Story 2.7 review finding #4 -- FakeRest mirror of accept_invite().
    // Unreachable in the demo world for the same reason as getInvitePreview
    // above: getInvitePreview() always resolves "not found", so
    // InviteAcceptance never renders the OTP step that would call this.
    // Kept as a real, honest no-op rather than a throw, matching the
    // "satisfies the interface without pretending to be real" shape
    // getInvitePreview already uses.
    acceptInvite: async (_token: string): Promise<void> => undefined,
    // ---------------------------------------------------------------------
    // Invites as the one membership mechanism (Story 2.8 AC-5) -- FakeRest
    // mirrors of create_invite()/revoke_invite() in ./internal/invites.ts.
    // Both scope to the caller's CURRENT active context, exactly like
    // getMyContexts/switchActiveContext above -- shares the same
    // closure-local activeAccountId.
    //
    // Story 6.1: `targetSingleId` mirrors create_invite()'s own
    // p_target_single_id -- singles/SingleLoginInvite.tsx's one call site
    // for a `single`-role invite; InvitesSection.tsx's generic form never
    // passes it.
    // ---------------------------------------------------------------------
    createInvite: (
      email: string,
      role: InvitableRole,
      targetSingleId?: Identifier | null,
    ): Promise<Invite> =>
      createInvite(
        baseDataProvider,
        getIdentity,
        () => activeAccountId,
        email,
        role,
        targetSingleId,
      ),
    revokeInvite: (id: Identifier): Promise<void> =>
      revokeInvite(baseDataProvider, getIdentity, () => activeAccountId, id),
    // ---------------------------------------------------------------------
    // Consent-based connection (Story 8.2) -- FakeRest mirrors of
    // ./internal/connections.ts, unlike getInvitePreview/acceptInvite above:
    // this flow needs only an already-authenticated, opposite-kind active
    // context, not the OTP/signup step FakeRest has never emulated, so it
    // is fully exercised here rather than stubbed.
    // ---------------------------------------------------------------------
    createConnectionInvite: (): Promise<string> =>
      createConnectionInvite(
        baseDataProvider,
        getIdentity,
        () => activeAccountId,
      ),
    revokeConnectionInvite: (id: Identifier): Promise<void> =>
      revokeConnectionInvite(
        baseDataProvider,
        getIdentity,
        () => activeAccountId,
        id,
      ),
    previewConnectionInvite: (
      token: string,
    ): Promise<ConnectionInvitePreview | null> =>
      previewConnectionInvite(baseDataProvider, getIdentity, token),
    acceptConnectionInvite: (token: string): Promise<Connection> =>
      acceptConnectionInvite(
        baseDataProvider,
        getIdentity,
        () => activeAccountId,
        token,
      ),
    endConnection: (connectionId: Identifier): Promise<Connection> =>
      endConnection(
        baseDataProvider,
        getIdentity,
        () => activeAccountId,
        connectionId,
      ),
    // Story 13.1 (grant lifecycle) -- FakeRest mirrors of
    // ./internal/grants.ts. Mirrors the connection_invite shape: per-child,
    // household-to-household, with a status lifecycle.
    // ---------------------------------------------------------------------
    createChildGrant: (
      singleId: Identifier,
      email: string,
      accessLevel: ChildGrantAccessLevel,
    ): Promise<string> =>
      createChildGrantImpl(
        baseDataProvider,
        getIdentity,
        () => activeAccountId as number,
        singleId,
        email,
        accessLevel,
      ),
    revokeChildGrant: (id: Identifier): Promise<void> =>
      revokeChildGrantImpl(
        baseDataProvider,
        getIdentity,
        () => activeAccountId as number,
        id,
      ),
    previewChildGrant: (token: string): Promise<ChildGrantPreview | null> =>
      previewChildGrantImpl(baseDataProvider, getIdentity, token),
    acceptChildGrant: (token: string): Promise<ChildGrant> =>
      acceptChildGrantImpl(
        baseDataProvider,
        getIdentity,
        () => activeAccountId as number,
        token,
      ),
    severChildGrant: (id: Identifier): Promise<ChildGrant> =>
      severChildGrantImpl(
        baseDataProvider,
        getIdentity,
        () => activeAccountId as number,
        id,
      ),
    regrantChildGrant: (id: Identifier): Promise<string> =>
      regrantChildGrantImpl(
        baseDataProvider,
        getIdentity,
        () => activeAccountId as number,
        id,
      ),
    updateChildGrantAccess: (
      id: Identifier,
      accessLevel: ChildGrantAccessLevel,
    ): Promise<void> =>
      updateChildGrantAccessImpl(
        baseDataProvider,
        getIdentity,
        () => activeAccountId as number,
        id,
        accessLevel,
      ),
    // Story 8.3 (Task 5) -- FakeRest mirror of ./internal/redting.ts.
    redtViaConnection: (input: RedtViaConnectionInput): Promise<InboxItem> =>
      redtViaConnectionImpl(
        baseDataProvider,
        getIdentity,
        () => activeAccountId,
        input,
      ),
    // Epic 11 (Needs review tab) -- FakeRest mirror of
    // ./internal/trustedSenders.ts. Unlike redtViaConnection above, this
    // needs no active-account resolution: the caller always supplies
    // `accountId` from the held item's own `account_id` (NeedsReviewDialog.tsx).
    trustSender: (params: TrustSenderParams): Promise<TrustSenderResult> =>
      trustSenderAndRelease(baseDataProvider, params),
    // Story 9.3 (AC-4) -- FakeRest mirror of ./internal/listingWithdrawal.ts.
    consentToRepublishListing: (singleId: Identifier): Promise<void> =>
      consentToRepublishListingImpl(
        baseDataProvider,
        getIdentity,
        () => activeAccountId,
        singleId,
      ),
    // Story 9.5 (Task 6): revocation only ever touches `revoked_at` in the
    // real provider (the column-level grant); FakeRest has no column-level
    // grants to mirror, so a plain `update` is enough here — the point of
    // this custom method is a stable client API shape, not re-deriving the
    // real backend's own privilege narrowing (which
    // `supabase/tests/share_links.sql` proves directly, not this file).
    revokeShareLink: async (id: Identifier): Promise<void> => {
      const { data: link } = await baseDataProvider.getOne<ShareLink>(
        "share_links",
        { id },
      );
      if (link.revoked_at) {
        // AC-6: one-way — a client-side no-op mirrors the real trigger's
        // raised exception closely enough for demo purposes (the SQL suite
        // is what proves the actual trigger).
        return;
      }
      await baseDataProvider.update("share_links", {
        id,
        data: { revoked_at: new Date().toISOString() },
        previousData: link,
      });
    },
    // Story 9.5 (AC-8) -- a plain read; FakeRest has no RLS to mirror, so
    // this is exactly `dataProvider.getList` under a documented name.
    getShareAccessLog: async (
      shareLinkId: Identifier,
    ): Promise<ShareAccessLog[]> => {
      const { data } = await baseDataProvider.getList<ShareAccessLog>(
        "share_access_log",
        {
          pagination: { page: 1, perPage: 100 },
          sort: { field: "accessed_at", order: "DESC" },
          filter: { share_link_id: shareLinkId },
        },
      );
      return data;
    },
    // ---------------------------------------------------------------------
    // Files tab (Story 3.7) -- FakeRest mirrors of
    // providers/supabase/entityFiles.ts, backed by ./internal/entityFiles.ts.
    // ---------------------------------------------------------------------
    uploadEntityFile: async (
      params: UploadEntityFileParams,
    ): Promise<EntityFile> => {
      const [accountId, caller] = await Promise.all([
        resolveCurrentAccountId(),
        resolveCallerMembership(),
      ]);
      if (params.targetType === "single") {
        if (!caller?.membership) throw new Error("No active account context");
        assertEntityFileMutationRole(caller.membership.role);
      }
      return uploadEntityFileImpl(
        baseDataProvider,
        entityFileBlobUrls,
        accountId,
        caller?.membership?.id ?? null,
        params,
      );
    },
    signEntityFileUrl: (params: {
      storagePath: string;
      fileName: string;
      inline?: boolean;
    }): Promise<string> =>
      signEntityFileUrlImpl(entityFileBlobUrls, params.storagePath),
    deleteEntityFile: (params: {
      id: Identifier;
      storagePath: string;
    }): Promise<void> =>
      deleteEntityFileImpl(baseDataProvider, entityFileBlobUrls, params),
    softDeleteEntityFile: async (params: { id: Identifier }) => {
      const { membership } = await requireEntityFileMutationMembership();
      const { data } = await baseDataProvider.getOne<EntityFile>(
        "entity_files",
        { id: params.id },
      );
      if (
        !data ||
        String(data.account_id) !== String(membership.account_id) ||
        data.target_type !== "single"
      ) {
        throw new Error("entity file not found");
      }
      if (data.deleted_at != null) {
        throw new Error("The file is already being deleted.");
      }
      const deleteToken = crypto.randomUUID().replaceAll("-", "");
      const undoUntil = new Date(Date.now() + 10_000).toISOString();
      await baseDataProvider.update("entity_files", {
        id: params.id,
        data: {
          deleted_at: new Date().toISOString(),
          delete_token: deleteToken,
          delete_undo_until: undoUntil,
        },
        previousData: data,
      });
      return {
        id: params.id,
        delete_token: deleteToken,
        undo_until: undoUntil,
      };
    },
    undoEntityFileDelete: async (params: EntityFileDeleteTokenParams) => {
      const { membership } = await requireEntityFileMutationMembership();
      const { data } = await baseDataProvider.getOne<EntityFile>(
        "entity_files",
        { id: params.id },
      );
      if (
        !data ||
        String(data.account_id) !== String(membership.account_id) ||
        data.target_type !== "single" ||
        data.deleted_at == null ||
        data.delete_token !== params.deleteToken
      ) {
        throw new Error("That undo request is no longer valid.");
      }
      if (
        data.delete_undo_until == null ||
        new Date(data.delete_undo_until).getTime() <= Date.now()
      ) {
        throw new Error("The 10-second Undo window has ended.");
      }
      const result = await baseDataProvider.update<EntityFile>("entity_files", {
        id: params.id,
        data: {
          deleted_at: null,
          delete_token: null,
          delete_undo_until: null,
        },
        previousData: data,
      });
      return result.data;
    },
    finalizeEntityFileDelete: async (params: {
      id: Identifier;
      deleteToken: string;
    }) => {
      const { membership } = await requireEntityFileMutationMembership();
      const receiptKey = `${String(params.id)}:${params.deleteToken}`;
      let data: EntityFile;
      try {
        ({ data } = await baseDataProvider.getOne<EntityFile>("entity_files", {
          id: params.id,
        }));
      } catch (error) {
        if (finalizedEntityFileDeletes.has(receiptKey)) return;
        throw error;
      }
      if (
        String(data.account_id) !== String(membership.account_id) ||
        data.target_type !== "single" ||
        data.delete_token !== params.deleteToken ||
        data.deleted_at == null
      ) {
        throw new Error(ENTITY_FILE_DELETE_CHANGED_MESSAGE);
      }
      if (
        data.delete_undo_until == null ||
        new Date(data.delete_undo_until).getTime() >= Date.now()
      ) {
        throw new Error(ENTITY_FILE_DELETE_CHANGED_MESSAGE);
      }
      await deleteEntityFileImpl(baseDataProvider, entityFileBlobUrls, {
        id: params.id,
        storagePath: data.storage_path,
      });
      finalizedEntityFileDeletes.add(receiptKey);
    },
    finalizeExpiredEntityFileDeletes: async (): Promise<number> => {
      const { membership } = await requireEntityFileMutationMembership();
      const accountId = membership.account_id;
      const { data } = await baseDataProvider.getList<EntityFile>(
        "entity_files",
        {
          pagination: { page: 1, perPage: 10_000 },
          sort: { field: "id", order: "ASC" },
        },
      );
      const now = Date.now();
      let finalized = 0;
      for (const row of data) {
        if (
          String(row.account_id) !== String(accountId) ||
          row.target_type !== "single" ||
          row.deleted_at == null ||
          row.delete_token == null ||
          row.delete_undo_until == null ||
          new Date(row.delete_undo_until).getTime() > now
        ) {
          continue;
        }
        await deleteEntityFileImpl(baseDataProvider, entityFileBlobUrls, {
          id: row.id,
          storagePath: row.storage_path,
        });
        finalizedEntityFileDeletes.add(`${String(row.id)}:${row.delete_token}`);
        finalized += 1;
      }
      return finalized;
    },
    replaceEntityFile: async (params: ReplaceEntityFileParams) => {
      const [accountId, caller] = await Promise.all([
        resolveCurrentAccountId(),
        resolveCallerMembership(),
      ]);
      if (!caller?.membership) throw new Error("No active account context");
      assertEntityFileMutationRole(caller.membership.role);
      const { data: oldFile } = await baseDataProvider.getOne<EntityFile>(
        "entity_files",
        { id: params.oldId },
      );
      if (
        String(oldFile.account_id) !== String(accountId) ||
        oldFile.target_type !== "single"
      ) {
        throw new Error("single paper not found");
      }
      if (oldFile.deleted_at != null) {
        throw new Error("The file is already being deleted.");
      }
      const replacement = await uploadEntityFileImpl(
        baseDataProvider,
        entityFileBlobUrls,
        accountId,
        caller?.membership?.id ?? null,
        { ...params, excludeId: params.oldId },
      );
      try {
        await deleteEntityFileImpl(baseDataProvider, entityFileBlobUrls, {
          id: params.oldId,
          storagePath: oldFile.storage_path,
        });
        return replacement;
      } catch (error) {
        await deleteEntityFileImpl(baseDataProvider, entityFileBlobUrls, {
          id: replacement.id,
          storagePath: replacement.storage_path,
        });
        throw error;
      }
    },
    // Story 10.4: carry capture attachments into the linked shidduch's Files tab.
    copyInboxAttachmentsToEntityFiles: async (
      params: CopyInboxAttachmentsParams,
    ): Promise<EntityFile[]> => {
      const [accountId, caller] = await Promise.all([
        resolveCurrentAccountId(),
        resolveCallerMembership(),
      ]);
      return copyInboxAttachmentsToEntityFilesImpl(entityFileBlobUrls, {
        ...params,
        accountId,
        uploadedByMemberId: caller?.membership?.id ?? null,
      });
    },
    // ---------------------------------------------------------------------
    // Resume tab (Story 5.3) -- FakeRest mirrors of add_resume_file /
    // signed-URL minting, backed by ./internal/resumes.ts.
    // ---------------------------------------------------------------------
    uploadResumeFile: async (
      params: UploadResumeFileParams,
    ): Promise<Resume> => {
      const [accountId, caller] = await Promise.all([
        resolveCurrentAccountId(),
        requireCallerMembership(),
      ]);
      assertResumeUploadRole(caller.membership.role);
      return uploadResumeFileImpl(
        baseDataProvider,
        resumeFileBlobUrls,
        accountId,
        caller.membership.id,
        params,
      );
    },
    uploadInboxAttachment: async (params: {
      file: File;
      inboxItemId: Identifier;
      mimeType?: string;
    }): Promise<InboxAttachment> => {
      const accountId = await resolveCurrentAccountId();
      const extension = getSafeInboxAttachmentExtension(params.file.name);
      const path = `${accountId}/inbox/${params.inboxItemId}/${crypto.randomUUID()}${extension}`;
      const src = URL.createObjectURL(params.file);
      inboxAttachmentBlobUrls.set(path, src);
      return {
        title: params.file.name,
        type:
          params.mimeType?.split(";", 1)[0].trim().toLowerCase() ||
          params.file.type.split(";", 1)[0].trim().toLowerCase() ||
          "application/octet-stream",
        path,
        src,
        size: params.file.size,
      };
    },
    removeInboxAttachment: async (path: string): Promise<void> => {
      const src = inboxAttachmentBlobUrls.get(path);
      if (src?.startsWith("blob:")) URL.revokeObjectURL(src);
      inboxAttachmentBlobUrls.delete(path);
    },
    /** FakeRest mirror of the server-side Inbox delete transaction. Queue the
     * path before deleting the row, roll the queue back if the row delete
     * fails, and drain only after the row/queue commit point. */
    deleteInboxItem: async (id: Identifier): Promise<InboxDeleteResult> => {
      const caller = await requireCallerMembership();
      if (caller.membership.role === "single") {
        throw new Error("Could not delete this Inbox item");
      }
      const accountId = caller.membership.account_id;
      const { data: matchingItems } = await baseDataProvider.getList<InboxItem>(
        "inbox_items",
        {
          filter: { id },
          pagination: { page: 1, perPage: 1 },
          sort: { field: "id", order: "ASC" },
        },
      );
      const item = matchingItems[0];
      if (!item || String(item.account_id) !== String(accountId)) {
        return drainInboxAttachmentPurge();
      }
      if (!canDeleteInboxItem(item)) {
        throw new Error("Could not delete this Inbox item");
      }
      if (!hasValidInboxAttachmentPaths(item, accountId)) {
        throw new Error("This item cannot be deleted automatically.");
      }

      const accountItems: InboxItem[] = [];
      for (let page = 1; ; page += 1) {
        const { data } = await baseDataProvider.getList<InboxItem>(
          "inbox_items",
          {
            filter: {},
            pagination: { page, perPage: 1_000 },
            sort: { field: "id", order: "ASC" },
          },
        );
        accountItems.push(
          ...data.filter(
            (otherItem) => String(otherItem.account_id) === String(accountId),
          ),
        );
        if (data.length < 1_000) break;
      }
      const otherItems = accountItems.filter(
        (otherItem) => String(otherItem.id) !== String(item.id),
      );
      const paths = getRemovableInboxAttachmentPaths(
        item,
        accountId,
        otherItems,
      );
      const addedQueueKeys: string[] = [];
      for (const path of paths) {
        const key = `${accountId}:${path}`;
        if (!inboxAttachmentPurge.has(key)) {
          inboxAttachmentPurge.set(key, {
            id: nextInboxAttachmentPurgeId++,
            account_id: accountId,
            storage_path: path,
          });
          addedQueueKeys.push(key);
        }
      }

      try {
        await baseDataProvider.delete("inbox_items", {
          id,
          previousData: item,
        });
      } catch (error) {
        for (const key of addedQueueKeys) inboxAttachmentPurge.delete(key);
        throw error;
      }

      return drainInboxAttachmentPurge();
    },
    drainInboxAttachmentPurge,
    copyInboxAttachmentToResumeFile: async (params: {
      shidduchimId?: Identifier;
      singleId?: Identifier;
      inboxItemId: number | string;
      attachment: InboxAttachment;
    }) => {
      const accountId = await resolveCurrentAccountId();
      const attachment = params.attachment;
      const storagePath = await buildResumeInboxStoragePath(
        accountId,
        params,
        params.inboxItemId,
        attachment.path,
      );
      const response = await fetch(attachment.src);
      if (!response.ok) {
        throw new Error("Failed to read the captured resume attachment");
      }
      const blob = await response.blob();
      const previousBlobUrl = resumeFileBlobUrls.get(storagePath);
      if (previousBlobUrl?.startsWith("blob:")) {
        URL.revokeObjectURL(previousBlobUrl);
      }
      const blobUrl = URL.createObjectURL(blob);
      resumeFileBlobUrls.set(storagePath, blobUrl);
      return { storagePath, size: blob.size };
    },
    attachInboxAttachmentToResumeFile: async (
      params: AttachInboxAttachmentToResumeFileParams,
    ): Promise<Resume> => {
      const [accountId, caller] = await Promise.all([
        resolveCurrentAccountId(),
        resolveCallerMembership(),
      ]);
      return attachInboxAttachmentToResumeFileImpl(
        baseDataProvider,
        resumeFileBlobUrls,
        accountId,
        caller?.membership?.id ?? null,
        caller?.membership?.role,
        params,
      );
    },
    removeResumeFileObjects: async (paths: string[]): Promise<void> => {
      for (const path of paths) {
        const blobUrl = resumeFileBlobUrls.get(path);
        if (blobUrl?.startsWith("blob:")) URL.revokeObjectURL(blobUrl);
        resumeFileBlobUrls.delete(path);
      }
    },
    removeResumeFileObjectsStrict: async (paths: string[]): Promise<void> => {
      for (const path of paths) {
        const blobUrl = resumeFileBlobUrls.get(path);
        if (blobUrl?.startsWith("blob:")) URL.revokeObjectURL(blobUrl);
        resumeFileBlobUrls.delete(path);
      }
    },
    removeResumeFile: async ({ resumeId, path, size, uploadedAt }) => {
      const [accountId, caller] = await Promise.all([
        resolveCurrentAccountId(),
        resolveCallerMembership(),
      ]);
      return removeResumeFileImpl(
        baseDataProvider,
        resumeFileBlobUrls,
        removedResumeFilePaths,
        accountId,
        caller?.membership?.role,
        resumeId,
        path,
        size,
        uploadedAt,
      );
    },
    signResumeFileUrl: (params: {
      storagePath: string;
      fileName: string;
      inline?: boolean;
    }): Promise<string> =>
      signResumeFileUrlImpl(resumeFileBlobUrls, params.storagePath),
    reReadResume: (params: { resumeId: Identifier; requestId: string }) =>
      rereadResumeImpl(baseDataProvider, params),
    readResume: (params) => readResumeImpl(baseDataProvider, params),
    // ---------------------------------------------------------------------
    // Photo tab (Story 5.4) -- FakeRest mirrors of add_resume_photo /
    // hide_resume_photo / signed-URL minting, backed by
    // ./internal/resumePhotos.ts.
    // ---------------------------------------------------------------------
    uploadResumePhoto: async (
      params: UploadResumePhotoParams,
    ): Promise<ResumePhoto> => {
      const [accountId, caller] = await Promise.all([
        resolveCurrentAccountId(),
        requireCallerMembership(),
      ]);
      assertResumeUploadRole(caller.membership.role);
      return uploadResumePhotoImpl(
        baseDataProvider,
        resumePhotoBlobUrls,
        accountId,
        params,
      );
    },
    copyInboxAttachmentToResumePhoto: async (
      params: CopyInboxAttachmentToResumePhotoParams,
    ): Promise<ResumePhoto> => {
      const accountId = await resolveCurrentAccountId();
      const caller = await requireCallerMembership();
      assertResumeUploadRole(caller.membership.role);
      return copyInboxAttachmentToResumePhotoImpl(
        baseDataProvider,
        inboxAttachmentBlobUrls,
        resumePhotoBlobUrls,
        accountId,
        params,
      );
    },
    findResumePhotoBySource: async (
      params: FindResumePhotoBySourceParams,
    ): Promise<ResumePhoto | null> => {
      const accountId = await resolveCurrentAccountId();
      return findResumePhotoBySourceImpl(baseDataProvider, accountId, params);
    },
    signResumePhotoUrl: (params: { storagePath: string }): Promise<string> =>
      signResumePhotoUrlImpl(resumePhotoBlobUrls, params.storagePath),
    hideResumePhoto: (params: { id: Identifier }): Promise<ResumePhoto> =>
      hideResumePhotoImpl(baseDataProvider, params),
    restoreResumePhoto: (params: { id: Identifier }): Promise<ResumePhoto> =>
      restoreResumePhotoImpl(baseDataProvider, params),
    // ---------------------------------------------------------------------
    // Analytics (Story 15.2) -- FakeRest mirrors of the analytics RPCs.
    // ---------------------------------------------------------------------
    getAnalyticsSummary: async (): Promise<AnalyticsEventsSummaryRow | null> =>
      getAnalyticsSummaryImpl(baseDataProvider, activeAccountId as number),
    getCounterMetrics: async (): Promise<CounterMetrics> =>
      getCounterMetricsImpl(baseDataProvider, activeAccountId as number),
    setAnalyticsEnabled: async (enabled: boolean): Promise<void> =>
      setAnalyticsEnabledImpl(
        baseDataProvider,
        activeAccountId as number,
        enabled,
      ),
    // Resolve the current account ID from the FakeRest session state.
    getCurrentAccountId: async (): Promise<number> => activeAccountId as number,
  };

  const dataProvider = withLifecycleCallbacks(
    withSupabaseFilterAdapter(dataProviderWithCustomMethod),
    [
      {
        resource: "configuration",
        beforeUpdate: async (params) => {
          const config = params.data.config;
          if (config) {
            config.lightModeLogo = await processConfigLogo(
              config.lightModeLogo,
            );
            config.darkModeLogo = await processConfigLogo(config.darkModeLogo);
          }
          return params;
        },
      },
      {
        resource: "members",
        beforeCreate: async (params) => {
          const { data } = params;
          // If administrator role is not set, we simply set it to false
          if (data.administrator == null) {
            data.administrator = false;
          }
          return params;
        },
        afterSave: async (data) => {
          // Since the current user is stored in localStorage in fakerest authProvider
          // we need to update it to keep information up to date in the UI
          const currentUser = await getIdentity();
          if (currentUser?.id === data.id) {
            localStorage.setItem(USER_STORAGE_KEY, JSON.stringify(data));
          }
          return data;
        },
      } satisfies ResourceCallbacks<Member>,
    ],
  ) as CrmDataProvider;

  // Defer until module initialization has finished (the demo auth provider is
  // declared below this factory) and keep a missing test/demo membership from
  // becoming an unhandled rejection during boot.
  queueMicrotask(() => {
    void drainShidduchStoragePurge().catch(() => undefined);
  });

  return dataProvider;
};

export const dataProvider = createDataProvider({ showcase: true });

/**
 * Convert a `File` object returned by the upload input into a base 64 string.
 * That's not the most optimized way to store images in production, but it's
 * enough to illustrate the idea of dataprovider decoration.
 */
const convertFileToBase64 = (file: { rawFile: Blob }): Promise<string> =>
  new Promise((resolve, reject) => {
    const reader = new FileReader();
    // We know result is a string as we used readAsDataURL
    reader.onload = () => resolve(reader.result as string);
    reader.onerror = reject;
    reader.readAsDataURL(file.rawFile);
  });
