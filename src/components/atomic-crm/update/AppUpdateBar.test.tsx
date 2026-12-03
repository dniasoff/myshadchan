import { describe, expect, it, vi } from "vitest";

import {
  fetchDeployedVersion,
  getShortBuildCommitSha,
  hasUnsavedNoteText,
  isNewerVersion,
  prepareForUpdate,
} from "./appVersion";

describe("app version checks", () => {
  it("only treats a verified different commit as a new version", () => {
    expect(isNewerVersion(null, "current")).toBe(false);
    expect(isNewerVersion({ commitSha: "" }, "current")).toBe(false);
    expect(isNewerVersion({ commitSha: "current" }, "current")).toBe(false);
    expect(isNewerVersion({ commitSha: "next" }, "current")).toBe(true);
  });

  it("shows a short build version and a safe local fallback", () => {
    expect(getShortBuildCommitSha()).toMatch(/^(\w{7}|unavailable)$/);
  });

  it("detects changed note text before allowing a reload", () => {
    const root = document.createElement("div");
    const note = document.createElement("textarea");
    root.append(note);

    expect(hasUnsavedNoteText(root)).toBe(false);
    note.value = "Draft note";
    expect(hasUnsavedNoteText(root)).toBe(true);
    note.defaultValue = "Draft note";
    expect(hasUnsavedNoteText(root)).toBe(false);
  });

  it("reads the deployed version without allowing a cached response", async () => {
    const fetchMock = vi
      .fn()
      .mockResolvedValue(
        new Response(JSON.stringify({ commitSha: "remote" }), { status: 200 }),
      );
    vi.stubGlobal("fetch", fetchMock);

    await expect(fetchDeployedVersion()).resolves.toEqual({
      commitSha: "remote",
    });
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringMatching(/^\/version\.json\?check=\d+$/),
      expect.objectContaining({ cache: "no-store" }),
    );

    vi.unstubAllGlobals();
  });

  it("keeps the current service worker when an update check fails", async () => {
    const update = vi.fn().mockRejectedValue(new Error("offline"));
    const unregister = vi.fn();
    const getRegistration = vi
      .spyOn(navigator.serviceWorker, "getRegistration")
      .mockResolvedValue({ update, unregister } as never);

    await expect(prepareForUpdate()).resolves.toBe(false);
    expect(getRegistration).toHaveBeenCalledOnce();
    expect(update).toHaveBeenCalledOnce();
    expect(unregister).not.toHaveBeenCalled();

    getRegistration.mockRestore();
  });

  it("does not report success when the waiting worker never activates", async () => {
    vi.useFakeTimers();
    const update = vi.fn().mockResolvedValue(undefined);
    const postMessage = vi.fn();
    const getRegistration = vi
      .spyOn(navigator.serviceWorker, "getRegistration")
      .mockResolvedValue({
        update,
        waiting: { postMessage },
      } as never);

    const prepared = prepareForUpdate();
    await vi.advanceTimersByTimeAsync(3000);

    await expect(prepared).resolves.toBe(false);
    expect(postMessage).toHaveBeenCalledWith({ type: "SKIP_WAITING" });

    getRegistration.mockRestore();
    vi.useRealTimers();
  });
});
