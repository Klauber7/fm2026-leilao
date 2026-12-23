// Web Locks coordinates same-origin tabs atomically; locks are released when a tab closes.
export const MAX_PRESIDENT_TABS = 3;
export type TabLease = () => void;

export async function tryAcquirePresidentTab(
  userId: string,
  locks: LockManager = navigator.locks
): Promise<TabLease | null> {
  if (!locks) throw new Error("Web Locks unavailable");
  for (let slot = 0; slot < MAX_PRESIDENT_TABS; slot++) {
    const lease = await new Promise<TabLease | null>((resolve, reject) => {
      void locks.request(
        `fz-president-tab:${userId}:${slot}`,
        { mode: "exclusive", ifAvailable: true },
        (lock) => {
          if (!lock) {
            resolve(null);
            return;
          }
          return new Promise<void>((release) => {
            resolve(() => release());
          });
        }
      ).catch(reject);
    });
    if (lease) return lease;
  }
  return null;
}
