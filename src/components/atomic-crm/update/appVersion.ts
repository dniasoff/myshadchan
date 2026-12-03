export type DeployedVersion = {
  commitSha: string;
};

const VERSION_POLL_INTERVAL_MS = 10 * 60 * 1000;

export const APP_VERSION_POLL_INTERVAL_MS = VERSION_POLL_INTERVAL_MS;

export const getBuildCommitSha = () => {
  const buildCommitSha =
    typeof __BUILD_COMMIT_SHA__ === "string" ? __BUILD_COMMIT_SHA__.trim() : "";
  // The e2e Vite mode has no deployment commit, but a stable local identity
  // lets the browser test exercise the real mismatch path. Normal local
  // development remains unverified and never shows an update bar.
  return buildCommitSha || (import.meta.env.MODE === "e2e" ? "e2e-build" : "");
};

export const getShortBuildCommitSha = () => {
  const commitSha = getBuildCommitSha();
  return commitSha ? commitSha.slice(0, 7) : "unavailable";
};

export const isNewerVersion = (
  deployedVersion: DeployedVersion | null,
  currentCommitSha = getBuildCommitSha(),
) =>
  Boolean(
    deployedVersion?.commitSha &&
    currentCommitSha &&
    deployedVersion.commitSha.trim() !== currentCommitSha.trim(),
  );

export const fetchDeployedVersion = async (
  signal?: AbortSignal,
): Promise<DeployedVersion | null> => {
  try {
    const response = await fetch(`/version.json?check=${Date.now()}`, {
      cache: "no-store",
      headers: { accept: "application/json" },
      signal,
    });
    if (!response.ok) return null;

    const body: unknown = await response.json();
    if (
      !body ||
      typeof body !== "object" ||
      !("commitSha" in body) ||
      typeof body.commitSha !== "string" ||
      !body.commitSha.trim()
    ) {
      return null;
    }

    return { commitSha: body.commitSha.trim() };
  } catch {
    // Missing version.json is expected in local FakeRest/dev environments.
    return null;
  }
};

export const hasUnsavedNoteText = (root: ParentNode = document) =>
  Array.from(root.querySelectorAll("textarea")).some(
    (textarea) => textarea.value !== textarea.defaultValue,
  );

const SERVICE_WORKER_ACTIVATION_TIMEOUT_MS = 3000;

const waitForControllerChange = () =>
  new Promise<boolean>((resolve) => {
    const finish = (activated: boolean) => {
      window.clearTimeout(timeoutId);
      navigator.serviceWorker.removeEventListener(
        "controllerchange",
        onControllerChange,
      );
      resolve(activated);
    };

    const onControllerChange = () => finish(true);
    navigator.serviceWorker.addEventListener(
      "controllerchange",
      onControllerChange,
    );
    const timeoutId = window.setTimeout(
      () => finish(false),
      SERVICE_WORKER_ACTIVATION_TIMEOUT_MS,
    );
  });

/**
 * Check for and activate the newest service worker without removing the
 * current one. A failed update check leaves the working worker in place so a
 * temporary network or browser error cannot take the app offline.
 */
export const prepareForUpdate = async (): Promise<boolean> => {
  if (!("serviceWorker" in navigator)) return true;

  try {
    const registration = await navigator.serviceWorker.getRegistration();
    if (!registration) return true;

    await registration.update();

    const waitingWorker = registration.waiting;
    if (waitingWorker) {
      const activation = waitForControllerChange();
      waitingWorker.postMessage({ type: "SKIP_WAITING" });
      // Do not reload until this page confirms that the new worker controls
      // it. A timeout is a failed update, not permission to reload the old
      // cache; importantly, the existing registration is never unregistered.
      if (!(await activation)) return false;
    }

    return true;
  } catch {
    return false;
  }
};

export const reloadApp = () => window.location.reload();
