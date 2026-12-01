import { describe, expect, it } from "vitest";
import { render } from "vitest-browser-react";
import { CoreAdminContext, TestMemoryRouter } from "ra-core";
import { QueryClient } from "@tanstack/react-query";

import { testI18nProvider } from "../providers/commons/i18nProvider";
import type { CrmDataProvider } from "../providers/types";
import { HelpPage } from "./HelpPage";

const renderPage = async () =>
  render(
    <TestMemoryRouter initialEntries={["/help"]}>
      <CoreAdminContext
        dataProvider={{} as unknown as CrmDataProvider}
        i18nProvider={testI18nProvider}
        queryClient={new QueryClient()}
      >
        <HelpPage />
      </CoreAdminContext>
    </TestMemoryRouter>,
  );

describe("HelpPage", () => {
  it("shows the live workflow and the simple help sections", async () => {
    const screen = await renderPage();

    await expect
      .element(screen.getByRole("heading", { name: "How MyShadchan works" }))
      .toBeVisible();
    await expect.element(screen.getByText(/Documents/)).toBeInTheDocument();
    await expect
      .element(screen.getByText(/Move back one step/))
      .toBeInTheDocument();
    await expect
      .element(screen.getByText(/Type, Write with pen/))
      .toBeInTheDocument();
    await expect
      .element(
        screen.getByText(/WhatsApp text goes to Original resume and Resume/),
      )
      .toBeInTheDocument();
    await expect
      .element(screen.getByText(/WhatsApp picture goes to Photo/))
      .toBeInTheDocument();
  });

  it("does not promise features that are not live", async () => {
    await renderPage();

    expect(document.body.textContent).not.toContain("Read this picture");
    expect(document.body.textContent).not.toContain(
      "Reference-calls-tab notes",
    );
    expect(document.body.textContent).not.toContain("?");
  });
});
