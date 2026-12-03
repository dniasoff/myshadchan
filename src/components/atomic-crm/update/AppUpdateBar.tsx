import { useCallback, useEffect, useState } from "react";

import { Button } from "@/components/ui/button";

import {
  APP_VERSION_POLL_INTERVAL_MS,
  fetchDeployedVersion,
  hasUnsavedNoteText,
  isNewerVersion,
  prepareForUpdate,
} from "./appVersion";

export const AppUpdateBar = () => {
  const [updateReady, setUpdateReady] = useState(false);
  const [saveNoteFirst, setSaveNoteFirst] = useState(false);

  const checkForUpdate = useCallback(async () => {
    const deployedVersion = await fetchDeployedVersion();
    if (isNewerVersion(deployedVersion)) setUpdateReady(true);
  }, []);

  useEffect(() => {
    void checkForUpdate();

    const intervalId = window.setInterval(
      () => void checkForUpdate(),
      APP_VERSION_POLL_INTERVAL_MS,
    );
    const onFocus = () => void checkForUpdate();
    const onVisibilityChange = () => {
      if (document.visibilityState === "visible") void checkForUpdate();
    };

    window.addEventListener("focus", onFocus);
    document.addEventListener("visibilitychange", onVisibilityChange);
    return () => {
      window.clearInterval(intervalId);
      window.removeEventListener("focus", onFocus);
      document.removeEventListener("visibilitychange", onVisibilityChange);
    };
  }, [checkForUpdate]);

  if (!updateReady) return null;

  const update = async () => {
    if (hasUnsavedNoteText()) {
      setSaveNoteFirst(true);
      return;
    }

    await prepareForUpdate();
    window.location.reload();
  };

  return (
    <div
      role="status"
      className="sticky top-[var(--banner-h,0px)] z-40 flex min-h-11 items-center
        gap-3 border-b bg-muted px-4 py-2 text-sm sm:px-6"
    >
      <p className="min-w-0 flex-1">A new version is ready. Tap to update</p>
      <Button
        type="button"
        variant="outline"
        className="min-h-11 shrink-0 px-4 md:min-h-9"
        onClick={() => void update()}
      >
        Update
      </Button>
      {saveNoteFirst ? (
        <p className="text-sm text-muted-foreground">Save your note first</p>
      ) : null}
    </div>
  );
};
