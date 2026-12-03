import { userEvent } from "vitest/browser";
import { render } from "vitest-browser-react";

import { AppUpdateBar } from "./AppUpdateBar";
import type * as AppVersionModule from "./appVersion";
import { prepareForUpdate, reloadApp } from "./appVersion";

const {
  fetchDeployedVersionMock,
  isNewerVersionMock,
  prepareForUpdateMock,
  reloadAppMock,
} = vi.hoisted(() => ({
  fetchDeployedVersionMock: vi.fn(),
  isNewerVersionMock: vi.fn(),
  prepareForUpdateMock: vi.fn(),
  reloadAppMock: vi.fn(),
}));

vi.mock("./appVersion", async (importOriginal) => {
  const actual = await importOriginal<typeof AppVersionModule>();
  return {
    ...actual,
    fetchDeployedVersion: fetchDeployedVersionMock,
    isNewerVersion: isNewerVersionMock,
    prepareForUpdate: prepareForUpdateMock,
    reloadApp: reloadAppMock,
  };
});

const renderReadyBar = async () => {
  fetchDeployedVersionMock.mockResolvedValue({ commitSha: "remote" });
  isNewerVersionMock.mockReturnValue(true);

  const screen = await render(<AppUpdateBar />);
  await expect
    .element(screen.getByText("A new version is ready. Tap to update"))
    .toBeVisible();
  return screen;
};

describe("AppUpdateBar", () => {
  beforeEach(() => {
    reloadAppMock.mockReset();
  });

  afterEach(() => {
    vi.restoreAllMocks();
    vi.clearAllMocks();
  });

  it("shows a retry message and does not reload when preparation fails", async () => {
    prepareForUpdateMock.mockResolvedValue(false);
    const screen = await renderReadyBar();

    await userEvent.click(screen.getByRole("button", { name: "Update" }));

    await expect
      .element(
        screen.getByText("Couldn't update. Check your internet and try again."),
      )
      .toBeVisible();
    expect(reloadApp).not.toHaveBeenCalled();
  });

  it("reloads only after service-worker preparation succeeds", async () => {
    prepareForUpdateMock.mockResolvedValue(true);
    const screen = await renderReadyBar();

    await userEvent.click(screen.getByRole("button", { name: "Update" }));

    expect(prepareForUpdate).toHaveBeenCalledOnce();
    expect(reloadApp).toHaveBeenCalledOnce();
  });
});
