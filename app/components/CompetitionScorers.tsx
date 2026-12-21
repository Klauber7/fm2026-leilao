"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

type Club = { id: number; name: string; logo_url: string | null };
type Scorer = {
  player_id: number;
  player_name: string;
  team_id: number;
  goals: number;
  appearances: number;
  assists: number;
  teams: Club | null;
};

type Competition = "premier" | "serie_b" | "champions_cup";

export default function CompetitionScorers({ competition }: { competition: Competition }) {
  const [scorers, setScorers] = useState<Scorer[] | null>(null);
  const [error, setError] = useState(false);

  useEffect(() => {
    let active = true;
    async function load() {
      const season = await supabase.from("fz_seasons").select("id").eq("year", 2027).single();
      if (!active) return;
      if (season.error) { setError(true); return; }
      const result = await supabase.from("fz_competition_scorers")
        .select("player_id,player_name,team_id,goals,appearances,assists,teams(id,name,logo_url)")
        .eq("season_id", season.data.id)
        .eq("competition_id", competition)
        .order("goals", { ascending: false })
        .overrideTypes<Scorer[], { merge: false }>();
      if (!active) return;
      if (result.error) { setError(true); return; }
      setScorers([...result.data].sort((a, b) => b.goals - a.goals ||
        a.appearances - b.appearances || b.assists - a.assists ||
        a.player_name.localeCompare(b.player_name, "pt-BR")));
    }
    void load();
    return () => { active = false; };
  }, [competition]);

  const top = scorers?.slice(0, 3) ?? [];
  const tied = top.length === 3 ? scorers?.slice(3).filter(p => p.goals === top[2].goals) ?? [] : [];

  return (
    <section aria-label="Artilharia da competição" className="my-6 overflow-hidden rounded-2xl border border-amber-500/30 bg-[#0b1830] text-white">
      <header className="flex flex-wrap items-center justify-between gap-2 px-5 py-4">
        <h2 className="text-xl font-black text-amber-300">Artilharia · Temporada 3</h2>
        <span className="text-sm font-semibold text-slate-300">Top 3</span>
      </header>
      {error && <p role="alert" className="px-5 pb-4 text-red-300">Não foi possível carregar a artilharia.</p>}
      {!error && scorers === null && <p role="status" className="px-5 pb-4 text-slate-300">Carregando artilharia…</p>}
      {scorers?.length === 0 && <p className="px-5 pb-4 text-slate-300">Nenhum gol registrado.</p>}
      {top.length > 0 && (
        <>
          <div className="overflow-x-auto">
            <table className="w-full text-left text-sm tabular-nums">
              <thead className="bg-[#071120] text-slate-300"><tr>
                <th scope="col" className="px-4 py-3">Pos.</th>
                <th scope="col" className="px-4 py-3">Jogador / Clube</th>
                <th scope="col" className="px-4 py-3 text-right">Gols</th>
                <th scope="col" className="px-4 py-3 text-right">Jogos</th>
              </tr></thead>
              <tbody>{top.map((player, i) => (
                <tr key={player.player_id} className={`border-t border-slate-800 ${i === 0 ? "bg-amber-500/10" : ""}`}>
                  <td className="px-4 py-3 font-bold text-amber-300">{i+1}º</td>
                  <th scope="row" className="px-4 py-3 font-semibold">
                    <div className="flex items-center gap-3">
                      {player.teams?.logo_url && <img src={player.teams.logo_url} alt="" width={32} height={32} className="size-8 shrink-0 object-contain" />}
                      <div><span>{player.player_name}</span>
                        <Link href={`/teams/${player.team_id}`} className="block text-xs font-normal text-slate-300 hover:underline">{player.teams?.name ?? "Clube"}</Link></div>
                    </div>
                  </th>
                  <td className="px-4 py-3 text-right text-xl font-black text-amber-300">{player.goals}</td>
                  <td className="px-4 py-3 text-right text-slate-200">{player.appearances}</td>
                </tr>
              ))}</tbody>
            </table>
          </div>
          <p className="px-5 py-3 text-xs text-slate-400">Desempate: menos jogos, mais assistências e ordem alfabética.</p>
          {tied.length > 0 && <p className="border-t border-slate-800 px-5 py-3 text-xs text-slate-300">Também com {top[2].goals} gols: {tied.map(p => p.player_name).join(", ")}.</p>}
        </>
      )}
    </section>
  );
}
