"use client";

import Link from "next/link";
import { useCallback, useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

type Team = { id: number; name: string; budget: number | null; manager_id: string | null };
type Release = { id: string; team_id: number; player_name: string; refund: number; original_value: number; created_at: string };
const money = (value: number | null) => Number(value || 0).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });

export default function FullRefundReleasesPage() {
  const [teams, setTeams] = useState<Team[]>([]);
  const [releases, setReleases] = useState<Release[]>([]);
  const [userId, setUserId] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");

  const load = useCallback(async () => {
    try {
      const [auth, clubs, ledger] = await Promise.all([
        supabase.auth.getUser(),
        supabase.from("teams").select("id,name,budget,manager_id").order("name"),
        supabase.from("full_refund_releases").select("id,team_id,player_name,refund,original_value,created_at").order("created_at", { ascending: false }),
      ]);
      if (auth.error) throw auth.error;
      if (clubs.error) throw clubs.error;
      if (ledger.error) throw ledger.error;
      const uid = auth.data.user?.id || null;
      const allTeams = (clubs.data || []) as Team[];
      setUserId(uid);
      setTeams(allTeams);
      setReleases((ledger.data || []) as Release[]);
    } catch {
      setError("Não foi possível atualizar as dispensas. Recarregue a página para tentar novamente.");
    } finally { setLoading(false); }
  }, []);

  useEffect(() => { void Promise.resolve().then(load); }, [load]);


  return <main className="min-h-screen bg-zinc-950 px-5 py-10 text-white md:px-10">
    <div className="mx-auto max-w-7xl">
      <p className="text-sm font-black uppercase tracking-widest text-emerald-400">FriendZone League FM</p>
      <h1 className="mt-2 text-4xl font-black md:text-5xl">Dispensas</h1>
      <h2 className="mt-8 text-2xl font-black">Histórico de dispensas com reembolso</h2>
      <div className="mt-6 flex flex-wrap gap-3">
        <Link href="/bid" className="rounded-xl border border-zinc-700 px-5 py-3 font-bold hover:bg-zinc-800">Ver registros no BID</Link>
      </div>
      {!loading && <p className="mt-5 text-sm text-zinc-400">{releases.length} dispensas registradas no BID.</p>}
      {error && <p role="alert" className="mt-6 rounded-xl border border-red-500/30 bg-red-500/10 p-4 text-red-200">{error}</p>}
      {loading ? <p className="mt-10 text-zinc-400">Carregando equipes...</p> : <div className="mt-8 grid gap-5 md:grid-cols-2 xl:grid-cols-3">
        {teams.map((team) => {
          const teamReleases = releases.filter((item) => item.team_id === team.id);
          const receipt = teamReleases[0];
          if (!receipt) return null;
          const isOwner = userId !== null && team.manager_id === userId;
          return <section id={`equipe-${team.id}`} key={team.id} className={`scroll-mt-6 rounded-2xl border p-5 ${isOwner ? "border-emerald-500/60 bg-emerald-950/20" : "border-zinc-800 bg-zinc-900"}`}>
            <div className="flex items-start justify-between gap-3">
              <Link href={`/teams/${team.id}`} className="text-xl font-black hover:text-emerald-300">{team.name}</Link>
            </div>
            {receipt && <div className="mt-5">
              <p className="text-xs uppercase text-zinc-400">Última dispensa</p>
              <p className="mt-1 text-lg font-bold">{receipt.player_name}</p>
              <p className="mt-3 text-2xl font-black text-emerald-400">+ {money(receipt.refund)}</p>
              <p className="mt-2 text-sm text-zinc-400">Devolvido ao mercado · registrado no BID</p>
            </div>}
          </section>;
        })}
      </div>}
    </div>
  </main>;
}
