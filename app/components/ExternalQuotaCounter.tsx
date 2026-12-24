"use client";

import { useCallback, useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

export type ExternalQuota = { enabled: boolean; window_id?: number; completed: number; leading: number; used: number; limit: number };
export const EXTERNAL_LIMIT_MESSAGE = "Você atingiu o limite de 3 contratações no mercado externo nesta janela (incluindo leilões que está liderando).";

export function useExternalQuota() {
  const [quota, setQuota] = useState<ExternalQuota | null>(null);
  const refresh = useCallback(async () => {
    try {
      const { data: session } = await supabase.auth.getSession();
      if (!session.session) { setQuota(null); return; }
      const { data, error } = await supabase.rpc("get_external_market_quota");
      if (!error) setQuota(data as ExternalQuota | null);
    } catch { /* The database remains authoritative if the connection is unavailable. */ }
  }, []);
  useEffect(() => {
    void refresh();
    const timer = window.setInterval(() => { if (!document.hidden) void refresh(); }, 10000);
    window.addEventListener("focus", refresh);
    return () => { window.clearInterval(timer); window.removeEventListener("focus", refresh); };
  }, [refresh]);
  return { quota, refresh, full: Boolean(quota?.enabled && quota.used >= quota.limit) };
}

export function ExternalQuotaCounter({ quota }: { quota: ExternalQuota | null }) {
  if (!quota?.enabled) return null;
  const full = quota.used >= quota.limit;
  return (
    <div className={`my-3 rounded-xl border p-3 text-sm ${full ? "border-amber-500/40 bg-amber-950/30 text-amber-200" : "border-zinc-700 bg-zinc-900 text-zinc-200"}`} role="status">
      <strong>Mercado externo: {quota.used}/{quota.limit}</strong>
      <p className="mt-1">{quota.completed} concluída(s) · {quota.leading} em liderança · {Math.max(0, quota.limit - quota.used)} vaga(s) disponível(is)</p>
      {full && <p className="mt-1">{EXTERNAL_LIMIT_MESSAGE} Mercado interno continua liberado.</p>}
    </div>
  );
}
