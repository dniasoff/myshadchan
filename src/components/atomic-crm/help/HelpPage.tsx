import { useIsMobile } from "@/hooks/use-mobile";

import MobileHeader from "../layout/MobileHeader";
import { HELP_SECTIONS, type HelpSection } from "./helpCopy";

const HelpSectionView = ({ section }: { section: HelpSection }) => (
  <section className="rounded-2xl border bg-card p-5 shadow-sm sm:p-6">
    <h2 className="font-display text-xl font-bold tracking-tight">
      {section.title}
    </h2>
    <ol className="mt-4 space-y-3 text-sm leading-6 text-foreground/90">
      {section.items.map((item) => (
        <li key={item} className="flex gap-3">
          <span className="mt-2 size-1.5 shrink-0 rounded-full bg-primary" />
          <span>{item}</span>
        </li>
      ))}
    </ol>
  </section>
);

export const HelpPage = () => {
  const isMobile = useIsMobile();

  return (
    <>
      {isMobile ? (
        <MobileHeader>
          <h1 className="text-xl font-semibold">How MyShadchan works</h1>
        </MobileHeader>
      ) : null}
      <div
        className={
          isMobile
            ? "space-y-6 pb-8"
            : "mx-auto mt-10 w-full max-w-4xl space-y-8 px-6 pb-16"
        }
      >
        {!isMobile ? (
          <h1 className="font-display text-[2rem] font-bold tracking-tight">
            How MyShadchan works
          </h1>
        ) : null}
        <p className="max-w-3xl text-sm leading-6 text-muted-foreground">
          This page explains what each part of MyShadchan does.
        </p>
        {HELP_SECTIONS.map((section) => (
          <HelpSectionView key={section.title} section={section} />
        ))}
      </div>
    </>
  );
};

HelpPage.path = "/help";
