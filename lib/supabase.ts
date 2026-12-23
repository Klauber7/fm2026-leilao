import { createClient } from "@supabase/supabase-js";
import { readActiveTeamId, hasActiveTeamChanged } from "./active-president-team";
export { readActiveTeamId, setActiveTeamId } from "./active-president-team";

const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL!;
const supabaseAnonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!;
export const supabase = createClient(supabaseUrl, supabaseAnonKey, {
  global: {
    fetch: (input, init) => {
      const active = readActiveTeamId();
      const url = new URL(typeof input === "string" ? input : input instanceof URL ? input.href : input.url);
      const isRest = url.origin === new URL(supabaseUrl).origin && url.pathname.startsWith("/rest/v1/");
      // Do not send a request from a stale club's screen after another tab
      // switches. That tab will reload before it can act as the new club.
      if (isRest && hasActiveTeamChanged()) {
        return Promise.reject(new Error("A equipe ativa mudou. Recarregue a página."));
      }
      if (active && isRest) {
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
