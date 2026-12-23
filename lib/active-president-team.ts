// Supabase auth is shared by same-origin tabs, so the active club must be too.
export const ACTIVE_TEAM_KEY = "fz-active-president-team";
const NO_TEAM = "none";
let documentTeam: number | null | undefined;

function parseTeamId(value: string | null): number | null {
  const id = Number(value);
  return Number.isSafeInteger(id) && id > 0 ? id : null;
}

export function readSharedActiveTeamId(): number | null {
  if (typeof window === "undefined") return null;
  const shared = window.localStorage.getItem(ACTIVE_TEAM_KEY);
  // Migrate an existing tab on its next validated login; an explicit exit
  // must never fall back to a legacy tab's selection.
  return parseTeamId(shared ?? window.sessionStorage.getItem(ACTIVE_TEAM_KEY));
}

export function readActiveTeamId(): number | null {
  if (typeof window === "undefined") return null;
  // Pin requests to the displayed club until the document is reloaded.
  if (documentTeam === undefined) documentTeam = readSharedActiveTeamId();
  return documentTeam;
}

export function setActiveTeamId(id: number | null) {
  if (typeof window === "undefined") return;
  documentTeam = id;
  window.localStorage.setItem(ACTIVE_TEAM_KEY, id === null ? NO_TEAM : String(id));
  window.sessionStorage.removeItem(ACTIVE_TEAM_KEY);
}

// Leave the current document pinned to its old club until it unloads.
export function leaveActiveTeam() {
  if (typeof window === "undefined") return;
  readActiveTeamId();
  window.localStorage.setItem(ACTIVE_TEAM_KEY, NO_TEAM);
  window.sessionStorage.removeItem(ACTIVE_TEAM_KEY);
}

export function hasActiveTeamChanged(): boolean {
  return readActiveTeamId() !== readSharedActiveTeamId();
}

export function activeTeamRedirect(
  pathname: string,
  clubIds: number[],
  active: number | null
): "/choose-team" | "/dashboard" | null {
  const valid = active !== null && clubIds.includes(active);
  if (pathname === "/choose-team") return valid ? "/dashboard" : null;
  if (pathname === "/admin" || pathname.startsWith("/admin/")) return null;
  return clubIds.length > 1 && !valid ? "/choose-team" : null;
}
