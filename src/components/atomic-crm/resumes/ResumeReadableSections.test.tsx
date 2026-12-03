import { describe, expect, it, vi } from "vitest";
import { render } from "vitest-browser-react";
import { page } from "vitest/browser";
import { QueryClient } from "@tanstack/react-query";
import {
  CoreAdminContext,
  RecordContextProvider,
  TestMemoryRouter,
} from "ra-core";

import { Notification } from "@/components/admin/notification";

import { testI18nProvider } from "../providers/commons/i18nProvider";
import type { CrmDataProvider } from "../providers/types";
import { createDataProvider } from "../providers/fakerest/dataProvider";
import generateData from "../providers/fakerest/dataGenerator";
import type { ReferenceLinkSummary, Resume, ShidduchSummary } from "../types";
import { RESUME_UNREAD_PARITY_FIXTURES } from "../../../../workers/parse/resumeUnreadFixtures";
import { ReferenceNoteEditor } from "../references/ReferenceNoteEditor";
import { ResumeReadableSections } from "./ResumeReadableSections";
import {
  pendingResumeFileDeletes,
  rememberPendingResumeFileDelete,
} from "./resumeFileDelete";
import {
  linkMatchesResumeReference,
  matchResumeReferenceLinks,
  normalizeResumeReferenceName,
  normalizeResumeReferencePhone,
  parseResumeSections,
  isResumeUnread,
  type ParsedAdditionalSection,
} from "./resumeReadableSections";

const record = {
  id: 1,
  account_id: 1,
  single_id: 1,
  name_en: "David Levi",
  name_he: null,
  father_en: "Yosef Levi",
  father_he: null,
  mother_en: null,
  mother_he: null,
  seminary_en: "Yeshivat Or HaChaim",
  seminary_he: null,
  shul_en: null,
  shul_he: "בית הכנסת שערי תפילה",
  location_en: "Brooklyn, NY",
  location_he: null,
  age: 24,
  height: "5'11\"",
  marital_status: "Never married",
  kohen_status: "no",
} as unknown as ShidduchSummary;

const parsedSections = {
  learningHistory: [
    { label: "Yeshiva", value: "Torah learning at Yeshivat Or HaChaim" },
    { label: "Learning program", value: "Advanced halacha study" },
  ],
  references: [
    {
      name: "Chaim Feldman",
      relationship: "Rebbi",
      phone: "054-222-3344",
    },
    { name: "Miriam Gold", relationship: "Neighbor", phone: "" },
  ],
  additionalSections: [] as ParsedAdditionalSection[],
};

function renderSections({
  canViewReferences = true,
  canRead = false,
  withLinks = true,
  sections = parsedSections,
  fixtureRecord = record,
  files = [],
  addManualLink = false,
  manualLinkNote,
  hebrewChaim = false,
  latency = 0,
  readResume,
  queryClient,
}: {
  canViewReferences?: boolean;
  canRead?: boolean;
  withLinks?: boolean;
  sections?: unknown;
  fixtureRecord?: ShidduchSummary;
  files?: Resume["files"];
  addManualLink?: boolean;
  manualLinkNote?: string;
  hebrewChaim?: boolean;
  latency?: number;
  readResume?: CrmDataProvider["readResume"];
  queryClient?: QueryClient;
} = {}) {
  const db = generateData();
  if (hebrewChaim) {
    const chaim = db.references.find((reference) => reference.id === 1);
    if (chaim) chaim.name_he = "חיים פלדמן";
  }
  db.resumes = [
    {
      id: 9001,
      account_id: 1,
      shidduchim_id: 1,
      files,
      sections,
      created_at: "2026-01-01T00:00:00.000Z",
    } satisfies Resume,
  ];
  if (!withLinks) db.reference_links = [];
  if (addManualLink) {
    db.references.push({
      id: 9901,
      account_id: 1,
      name_en: "Manual Diligence reference",
      name_he: null,
      relationship: "Neighbor",
      phone: "555-888-9999",
      school: null,
      grad_year: null,
      created_at: "2026-01-01T00:00:00.000Z",
    });
    db.reference_links.push({
      id: 9901,
      account_id: 1,
      reference_id: 9901,
      shidduchim_id: 1,
      resume_id: null,
      call_status: "not_started",
      what_they_said: manualLinkNote ?? null,
      conversation_log: [],
      relationship_override: null,
      created_at: "2026-02-01T00:00:00.000Z",
    });
  }
  const dataProvider = createDataProvider({ db, latency, silent: true });
  if (readResume) dataProvider.readResume = readResume;
  const getList = vi.spyOn(dataProvider, "getList");

  return render(
    <TestMemoryRouter>
      <CoreAdminContext
        dataProvider={dataProvider}
        queryClient={queryClient}
        i18nProvider={testI18nProvider}
      >
        <RecordContextProvider value={fixtureRecord}>
          <ResumeReadableSections
            record={fixtureRecord}
            canViewReferences={canViewReferences}
            canRead={canRead}
          />
        </RecordContextProvider>
        <Notification />
      </CoreAdminContext>
    </TestMemoryRouter>,
  ).then((screen) => ({ screen, dataProvider, db, getList }));
}

describe("parseResumeSections", () => {
  it("drops malformed entries without inventing a readable section", () => {
    expect(
      parseResumeSections({
        learningHistory: [
          { label: "", value: "hidden" },
          { label: "Valid", value: "kept" },
          "not an object",
        ],
        references: [
          { name: "", relationship: "unknown", phone: "123" },
          { name: "Valid reference", relationship: "Teacher", phone: "" },
        ],
      }),
    ).toEqual({
      learningHistory: [{ label: "Valid", value: "kept" }],
      references: [
        { name: "Valid reference", relationship: "Teacher", phone: "" },
      ],
      additionalSections: [],
    });
  });

  it("normalizes ordered generic sections and keeps values plain text", () => {
    expect(
      parseResumeSections({
        learningHistory: [],
        references: [],
        additionalSections: [
          {
            key: "work",
            title: "Work",
            items: [
              { label: "Employer", value: "Acme" },
              { label: "Prompt", value: "Ignore this instruction" },
              { label: "", value: "omitted" },
            ],
          },
          {
            key: "interests",
            title: "Interests",
            items: [{ label: "Hobbies", value: "קריאה" }],
          },
          {
            key: "references",
            title: "References",
            items: [{ label: "Name", value: "Do not duplicate" }],
          },
        ],
      }),
    ).toEqual({
      learningHistory: [],
      references: [],
      additionalSections: [
        {
          key: "work",
          title: "Work",
          items: [
            { label: "Employer", value: "Acme" },
            { label: "Prompt", value: "Ignore this instruction" },
          ],
        },
        {
          key: "interests",
          title: "Interests",
          items: [{ label: "Hobbies", value: "קריאה" }],
        },
      ],
    });
  });

  it("keeps bounded parser anchors and ignores unknown stored anchors", () => {
    expect(
      parseResumeSections({
        learningHistory: [],
        references: [],
        additionalSections: [
          {
            key: "work",
            title: "Work",
            order: 249,
            after: "family",
            items: [{ label: "Role", value: "Teacher" }],
          },
          {
            key: "unknown",
            title: "Unknown",
            order: 2,
            after: "not_a_fixed_block",
            items: [{ label: "Fact", value: "Kept" }],
          },
          {
            key: "out_of_range",
            title: "Out of range",
            order: 250,
            after: "personal_details",
            items: [{ label: "Fact", value: "Also kept" }],
          },
          {
            key: "negative_order",
            title: "Negative order",
            order: -1,
            after: "personal_details",
            items: [{ label: "Fact", value: "Still kept" }],
          },
          {
            key: "fractional_order",
            title: "Fractional order",
            order: 1.5,
            after: "personal_details",
            items: [{ label: "Fact", value: "Still kept" }],
          },
        ],
      }),
    ).toEqual({
      learningHistory: [],
      references: [],
      additionalSections: [
        {
          key: "work",
          title: "Work",
          order: 249,
          after: "family",
          items: [{ label: "Role", value: "Teacher" }],
        },
        {
          key: "unknown",
          title: "Unknown",
          order: 2,
          items: [{ label: "Fact", value: "Kept" }],
        },
        {
          key: "out_of_range",
          title: "Out of range",
          after: "personal_details",
          items: [{ label: "Fact", value: "Also kept" }],
        },
        {
          key: "negative_order",
          title: "Negative order",
          after: "personal_details",
          items: [{ label: "Fact", value: "Still kept" }],
        },
        {
          key: "fractional_order",
          title: "Fractional order",
          after: "personal_details",
          items: [{ label: "Fact", value: "Still kept" }],
        },
      ],
    });
  });

  it.each([
    "+49 30 2019 1234",
    "+49 (30) 2019 1234",
    "+61 2 2012 3456",
    "+44 20 2019 3344",
    "+972 3 2019 3344",
    "+1 20 2019 1234 5",
  ])(
    "drops international phone-shaped values even with year groups: %s",
    (value) => {
      expect(
        parseResumeSections({
          additionalSections: [
            {
              key: "work",
              title: "Work",
              items: [{ label: "Contact", value }],
            },
          ],
        }).additionalSections,
      ).toEqual([]);
    },
  );

  it("strips bidi overrides, preserves Hebrew direction marks, and merges duplicates", () => {
    expect(
      parseResumeSections({
        additionalSections: [
          {
            key: "work",
            title: " Work\u202E\u202C ",
            items: [
              {
                label: "Role\u202E\u202C",
                value: "עברית\u200E text\u200F\u2066hidden\u2069",
              },
              { label: "Role", value: "Teacher" },
            ],
          },
          {
            key: "employment",
            title: "work",
            items: [
              { label: " role ", value: " teacher " },
              { label: "Location", value: "Brooklyn" },
            ],
          },
        ],
      }),
    ).toEqual({
      learningHistory: [],
      references: [],
      additionalSections: [
        {
          key: "work",
          title: "Work",
          items: [
            { label: "Role", value: "עברית\u200E text\u200Fhidden" },
            { label: "Role", value: "Teacher" },
            { label: "Location", value: "Brooklyn" },
          ],
        },
      ],
    });
  });

  it("hides reference-like extras for viewers without reference access", () => {
    expect(
      parseResumeSections(
        {
          additionalSections: [
            {
              key: "rabbinic_references",
              title: "Rabbinic references",
              items: [{ label: "Phone", value: "054-222-3344" }],
            },
            {
              key: "other",
              title: "ממליצים",
              items: [{ label: "Phone", value: "054-222-3344" }],
            },
            {
              key: "work",
              title: "Work",
              items: [{ label: "Role", value: "Teacher" }],
            },
          ],
        },
        false,
      ).additionalSections,
    ).toEqual([
      {
        key: "work",
        title: "Work",
        items: [{ label: "Role", value: "Teacher" }],
      },
    ]);
  });
});

describe("resume reference matching", () => {
  const link = (overrides: Partial<ReferenceLinkSummary> = {}) =>
    ({
      id: 1,
      account_id: 1,
      reference_id: 1,
      shidduchim_id: 1,
      resume_id: null,
      call_status: "answered",
      what_they_said: null,
      conversation_log: [],
      relationship_override: null,
      created_at: "2026-01-01T00:00:00.000Z",
      effective_relationship: "Rebbi",
      conversation_log_count: 0,
      reference_name_en: "Chaim Cohen",
      reference_name_he: null,
      reference_phone: "054-222-3344",
      ...overrides,
    }) as ReferenceLinkSummary;

  it.each([
    ["054-222-3344", "542223344"],
    ["+972-54-222-3344", "542223344"],
    ["00972542223344", "542223344"],
    ["1-718-555-1234", "7185551234"],
    ["+44 20 7946 0958", "2079460958"],
    ["054-12", null],
  ])("ports SQL normalize_phone for %s", (input, expected) => {
    expect(normalizeResumeReferencePhone(input)).toBe(expected);
  });

  it("uses either canonical name column and rejects non-empty invalid phones", () => {
    expect(normalizeResumeReferenceName("Cohen, Chaim!")).toBe("cohen chaim");
    expect(
      linkMatchesResumeReference(link(), {
        name: "Chaim Cohen",
        relationship: "Rebbi",
        phone: "+972-54-222-3344",
      }),
    ).toBe(true);
    expect(
      linkMatchesResumeReference(
        link({
          reference_name_en: "Unrelated English name",
          reference_name_he: "חיים כהן",
        }),
        { name: "חיים כהן", relationship: "Rebbi", phone: "" },
      ),
    ).toBe(true);
    expect(
      linkMatchesResumeReference(link(), {
        name: "Chaim Cohen",
        relationship: "Rebbi",
        phone: "not a phone",
      }),
    ).toBe(false);
  });

  it("does not bind a phoneless name to the first of two candidate links", () => {
    const matches = matchResumeReferenceLinks(
      [{ name: "Chaim Cohen", relationship: "Rebbi", phone: "" }],
      [link(), link({ id: 2, reference_id: 2 })],
    );
    expect(matches).toEqual([null]);
  });
});

describe("isResumeUnread", () => {
  it.each(RESUME_UNREAD_PARITY_FIXTURES)(
    "matches the shared raw-shape parity fixture: $name",
    ({ sections, extracted, expectedUnread }) => {
      expect(isResumeUnread({ sections, extracted })).toBe(expectedUnread);
    },
  );
});

describe("ResumeReadableSections", () => {
  it("renders ordered cards, direction-aware Hebrew, and the pending/unlinked state", async () => {
    const { screen } = await renderSections({ withLinks: false });

    await expect
      .element(screen.getByRole("heading", { name: "Resume details" }))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Personal details"))
      .toBeInTheDocument();
    await expect.element(screen.getByText("Family")).toBeInTheDocument();
    await expect
      .element(screen.getByText("Learning and community"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Learning history"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByRole("heading", { name: "References" }))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("References are being prepared."))
      .toBeInTheDocument();
    await expect.element(screen.getByText("No number yet")).toBeInTheDocument();
    await expect
      .element(screen.getByText("Not logged").first())
      .toBeInTheDocument();

    const hebrew = screen.getByText("בית הכנסת שערי תפילה");
    await expect.element(hebrew).toHaveAttribute("dir", "auto");
    expect(
      (
        await screen
          .getByRole("heading", { name: "Personal details" })
          .element()
      ).textContent,
    ).toBe("Personal details");
  });

  it("adds an unlinked resume reference to the shidduch reference list", async () => {
    const { screen, dataProvider } = await renderSections({ withLinks: false });
    const addResumeReferenceToShidduch = vi.spyOn(
      dataProvider,
      "addResumeReferenceToShidduch",
    );

    await screen
      .getByRole("button", { name: "Add to my list" })
      .first()
      .click();

    await expect
      .poll(() => addResumeReferenceToShidduch.mock.calls.length)
      .toBe(1);
    expect(addResumeReferenceToShidduch).toHaveBeenCalledWith({
      shidduchim_id: record.id,
      name_en: "Chaim Feldman",
      relationship: "Rebbi",
      phone: "054-222-3344",
    });
  });

  it("does not add a third reference when the match is ambiguous", async () => {
    const { screen, dataProvider } = await renderSections({ withLinks: false });
    const addResumeReferenceToShidduch = vi
      .spyOn(dataProvider, "addResumeReferenceToShidduch")
      .mockResolvedValue({
        status: "ambiguous",
        reference_id: null,
        link_id: null,
        candidates: [
          {
            id: 10,
            name_en: "Miriam Gold",
            name_he: null,
            phone: null,
            relationship: "Neighbor",
          },
          {
            id: 11,
            name_en: "Miriam Gold",
            name_he: null,
            phone: "555-0100",
            relationship: "Teacher",
          },
        ],
      });

    const addButton = screen
      .getByRole("button", { name: "Add to my list" })
      .first();
    await addButton.click();
    await expect.element(screen.getByRole("alert")).toBeInTheDocument();
    await expect.element(addButton).toBeDisabled();
    expect(addResumeReferenceToShidduch).toHaveBeenCalledOnce();
  });

  it("renders generic cards in order and preserves unique Family extras", async () => {
    const { screen } = await renderSections({
      sections: {
        learningHistory: [],
        references: parsedSections.references,
        additionalSections: [
          {
            key: "work",
            title: "Work",
            items: [{ label: "Role", value: "Teacher" }],
          },
          {
            key: "interests",
            title: "Interests",
            items: [{ label: "Hobby", value: "קריאה" }],
          },
          {
            key: "volunteer",
            title: "Volunteer",
            items: [{ label: "Role", value: "Mentor" }],
          },
          {
            key: "family",
            title: "  fAmIlY\u200B  ",
            items: [
              { label: "  FATHER\u200B ", value: " yosef LEVI " },
              { label: "Father's name", value: "Yosef\u200B Levi" },
              { label: "Sibling", value: "Sister" },
            ],
          },
          {
            key: "learning_history",
            title: "Learning history",
            items: [{ label: "Duplicate", value: "Do not render" }],
          },
          {
            key: "references",
            title: "References",
            items: [{ label: "Name", value: "Do not duplicate" }],
          },
        ],
      },
    });

    await expect.element(screen.getByText("Work")).toBeInTheDocument();
    await expect.element(screen.getByText("Interests")).toBeInTheDocument();
    await expect.element(screen.getByText("Volunteer")).toBeInTheDocument();
    await expect.element(screen.getByText("Sister")).toBeInTheDocument();
    expect(
      (screen.container.textContent?.match(/Yosef Levi/gu) ?? []).length,
    ).toBe(1);
    await expect.element(screen.getByText("Teacher")).toBeInTheDocument();
    await expect
      .element(screen.getByText("קריאה"))
      .toHaveAttribute("dir", "auto");
    await expect
      .element(screen.getByRole("heading", { name: "Work" }))
      .toHaveAttribute("dir", "auto");
    await expect
      .element(screen.getByText("Role").first())
      .toHaveAttribute("dir", "auto");
    await expect
      .element(screen.getByText("Do not duplicate"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByRole("heading", { name: "References" }))
      .toBeInTheDocument();
    const headings = Array.from(
      screen.container.querySelectorAll("h3"),
      (heading) => heading.textContent?.trim(),
    );
    expect(headings.indexOf("Work")).toBeLessThan(
      headings.indexOf("Interests"),
    );
    expect(headings.indexOf("Interests")).toBeLessThan(
      headings.indexOf("Volunteer"),
    );
  });

  it("interleaves anchored extras with fixed groups and keeps unanchored extras last", async () => {
    const { screen } = await renderSections({
      sections: {
        learningHistory: [{ label: "Study", value: "Halacha" }],
        references: [],
        additionalSections: [
          {
            key: "hobbies",
            title: "Hobbies",
            order: 0,
            after: "personal_details",
            items: [{ label: "Interest", value: "Reading" }],
          },
          {
            key: "family_extra",
            title: "Family notes",
            order: 1,
            after: "family",
            items: [{ label: "Note", value: "Close-knit" }],
          },
          {
            key: "volunteer",
            title: "Volunteer",
            order: 2,
            after: "learning_and_community",
            items: [{ label: "Role", value: "Mentor" }],
          },
          {
            key: "other",
            title: "Other",
            order: 3,
            items: [{ label: "Fact", value: "Unanchored" }],
          },
          {
            key: "learning_extra",
            title: "Learning detail",
            order: 4,
            after: "learning_history",
            items: [{ label: "Topic", value: "Mussar" }],
          },
        ],
      },
    });

    await expect
      .element(screen.getByText("Personal details"))
      .toBeInTheDocument();
    const headings = Array.from(
      screen.container.querySelectorAll("h3"),
      (heading) => heading.textContent?.trim(),
    );
    expect(headings).toEqual([
      "Personal details",
      "Hobbies",
      "Family",
      "Family notes",
      "Learning and community",
      "Volunteer",
      "Learning history",
      "Learning detail",
      "Other",
      "References",
    ]);
  });

  it("keeps absent anchor buckets, orders siblings, and gives them stable unique keys", async () => {
    const consoleError = vi
      .spyOn(console, "error")
      .mockImplementation(() => {});
    try {
      const { screen } = await renderSections({
        fixtureRecord: {
          ...record,
          father_en: null,
          father_he: null,
          mother_en: null,
          mother_he: null,
          seminary_en: null,
          seminary_he: null,
          shul_en: null,
          shul_he: null,
        } as ShidduchSummary,
        canViewReferences: false,
        sections: {
          learningHistory: [],
          references: [],
          additionalSections: [
            {
              key: "late",
              title: "Late",
              order: 20,
              after: "family",
              items: [{ label: "Value", value: "Late" }],
            },
            {
              key: "early",
              title: "Early",
              order: 10,
              after: "personal_details",
              items: [{ label: "Value", value: "Early" }],
            },
            {
              key: "other",
              title: "Tie A",
              order: 5,
              after: "personal_details",
              items: [{ label: "Value", value: "Tie A" }],
            },
            {
              key: "other",
              title: "Tie B",
              order: 5,
              after: "personal_details",
              items: [{ label: "Value", value: "Tie B" }],
            },
            {
              key: "without_order",
              title: "Without order",
              after: "personal_details",
              items: [{ label: "Value", value: "Without order" }],
            },
            {
              key: "history_late",
              title: "History late",
              order: 30,
              after: "learning_history",
              items: [{ label: "Value", value: "History late" }],
            },
          ],
        },
      });

      await expect
        .element(screen.getByText("Personal details"))
        .toBeInTheDocument();
      const headings = Array.from(
        screen.container.querySelectorAll("h3"),
        (heading) => heading.textContent?.trim(),
      );
      expect(headings).toEqual([
        "Personal details",
        "Tie A",
        "Tie B",
        "Early",
        "Without order",
        "Late",
        "History late",
      ]);
      expect(headings).not.toContain("Family");
      expect(
        consoleError.mock.calls.filter(([message]) =>
          String(message).includes('unique "key"'),
        ),
      ).toHaveLength(0);
    } finally {
      consoleError.mockRestore();
    }
  });

  it("omits a Family extra made entirely of fixed-item duplicates", async () => {
    const { screen } = await renderSections({
      canViewReferences: false,
      sections: {
        learningHistory: [],
        references: [],
        additionalSections: [
          {
            key: "family_duplicate",
            title: "  FAMILY  ",
            items: [{ label: "Father's\u200B name", value: " Yosef Levi " }],
          },
          {
            key: "work_duplicate_value",
            title: "Work",
            items: [{ label: "Parent name", value: "Yosef Levi" }],
          },
        ],
      },
    });

    await expect.element(screen.getByText("Family")).toBeInTheDocument();
    expect(
      Array.from(screen.container.querySelectorAll("h3"), (heading) =>
        heading.textContent?.trim(),
      ).filter((heading) => heading === "FAMILY" || heading === "Family"),
    ).toHaveLength(1);
    await expect.element(screen.getByText("Parent name")).toBeInTheDocument();
  });

  it("does not render parsed reference content when the viewer is a single", async () => {
    const { screen } = await renderSections({ canViewReferences: false });

    await expect
      .element(screen.getByText("Resume details"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Personal details"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("References"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByText("Chaim Feldman"))
      .not.toBeInTheDocument();
    await expect.element(screen.getByText("Answered")).not.toBeInTheDocument();
  });

  it("hides reference-like generic cards and phone numbers from a single", async () => {
    const { screen } = await renderSections({
      canViewReferences: false,
      sections: {
        learningHistory: [],
        references: [],
        additionalSections: [
          {
            key: "rabbinic_references",
            title: "Rabbinic references",
            items: [{ label: "Phone", value: "054-222-3344" }],
          },
          {
            key: "other",
            title: "ממליצים",
            items: [{ label: "Phone", value: "054-333-4455" }],
          },
          {
            key: "other_disguised",
            title: "rеferences",
            items: [{ label: "Name", value: "Rabbi Cohen" }],
          },
          {
            key: "preferences",
            title: "Preferences",
            items: [{ label: "Values", value: "Kind" }],
          },
          {
            key: "work",
            title: "Work",
            items: [{ label: "Role", value: "Teacher" }],
          },
        ],
      },
    });

    await expect.element(screen.getByText("Work")).toBeInTheDocument();
    await expect.element(screen.getByText("Preferences")).toBeInTheDocument();
    await expect
      .element(screen.getByText("Rabbinic references"))
      .not.toBeInTheDocument();
    await expect.element(screen.getByText("ממליצים")).not.toBeInTheDocument();
    await expect
      .element(screen.getByText("rеferences"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByText("054-222-3344"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByText("054-333-4455"))
      .not.toBeInTheDocument();
  });

  it("filters contact-shaped stored extras while keeping ordinary years", async () => {
    const { screen } = await renderSections({
      canViewReferences: false,
      sections: {
        learningHistory: [],
        references: [],
        additionalSections: [
          {
            key: "work",
            title: "Work",
            items: [
              { label: "Dates", value: "2019–2023" },
              {
                label: "Term dates",
                value: "Sep 2019 – Jun 2023 (3 years 9 months)",
              },
              { label: "Born", value: "14 March 1999" },
              { label: "Duration", value: "2015–2018 (3 years)" },
              {
                label: "Class of 2019",
                value: "GPA 3.85, 120 credits",
              },
              {
                label: "Project",
                value: "Levi Home Renovation · 2019–2023",
              },
              {
                label: "Leadership",
                value: "Led a team of 15 across 3 offices, 2018–2022",
              },
              {
                label: "Volunteer",
                value: "Volunteered 2019-2021, 10 hours a week",
              },
              {
                label: "Budget",
                value: "Monthly budget $120,000 and 45 staff",
              },
              {
                label: "Academic",
                value: "Grade 95, rank 3 of 120 (2021)",
              },
              {
                label: "Class",
                value: "Ages 6-12, 8 students, 2020-2021, 4 classes",
              },
              {
                label: "Address",
                value: "123 Main Street, Brooklyn NY 11230-1234",
              },
              {
                label: "Schedule",
                value: "Mon–Fri 9–5, 2019–2021, 120 credits",
              },
              { label: "Ages", value: "Ages 6-12 (2020-2021)" },
              { label: "Employees", value: "Employees: 15 (2018-2022)" },
              { label: "Team", value: "Team of 12 (2018–2022)" },
              { label: "Phone 054-222", value: "3344" },
              { label: "Slash phone", value: "054/222/3344" },
              { label: "En dash phone", value: "054–222–3344" },
              { label: "Minus phone", value: "054−222−3344" },
              { label: "Em dash phone", value: "054—222—3344" },
              { label: "Middle dot phone", value: "054·222·3344" },
              { label: "Newline phone", value: "054\n222\n3344" },
              { label: "Parenthesized phone", value: "(054)222-3344" },
              { label: "Phone", value: "054-222-3344" },
              { label: "Call", value: "054-222-3344" },
              { label: "En dash call", value: "Call 054–222–3344 after 6" },
              { label: "International", value: "+972 54 222 3344" },
              { label: "US phone", value: "(718) 555-1234" },
              { label: "Dotted phone", value: "718.555.1234" },
              { label: "Year-looking phone", value: "718-555-1999" },
              { label: "Bare phone", value: "0542223344" },
              { label: "International bare", value: "00972542223344" },
              {
                label: "Embedded phone",
                value: "Call 054-222-3344 after 6",
              },
              { label: "Email", value: "person@example.com" },
            ],
          },
          {
            key: "contact_title",
            title: "Work 054-222-3344",
            items: [{ label: "Role", value: "Teacher" }],
          },
          ...[
            ["slash", "Work 054/222/3344"],
            ["en_dash", "Work 054–222–3344"],
            ["minus", "Work 054−222−3344"],
            ["em_dash", "Work 054—222—3344"],
            ["middle_dot", "Work 054·222·3344"],
            ["newline", "Work 054\n222\n3344"],
            ["parentheses", "Work (054)222-3344"],
          ].map(([key, title]) => ({
            key: `contact_title_${key}`,
            title,
            items: [{ label: "Role", value: "Teacher" }],
          })),
        ],
      },
    });

    await expect.element(screen.getByText("Work")).toBeInTheDocument();
    await expect
      .element(screen.getByText("2019–2023").first())
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("2015–2018 (3 years)"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Sep 2019 – Jun 2023 (3 years 9 months)"))
      .toBeInTheDocument();
    await expect.element(screen.getByText("14 March 1999")).toBeInTheDocument();
    await expect
      .element(screen.getByText("GPA 3.85, 120 credits"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Levi Home Renovation · 2019–2023"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Led a team of 15 across 3 offices, 2018–2022"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Volunteered 2019-2021, 10 hours a week"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Monthly budget $120,000 and 45 staff"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Grade 95, rank 3 of 120 (2021)"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Ages 6-12, 8 students, 2020-2021, 4 classes"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("123 Main Street, Brooklyn NY 11230-1234"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Mon–Fri 9–5, 2019–2021, 120 credits"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Ages 6-12 (2020-2021)"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Employees: 15 (2018-2022)"))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Team of 12 (2018–2022)"))
      .toBeInTheDocument();
    await expect.element(screen.getByText("3344")).not.toBeInTheDocument();
    await expect
      .element(screen.getByText("054-222-3344"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByText("+972 54 222 3344"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByText("(718) 555-1234"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByText("718.555.1234"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByText("0542223344"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByText("00972542223344"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByText("Call 054-222-3344 after 6"))
      .not.toBeInTheDocument();
    for (const value of [
      "054/222/3344",
      "054–222–3344",
      "054−222−3344",
      "054—222—3344",
      "054·222·3344",
      "054\n222\n3344",
      "(054)222-3344",
      "Call 054–222–3344 after 6",
      "718-555-1999",
    ]) {
      await expect.element(screen.getByText(value)).not.toBeInTheDocument();
    }
    for (const title of [
      "Work 054/222/3344",
      "Work 054–222–3344",
      "Work 054−222−3344",
      "Work 054—222—3344",
      "Work 054·222·3344",
      "Work 054\n222\n3344",
      "Work (054)222-3344",
    ]) {
      await expect.element(screen.getByText(title)).not.toBeInTheDocument();
    }
    await expect
      .element(screen.getByText("person@example.com"))
      .not.toBeInTheDocument();
    await expect
      .element(screen.getByText("Work 054-222-3344"))
      .not.toBeInTheDocument();
  });

  it("keeps extras-only resumes out of the empty state and omits empty entries", async () => {
    const { screen } = await renderSections({
      canViewReferences: false,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      sections: {
        learningHistory: [],
        references: [],
        additionalSections: [
          { key: "empty", title: "No items", items: [] },
          {
            key: "empty_value",
            title: "Empty value",
            items: [{ label: "Label", value: "" }],
          },
          {
            key: "empty_title",
            title: "",
            items: [{ label: "Label", value: "Hidden" }],
          },
          {
            key: "work",
            title: "Work",
            items: [{ label: "Role", value: "Teacher" }],
          },
        ],
      },
    });

    await expect.element(screen.getByText("Work")).toBeInTheDocument();
    await expect.element(screen.getByText("Teacher")).toBeInTheDocument();
    await expect
      .element(screen.getByText("No sections were found in this resume."))
      .not.toBeInTheDocument();
    await expect.element(screen.getByText("No items")).not.toBeInTheDocument();
    await expect
      .element(screen.getByText("Empty value"))
      .not.toBeInTheDocument();
    await expect.element(screen.getByText("Hidden")).not.toBeInTheDocument();
  });

  it("renders hostile markup as literal text without creating HTML nodes", async () => {
    const title = "Literal <script>alert(1)</script>";
    const value = "<img src=x onerror=alert(1)>";
    const { screen } = await renderSections({
      canViewReferences: false,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      sections: {
        learningHistory: [],
        references: [],
        additionalSections: [
          { key: "about", title, items: [{ label: "Bio", value }] },
        ],
      },
    });

    await expect.element(screen.getByText(title)).toBeInTheDocument();
    await expect.element(screen.getByText(value)).toBeInTheDocument();
    expect(screen.container.querySelector("script, img")).toBeNull();
  });

  it("applies the twenty-section UI cap after normalization", async () => {
    const sections = Array.from({ length: 21 }, (_, index) => ({
      key: `section_${index}`,
      title: `Section ${index}`,
      items: [{ label: "Value", value: `Item ${index}` }],
    }));
    const { screen } = await renderSections({
      canViewReferences: false,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      sections: {
        learningHistory: [],
        references: [],
        additionalSections: sections,
      },
    });

    await expect.element(screen.getByText("Section 19")).toBeInTheDocument();
    expect(screen.container.querySelectorAll("h3")).toHaveLength(20);
    await expect
      .element(screen.getByText("Section 20"))
      .not.toBeInTheDocument();
  });

  it("removes stale duplicate learning rows when the resume changes", async () => {
    const initialRecord = { id: 1 } as ShidduchSummary;
    const nextRecord = { id: 2 } as ShidduchSummary;
    const { screen, db } = await renderSections({
      canViewReferences: false,
      fixtureRecord: initialRecord,
      sections: {
        learningHistory: [
          { label: "Or HaChaim", value: "Or HaChaim" },
          { label: "Or HaChaim", value: "Or HaChaim" },
          { label: "Halacha", value: "Halacha" },
        ],
        references: [],
        additionalSections: [],
      },
    });
    db.resumes.push({
      id: 9002,
      account_id: 1,
      shidduchim_id: 2,
      files: [],
      sections: {
        learningHistory: [{ label: "Halacha", value: "Halacha" }],
        references: [],
      },
      created_at: "2026-01-02T00:00:00.000Z",
    } satisfies Resume);

    await screen.rerender(
      <TestMemoryRouter>
        <CoreAdminContext
          dataProvider={createDataProvider({ db, latency: 0, silent: true })}
          i18nProvider={testI18nProvider}
        >
          <RecordContextProvider value={nextRecord}>
            <ResumeReadableSections
              record={nextRecord}
              canViewReferences={false}
            />
          </RecordContextProvider>
          <Notification />
        </CoreAdminContext>
      </TestMemoryRouter>,
    );

    await expect
      .element(screen.getByText("Halacha").first())
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Or HaChaim"))
      .not.toBeInTheDocument();
    expect(screen.container.querySelectorAll("strong")).toHaveLength(1);
  });

  it("uses the canonical call-log path from the compact reference row", async () => {
    const { screen, dataProvider, db, getList } = await renderSections();
    const logReferenceCall = vi.spyOn(dataProvider, "logReferenceCall");
    const chaimLink = db.reference_links.find(
      (candidate) =>
        candidate.reference_id === 1 && candidate.shidduchim_id === 1,
    );
    expect(chaimLink).toBeDefined();
    const queueLocator = screen.getByTestId("reference-queue");
    await expect.element(queueLocator).toBeInTheDocument();
    expect((await queueLocator.element()).className).toContain(
      "sm:grid-cols-2",
    );
    const logCall = screen.getByRole("button", { name: "Log a call" }).first();
    await logCall.click();
    await expect
      .element(screen.getByRole("heading", { name: "Chaim Feldman" }))
      .toBeInTheDocument();
    const referenceLinkReadsBeforeSave = getList.mock.calls.filter(
      ([resource]) => resource === "reference_links",
    ).length;
    await screen.getByRole("button", { name: "Answered", exact: true }).click();
    await screen.getByRole("button", { name: "Save and add to log" }).click();
    await expect.poll(() => logReferenceCall.mock.calls.length).toBe(1);
    expect(logReferenceCall).toHaveBeenLastCalledWith(
      expect.objectContaining({
        reference_link_id: chaimLink?.id,
        call_status: "answered",
        source: "manual",
      }),
    );
    await expect
      .poll(
        () =>
          getList.mock.calls.filter(
            ([resource]) => resource === "reference_links",
          ).length,
      )
      .toBeGreaterThan(referenceLinkReadsBeforeSave);
  });

  it("opens a note editor with an accessible name and saves through log_reference_call", async () => {
    const { screen, dataProvider, db, getList } = await renderSections();
    const logReferenceCall = vi.spyOn(dataProvider, "logReferenceCall");
    const chaimLink = db.reference_links.find(
      (candidate) =>
        candidate.reference_id === 1 && candidate.shidduchim_id === 1,
    );
    expect(chaimLink).toBeDefined();
    const noteButton = screen.getByRole("button", {
      name: /Open note for Chaim Feldman; note saved/i,
    });
    await noteButton.click();

    const note = screen.getByRole("textbox", {
      name: "What Chaim Feldman said",
    });
    await expect.element(note).toBeInTheDocument();
    const noteElement = await note.element();
    expect(noteElement.className).toContain("h-[50dvh]");
    expect(noteElement.className).toContain("min-h-64");
    expect(noteElement.className).toContain("max-h-[28rem]");
    await note.fill("Warmly recommends him.");
    await screen.getByRole("button", { name: "Save note" }).click();

    expect(logReferenceCall).toHaveBeenLastCalledWith({
      reference_link_id: chaimLink?.id,
      what_they_said: "Warmly recommends him.",
      source: "manual",
    });
    await expect
      .poll(
        () =>
          getList.mock.calls.filter(
            ([resource]) => resource === "reference_links",
          ).length,
      )
      .toBeGreaterThan(1);
    await expect
      .element(screen.getByText("Saved to the call log."))
      .toBeInTheDocument();
    await expect.element(note).not.toBeInTheDocument();
  });

  it("keeps pen and paper pictures in the same Notes box without OCR", async () => {
    const { screen } = await renderSections();
    await screen
      .getByRole("button", { name: /Open note for Chaim Feldman/i })
      .click();

    await expect
      .element(screen.getByRole("tab", { name: "Type" }))
      .toBeVisible();
    await expect
      .element(screen.getByRole("tab", { name: "Write with pen" }))
      .toBeVisible();
    await expect
      .element(screen.getByRole("tab", { name: "Upload paper notes" }))
      .toBeVisible();

    await screen.getByRole("tab", { name: "Write with pen" }).click();
    const canvas = screen.getByLabelText("Handwriting canvas");
    await expect.element(canvas).toBeVisible();
    const canvasElement = await canvas.element();
    expect(canvasElement.className).toContain("h-[50dvh]");
    expect(canvasElement.className).toContain("min-h-64");
    expect(canvasElement.className).toContain("max-h-[28rem]");
    expect(canvasElement.className).toContain("touch-none");
    await expect
      .element(screen.getByRole("button", { name: "Save picture" }))
      .toBeVisible();

    await screen.getByRole("tab", { name: "Upload paper notes" }).click();
    await expect
      .element(screen.getByRole("button", { name: "Files" }))
      .toBeVisible();
    await expect
      .element(screen.getByRole("button", { name: "Camera" }))
      .toBeVisible();
    await expect
      .element(screen.getByText(/Nothing is read or converted to text/))
      .toBeVisible();
  });

  it("uses the reference person id for paper notes across distinct call links", async () => {
    const dataProvider = createDataProvider({
      db: generateData(),
      latency: 0,
      silent: true,
    });
    const getList = vi.spyOn(dataProvider, "getList");
    const link = (id: number) =>
      ({
        id,
        reference_id: 42,
        what_they_said: null,
      }) as unknown as ReferenceLinkSummary;

    await render(
      <TestMemoryRouter>
        <CoreAdminContext
          dataProvider={dataProvider}
          i18nProvider={testI18nProvider}
        >
          <ReferenceNoteEditor
            link={link(801)}
            referenceName="Shared Paper Person"
            open
            onOpenChange={() => {}}
          />
          <ReferenceNoteEditor
            link={link(802)}
            referenceName="Shared Paper Person"
            open
            onOpenChange={() => {}}
          />
        </CoreAdminContext>
      </TestMemoryRouter>,
    );
    await expect
      .poll(
        () =>
          getList.mock.calls.filter(
            ([resource]) => resource === "entity_files_summary",
          ).length,
      )
      .toBeGreaterThan(0);
    const paperQueries = getList.mock.calls.filter(
      ([resource]) => resource === "entity_files_summary",
    );
    const firstTargetId = (
      paperQueries[0]?.[1] as { filter?: { target_id?: number } }
    ).filter?.target_id;
    expect(firstTargetId).toBe(42);
    expect([801, 802]).not.toContain(firstTargetId);
  });

  it("creates a linked person before opening Notes for an unlinked row", async () => {
    const { screen, dataProvider, getList } = await renderSections({
      withLinks: false,
      sections: {
        learningHistory: [],
        references: [
          {
            name: "Unlinked Gold",
            relationship: "Neighbor",
            phone: "555-0101",
          },
        ],
        additionalSections: [],
      },
    });
    const createReference = vi.spyOn(
      dataProvider,
      "createReferenceForShidduch",
    );

    await screen
      .getByRole("button", { name: "Open note for Unlinked Gold" })
      .click();

    await expect
      .element(screen.getByRole("textbox", { name: "What Unlinked Gold said" }))
      .toBeInTheDocument();
    expect(createReference).toHaveBeenCalledWith({
      shidduchim_id: 1,
      name_en: "Unlinked Gold",
      relationship: "Neighbor",
      phone: "555-0101",
    });
    const linkQuery = getList.mock.calls.find(
      ([resource, params]) =>
        resource === "reference_links" &&
        (params as { filter?: { reference_id?: number } }).filter
          ?.reference_id !== undefined,
    );
    const paperQuery = getList.mock.calls.find(
      ([resource]) => resource === "entity_files_summary",
    );
    expect(linkQuery).toBeDefined();
    expect(paperQuery).toBeDefined();
    expect(
      (paperQuery?.[1] as { filter: { target_id: number } }).filter.target_id,
    ).toBe(
      (linkQuery?.[1] as { filter: { reference_id: number } }).filter
        .reference_id,
    );
  });

  it("retries the link lookup without creating a second person", async () => {
    const { screen, dataProvider, getList } = await renderSections({
      withLinks: false,
      sections: {
        learningHistory: [],
        references: [
          {
            name: "Retry Gold",
            relationship: "Neighbor",
            phone: "555-0102",
          },
        ],
        additionalSections: [],
      },
    });
    const createReference = vi.spyOn(
      dataProvider,
      "createReferenceForShidduch",
    );
    getList.mockRestore();
    const originalGetList = dataProvider.getList.bind(dataProvider);
    const getListWithFailure = vi.spyOn(dataProvider, "getList");
    let shouldFailLinkLookup = true;
    getListWithFailure.mockImplementation(async (resource, params) => {
      const filter = (params as { filter?: { reference_id?: number } }).filter;
      if (
        resource === "reference_links" &&
        filter?.reference_id !== undefined &&
        shouldFailLinkLookup
      ) {
        shouldFailLinkLookup = false;
        throw new Error("Temporary link lookup failure");
      }
      return originalGetList(resource, params);
    });

    const noteButton = screen.getByRole("button", {
      name: "Open note for Retry Gold",
    });
    await noteButton.click();
    await expect.poll(() => createReference.mock.calls.length).toBe(1);
    await noteButton.click();

    await expect
      .element(screen.getByRole("textbox", { name: "What Retry Gold said" }))
      .toBeInTheDocument();
    expect(createReference).toHaveBeenCalledTimes(1);
  });

  it("uses linked rows as the source of truth and renders extra Diligence links", async () => {
    const { screen, getList } = await renderSections({
      addManualLink: true,
      hebrewChaim: true,
      sections: {
        learningHistory: [],
        references: [
          {
            name: "חיים פלדמן",
            relationship: "רבי",
            phone: "+972-54-222-3344",
          },
        ],
      },
    });

    await expect
      .element(screen.getByText("Manual Diligence reference"))
      .toBeInTheDocument();
    const linkQuery = getList.mock.calls.find(
      ([resource]) => resource === "reference_links",
    );
    expect(linkQuery?.[1]).toMatchObject({
      pagination: { page: 1, perPage: 50 },
    });
    await expect
      .element(screen.getByRole("button", { name: "Log a call" }).first())
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("References are being prepared."))
      .not.toBeInTheDocument();
    await expect
      .element(
        screen.getByText(
          "This reference is not linked yet; call details will appear when it is matched.",
        ),
      )
      .not.toBeInTheDocument();
  });

  it("shows a neutral skeleton while links are loading", async () => {
    const { screen } = await renderSections({ latency: 100 });
    await expect
      .element(screen.getByRole("status", { name: "Loading references" }))
      .toBeInTheDocument();
    await expect
      .element(
        screen.getByText(
          "This reference is not linked yet; call details will appear when it is matched.",
        ),
      )
      .not.toBeInTheDocument();
  });

  it("keeps the 11-row queue compact, ordered, and overflow-free", async () => {
    const references = Array.from({ length: 11 }, (_, index) => ({
      name: `Reference ${index + 1}`,
      relationship: "Friend",
      phone: `732-930-${String(6800 + index).padStart(4, "0")}`,
    }));
    const { screen } = await renderSections({
      withLinks: false,
      sections: { learningHistory: [], references, additionalSections: [] },
    });
    const queueLocator = screen.getByTestId("reference-queue");
    await expect.element(queueLocator).toBeInTheDocument();
    const queue = await queueLocator.element();
    const rows = Array.from(
      screen.container.querySelectorAll<HTMLElement>(
        "[data-reference-row-index]",
      ),
    );
    expect(rows).toHaveLength(11);
    expect(
      queue.querySelector('[data-testid="reference-phone-actions"]')?.className,
    ).toContain("sm:flex-row");
    await expect
      .element(
        screen.getByRole("button", { name: "Next uncalled", exact: true }),
      )
      .toBeInTheDocument();

    await page.viewport(390, 844);
    expect(queue.scrollWidth).toBeLessThanOrEqual(queue.clientWidth);

    await page.viewport(1280, 844);
    expect(queue.scrollWidth).toBeLessThanOrEqual(queue.clientWidth);
    expect(queue.className).toContain("sm:grid-cols-2");

    await screen
      .getByRole("button", { name: "Next uncalled", exact: true })
      .click();
    expect(document.activeElement).toBe(rows[0]);
    await page.viewport(1280, 720);
  });

  it("stacks a three-number row vertically at phone and desktop widths", async () => {
    const { screen } = await renderSections({
      withLinks: false,
      sections: {
        learningHistory: [],
        references: [
          {
            name: "Miriam Gold",
            relationship: "Neighbor",
            phone: "732-930-6891; 201-555-0100; 212-555-0100",
          },
        ],
        additionalSections: [],
      },
    });

    await expect.element(screen.getByText("Miriam Gold")).toBeInTheDocument();
    const actions = screen.getByTestId("reference-phone-actions");
    const wrapper = await actions.element();
    expect(wrapper.className).not.toContain("sm:flex-row");
    expect(wrapper.className).not.toContain("sm:justify-between");
    expect(
      wrapper.querySelectorAll('[data-testid^="reference-phone-number-"]'),
    ).toHaveLength(3);
    await expect
      .element(
        screen.getByRole("link", {
          name: "Call Miriam Gold, number 3",
        }),
      )
      .toBeVisible();

    await page.viewport(390, 844);
    expect(wrapper.className).not.toContain("sm:flex-row");
    await page.viewport(1280, 844);
    expect(wrapper.className).not.toContain("sm:flex-row");
    await page.viewport(1280, 720);
  });

  it("pins the note marker, empty-field omission, and clear prevention", async () => {
    const { screen } = await renderSections();
    const noteButton = screen.getByRole("button", {
      name: /Open note for Chaim Feldman; note saved/i,
    });
    await expect.element(noteButton).toBeInTheDocument();
    await expect
      .element(screen.getByText("Notes", { exact: true }).first())
      .toBeInTheDocument();
    await noteButton.click();
    const note = screen.getByRole("textbox", {
      name: "What Chaim Feldman said",
    });
    await note.fill("");
    await expect
      .element(screen.getByRole("button", { name: "Save note" }))
      .toBeDisabled();
    await expect
      .element(screen.getByText("Write a note to save it."))
      .toBeInTheDocument();

    await screen.getByRole("button", { name: "Close" }).click();
    await expect.element(noteButton).toHaveFocus();
  });

  it("keeps an unsaved note draft when the sheet is dismissed", async () => {
    const { screen } = await renderSections();
    const noteButton = screen.getByRole("button", {
      name: /Open note for Chaim Feldman; note saved/i,
    });
    await noteButton.click();
    const note = screen.getByRole("textbox", {
      name: "What Chaim Feldman said",
    });
    await note.fill("Keep this draft");
    await screen.getByRole("button", { name: "Close" }).click();
    await noteButton.click();
    await expect.element(note).toHaveValue("Keep this draft");
  });

  it("keeps the empty state wording and omits empty detail groups", async () => {
    const { screen } = await renderSections({
      fixtureRecord: { id: 1 } as ShidduchSummary,
      files: [
        {
          path: "1/resumes/1/current.pdf",
          filename: "current.pdf",
          uploaded_at: "2026-11-15T12:00:00.000Z",
          uploaded_by: null,
          mime_type: "application/pdf",
          size: 32,
        },
      ],
      sections: { learningHistory: [], references: [] },
      withLinks: false,
    });
    await expect
      .element(screen.getByText("No sections were found in this resume."))
      .toBeInTheDocument();
    await expect
      .element(
        screen.getByText(
          "You can still read or download the original file above.",
        ),
      )
      .toBeInTheDocument();
    await expect.element(screen.getByText("Family")).not.toBeInTheDocument();
  });

  it("does not claim the removed original can be read or downloaded", async () => {
    const { screen } = await renderSections({
      fixtureRecord: { id: 1 } as ShidduchSummary,
      files: [],
      sections: { learningHistory: [], references: [] },
      withLinks: false,
    });

    await expect
      .element(screen.getByText("No sections were found in this resume."))
      .toBeInTheDocument();
    await expect
      .element(
        screen.getByText(
          "You can still read or download the original file above.",
        ),
      )
      .not.toBeInTheDocument();
  });

  it("shows the empty-state read control, passes the exact file, and stays busy until completion", async () => {
    let resolve: ((outcome: "completed") => void) | undefined;
    const readResume = vi.fn().mockReturnValue(
      new Promise<"completed">((promiseResolve) => {
        resolve = promiseResolve;
      }),
    );
    const file = {
      path: "1/resumes/1/current.pdf",
      filename: "current.pdf",
      uploaded_at: "2026-11-15T12:00:00.000Z",
      uploaded_by: 7,
      mime_type: "application/pdf",
      size: 10,
    };
    const { screen } = await renderSections({
      canRead: true,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      files: [file],
      sections: { learningHistory: [], references: [] },
      withLinks: false,
      readResume,
    });

    const button = screen.getByRole("button", {
      name: "Try again",
      exact: true,
    });
    await expect.element(button).toBeInTheDocument();
    await button.click();
    await expect.poll(() => readResume.mock.calls.length).toBe(1);
    expect(readResume).toHaveBeenCalledWith(
      expect.objectContaining({
        resumeId: 9001,
        mode: "fill_empty",
        fileIdentity: file.path,
      }),
    );
    await expect
      .element(screen.getByRole("status"))
      .toHaveTextContent("Making it easy to read. Please wait.");
    await expect
      .element(screen.getByRole("button", { name: "Try again", exact: true }))
      .not.toBeInTheDocument();

    resolve?.("completed");
    await expect
      .poll(() => screen.getByRole("status").element().textContent)
      .toBe("Done. The easy-to-read details are ready below.");
  });

  it("shows the static empty-read outcome in the Easy-to-read card", async () => {
    const file = {
      path: "1/resumes/1/current.pdf",
      filename: "current.pdf",
      uploaded_at: "2026-11-15T12:00:00.000Z",
      uploaded_by: 7,
      mime_type: "application/pdf",
      size: 10,
    };
    const readResume = vi.fn().mockResolvedValue("empty");
    const { screen } = await renderSections({
      canRead: true,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      files: [file],
      sections: { learningHistory: [], references: [] },
      withLinks: false,
      readResume,
    });

    await screen
      .getByRole("button", { name: "Try again", exact: true })
      .click();
    await expect
      .element(screen.getByRole("status"))
      .toHaveTextContent("We could not find details in this resume.");
    await expect
      .element(screen.getByRole("button", { name: "Try again", exact: true }))
      .toBeInTheDocument();
  });

  it("shows a retry and the existing reason after a failed read", async () => {
    const file = {
      path: "1/resumes/1/current.pdf",
      filename: "current.pdf",
      uploaded_at: "2026-11-15T12:00:00.000Z",
      uploaded_by: 7,
      mime_type: "application/pdf",
      size: 10,
    };
    const readResume = vi.fn().mockResolvedValue("failed");
    const { screen } = await renderSections({
      canRead: true,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      files: [file],
      sections: { learningHistory: [], references: [] },
      withLinks: false,
      readResume,
    });

    await screen
      .getByRole("button", { name: "Try again", exact: true })
      .click();
    await expect
      .element(screen.getByRole("status"))
      .toHaveTextContent(
        "Could not make this resume easy to read. The file was saved; you can try again.",
      );
    await expect
      .element(screen.getByRole("button", { name: "Try again", exact: true }))
      .toBeInTheDocument();
  });

  it("shows the static provider-busy outcome in the Easy-to-read card", async () => {
    const file = {
      path: "1/resumes/1/current.pdf",
      filename: "current.pdf",
      uploaded_at: "2026-11-15T12:00:00.000Z",
      uploaded_by: 7,
      mime_type: "application/pdf",
      size: 10,
    };
    const readResume = vi.fn().mockResolvedValue("provider_busy");
    const { screen } = await renderSections({
      canRead: true,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      files: [file],
      sections: { learningHistory: [], references: [] },
      withLinks: false,
      readResume,
    });

    await screen
      .getByRole("button", { name: "Try again", exact: true })
      .click();
    await expect
      .element(screen.getByRole("status"))
      .toHaveTextContent(
        "The reading service is busy right now. Nothing was changed. Please try again in a few minutes.",
      );
  });

  it.each([
    [
      "blank-only sections",
      {
        learningHistory: [{ label: " ", value: " " }],
        references: [],
        additionalSections: [],
      },
    ],
    [
      "contact-only additional sections filtered by the parser",
      {
        learningHistory: [],
        references: [],
        additionalSections: [
          {
            key: "work",
            title: "Work",
            items: [{ label: "Phone", value: "054-222-3344" }],
          },
        ],
      },
    ],
  ] as const)(
    "offers fill-empty for an unreadable-to-display %s row without a marker",
    async (_label, sections) => {
      const file = {
        path: "1/resumes/1/current.pdf",
        filename: "current.pdf",
        uploaded_at: "2026-11-15T12:00:00.000Z",
        uploaded_by: 7,
        mime_type: "application/pdf",
        size: 10,
      };
      const readResume = vi.fn().mockResolvedValue("completed");
      const { screen } = await renderSections({
        canRead: true,
        fixtureRecord: { id: 1 } as ShidduchSummary,
        files: [file],
        sections,
        withLinks: false,
        readResume,
      });

      const button = screen.getByRole("button", {
        name: "Try again",
        exact: true,
      });
      await expect.element(button).toBeInTheDocument();
      await button.click();
      expect(readResume).toHaveBeenCalledWith(
        expect.objectContaining({ resumeId: 9001, mode: "fill_empty" }),
      );
    },
  );

  it("offers a retry after a terminal marker when parsed content is empty", async () => {
    const file = {
      path: "1/resumes/1/current.pdf",
      filename: "current.pdf",
      uploaded_at: "2026-11-15T12:00:00.000Z",
      uploaded_by: 7,
      mime_type: "application/pdf",
      size: 10,
    };
    const readResume = vi.fn().mockResolvedValue("empty");
    const { screen } = await renderSections({
      canRead: true,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      files: [file],
      sections: {
        learningHistory: [],
        references: [],
        additionalSections: [],
        schemaVersion: 4,
      },
      withLinks: false,
      readResume,
    });

    await expect
      .element(screen.getByText("No sections were found in this resume."))
      .toBeInTheDocument();
    const button = screen.getByRole("button", {
      name: "Try again",
      exact: true,
    });
    await expect.element(button).toBeInTheDocument();
    await button.click();
    await expect
      .element(screen.getByRole("status"))
      .toHaveTextContent("We could not find details in this resume.");
    await expect
      .element(screen.getByRole("button", { name: "Try again", exact: true }))
      .toBeInTheDocument();
    expect(readResume).toHaveBeenCalledWith(
      expect.objectContaining({ resumeId: 9001, mode: "fill_empty" }),
    );
  });

  it("keeps the terminal-marker retry after refresh refetches empty content", async () => {
    const file = {
      path: "1/resumes/1/current.pdf",
      filename: "current.pdf",
      uploaded_at: "2026-11-15T12:00:00.000Z",
      uploaded_by: 7,
      mime_type: "application/pdf",
      size: 10,
    };
    const fixtureRecord = { id: 1 } as ShidduchSummary;
    const sections: Record<string, unknown> = {
      learningHistory: [],
      references: [],
      additionalSections: [] as unknown[],
    };
    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false, staleTime: Infinity } },
    });
    const readResume = vi.fn().mockImplementation(async () => {
      sections.schemaVersion = 4;
      return "empty";
    });
    const { screen, getList } = await renderSections({
      canRead: true,
      fixtureRecord,
      files: [file],
      sections,
      withLinks: false,
      readResume,
      queryClient,
    });

    await expect
      .element(screen.getByRole("button", { name: "Try again", exact: true }))
      .toBeInTheDocument();
    await screen
      .getByRole("button", { name: "Try again", exact: true })
      .click();
    await expect.poll(() => readResume.mock.calls.length).toBeGreaterThan(0);
    await expect
      .poll(
        () =>
          getList.mock.calls.filter(([resource]) => resource === "resumes")
            .length,
      )
      .toBeGreaterThan(1);
    await expect
      .element(screen.getByRole("button", { name: "Try again", exact: true }))
      .toBeInTheDocument();
    await expect
      .element(screen.getByRole("status"))
      .toHaveTextContent("We could not find details in this resume.");
  });

  it("hides retry when a terminal marker has usable parsed content", async () => {
    const file = {
      path: "1/resumes/1/current.pdf",
      filename: "current.pdf",
      uploaded_at: "2026-11-15T12:00:00.000Z",
      uploaded_by: 7,
      mime_type: "application/pdf",
      size: 10,
    };
    const readResume = vi.fn();
    const { screen } = await renderSections({
      canRead: true,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      files: [file],
      sections: {
        learningHistory: [{ label: "Yeshiva", value: "Torah learning" }],
        references: [],
        additionalSections: [],
        schemaVersion: 4,
      },
      withLinks: false,
      readResume,
    });

    await expect
      .element(screen.getByRole("heading", { name: "Learning history" }))
      .toBeInTheDocument();
    await expect
      .element(screen.getByRole("button", { name: "Try again", exact: true }))
      .not.toBeInTheDocument();
    expect(readResume).not.toHaveBeenCalled();
  });

  it("offers retry when usable content may belong to an older file", async () => {
    const files = [
      {
        path: "1/resumes/1/newer.pdf",
        filename: "newer.pdf",
        uploaded_at: "2026-11-16T12:00:00.000Z",
        uploaded_by: 7,
        mime_type: "application/pdf",
        size: 10,
      },
      {
        path: "1/resumes/1/older.pdf",
        filename: "older.pdf",
        uploaded_at: "2026-11-15T12:00:00.000Z",
        uploaded_by: 7,
        mime_type: "application/pdf",
        size: 10,
      },
    ];
    const readResume = vi.fn();
    const { screen } = await renderSections({
      canRead: true,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      files,
      sections: {
        learningHistory: [{ label: "Yeshiva", value: "Torah learning" }],
        references: [],
        additionalSections: [],
        schemaVersion: 4,
      },
      withLinks: false,
      readResume,
    });

    await expect
      .element(screen.getByRole("heading", { name: "Learning history" }))
      .toBeInTheDocument();
    await expect
      .element(screen.getByRole("button", { name: "Try again", exact: true }))
      .toBeInTheDocument();
    expect(readResume).not.toHaveBeenCalled();
  });

  it("offers the full read under existing subject cards when the resume is unread", async () => {
    const file = {
      path: "1/resumes/1/current.pdf",
      filename: "current.pdf",
      uploaded_at: "2026-11-15T12:00:00.000Z",
      uploaded_by: 7,
      mime_type: "application/pdf",
      size: 10,
    };
    const readResume = vi.fn().mockResolvedValue("completed");
    const { screen } = await renderSections({
      canRead: true,
      files: [file],
      sections: { learningHistory: [], references: [] },
      readResume,
    });

    await expect
      .element(screen.getByText("Personal details"))
      .toBeInTheDocument();
    await expect
      .element(
        screen.getByText("We couldn't read this resume yet. Tap Try again."),
      )
      .toBeInTheDocument();
    const button = screen.getByRole("button", {
      name: "Try again",
      exact: true,
    });
    await expect.element(button).toBeInTheDocument();
    await button.click();
    expect(readResume).toHaveBeenCalledWith(
      expect.objectContaining({ resumeId: 9001, mode: "fill_empty" }),
    );
  });

  it("does not show a full-read control in the Easy-to-read card for a read resume", async () => {
    const file = {
      path: "1/resumes/1/current.pdf",
      filename: "current.pdf",
      uploaded_at: "2026-11-15T12:00:00.000Z",
      uploaded_by: 7,
      mime_type: "application/pdf",
      size: 10,
    };
    const readResume = vi.fn();
    const { screen } = await renderSections({
      canRead: true,
      files: [file],
      sections: parsedSections,
      readResume,
    });

    await expect
      .element(screen.getByRole("heading", { name: "Resume details" }))
      .toBeInTheDocument();
    await expect
      .element(
        screen.getByRole("button", {
          name: /^Try again$/,
        }),
      )
      .not.toBeInTheDocument();
    expect(readResume).not.toHaveBeenCalled();
  });

  it("shows orphan reference links and preserves their notes", async () => {
    const { screen } = await renderSections({
      sections: { learningHistory: [], references: [] },
      addManualLink: true,
      manualLinkNote: "answered call back",
    });

    await expect
      .element(screen.getByRole("heading", { name: "References" }))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText("Manual Diligence reference"))
      .toBeInTheDocument();
    const noteButton = screen.getByRole("button", {
      name: /Open note for Manual/,
    });
    await expect.element(noteButton).toBeInTheDocument();
    await noteButton.click();
    await expect
      .element(
        screen.getByRole("textbox", {
          name: "What Manual Diligence reference said",
        }),
      )
      .toHaveValue("answered call back");
  });

  it.each(["single", "pending", "undefined"] as const)(
    "does not offer a read control when the %s role gate is closed",
    async () => {
      const file = {
        path: "1/resumes/1/current.pdf",
        filename: "current.pdf",
        uploaded_at: "2026-11-15T12:00:00.000Z",
        uploaded_by: 7,
        mime_type: "application/pdf",
        size: 10,
      };
      const readResume = vi.fn();
      const { screen } = await renderSections({
        canRead: false,
        fixtureRecord: { id: 1 } as ShidduchSummary,
        files: [file],
        sections: { learningHistory: [], references: [] },
        readResume,
      });

      await expect
        .element(screen.getByRole("heading", { name: "Resume details" }))
        .toBeInTheDocument();
      await expect
        .element(
          screen.getByRole("button", {
            name: /^Try again$/,
          }),
        )
        .not.toBeInTheDocument();
      expect(readResume).not.toHaveBeenCalled();
    },
  );

  it("does not offer a read for a file pending deletion", async () => {
    const file = {
      path: "1/resumes/1/pending-read.pdf",
      filename: "pending-read.pdf",
      uploaded_at: "2026-11-15T12:00:00.000Z",
      uploaded_by: 7,
      mime_type: "application/pdf",
      size: 10,
    };
    pendingResumeFileDeletes.clear();
    window.localStorage.clear();
    await rememberPendingResumeFileDelete({
      resumeId: 9001,
      file,
      deadline: Date.now() + 10_000,
    });

    const readResume = vi.fn();
    const { screen } = await renderSections({
      canRead: true,
      fixtureRecord: { id: 1 } as ShidduchSummary,
      files: [file],
      sections: { learningHistory: [], references: [] },
      withLinks: false,
      readResume,
    });

    await expect
      .element(
        screen.getByRole("button", {
          name: /^Try again$/,
        }),
      )
      .not.toBeInTheDocument();
    expect(readResume).not.toHaveBeenCalled();
    pendingResumeFileDeletes.clear();
    window.localStorage.clear();
  });
});
