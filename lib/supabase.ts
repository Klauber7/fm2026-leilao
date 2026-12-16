import { createClient } from "@supabase/supabase-js";

const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL!;
const supabaseAnonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!;
const ACTIVE_TEAM_KEY = "fz-active-president-team";

export function readActiveTeamId(): number | null {
  if (typeof window === "undefined") return null;
  const value = sessionStorage.getItem(ACTIVE_TEAM_KEY);
  const id = Number(value);
  return Number.isSafeInteger(id) && id > 0 ? id : null;
}
export function setActiveTeamId(id: number | null) {
  if (typeof window === "undefined") return;
  if (id === null) sessionStorage.removeItem(ACTIVE_TEAM_KEY);
  else sessionStorage.setItem(ACTIVE_TEAM_KEY, String(id));
}

export const supabase = createClient(supabaseUrl, supabaseAnonKey, {
  global: {
    fetch: (input, init) => {
      const active = readActiveTeamId();
      const url = new URL(typeof input === "string" ? input : input instanceof URL ? input.href : input.url);
      if (active && url.origin === new URL(supabaseUrl).origin && url.pathname.startsWith("/rest/v1/")) {
        const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
        headers.set("x-client-info", "friendzone-web fz-team=" + active);
        return fetch(input, { ...init, headers });
      }
      return fetch(input, init);
    },
  },
});

// The database validates the active club against the authenticated user.
export async function activeTeamId(): Promise<number> {
  const selected = readActiveTeamId();
  if (selected !== null) return selected;
  const { data, error } = await supabase.rpc("get_active_president_team_id");
  return !error && Number(data) > 0 ? Number(data) : -1;
}
