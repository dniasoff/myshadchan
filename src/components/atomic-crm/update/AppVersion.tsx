import { getShortBuildCommitSha } from "./appVersion";

export const AppVersion = () => (
  <div className="rounded-lg border bg-card px-4 py-3">
    <p className="text-sm font-medium">App version</p>
    <p className="mt-1 text-sm text-muted-foreground">
      Version {getShortBuildCommitSha()}
    </p>
  </div>
);
