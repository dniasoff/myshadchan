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

export const prepareForUpdate = async () => {
  if (!("serviceWorker" in navigator)) return;

  const registration = await navigator.serviceWorker.getRegistration();
  if (!registration) return;

  await registration.update().catch(() => undefined);
  await registration.unregister().catch(() => false);
};
