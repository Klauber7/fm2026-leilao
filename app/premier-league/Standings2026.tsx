"use client";

import { useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

type Standing = {
  season_id: number;
  team_id: number;
  team_name: string;
  games: number;
  wins: number;
  draws: number;
  losses: number;
  goals_for: number;
  goals_against: number;
  goal_difference: number;
  points: number;
};
type Club = { id: number; name: string; logo_url: string | null };

// Official final order from the Football Manager save, including its tiebreaks.
const finalOrder = [31, 21, 24, 26, 36, 28, 27, 25, 1, 22, 30, 37, 38, 29, 34, 35, 39, 23, 32, 33];

export default function Standings2026() {
  const [rows, setRows] = useState<Standing[]>([]);
  const [clubs, setClubs] = useState<Club[]>([]);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    let alive = true;
    async function load() {
      const [season, teamResponse] = await Promise.all([
        supabase.from("fz_seasons").select("id").eq("year", 2026).maybeSingle(),
        supabase.from("teams").select("id, name, logo_url"),
      ]);
      if (!alive) return;
      if (season.error || teamResponse.error || !season.data) {
        setError("Não foi possível carregar as temporadas. Tente atualizar a página.");
        setLoading(false);
        return;
      }
      const table = await supabase.from("fz_premier_standings").select("*").eq("season_id", season.data.id);
      if (!alive) return;
      if (table.error) {
        setError("Não foi possível carregar a classificação.");
      } else {
        setRows((table.data || []) as Standing[]);
        setClubs((teamResponse.data || []) as Club[]);
      }
      setLoading(false);
    }
    void load();
    return () => { alive = false; };
  }, []);

  const club = (id: number) => clubs.find((t) => t.id === id);
  const standingsByTeam = new Map(rows.map((row) => [row.team_id, row]));
  const finalStandings = finalOrder.flatMap((id) => {
    const row = standingsByTeam.get(id);
    return row?.games === 38 ? [row] : [];
  });
  const isFinal = finalStandings.length === finalOrder.length;
  const ordered = isFinal ? finalStandings : rows.filter((row) => row.games > 0).sort((a, b) =>
    b.points - a.points || b.wins - a.wins ||
    b.goal_difference - a.goal_difference || b.goals_for - a.goals_for ||
    a.team_name.localeCompare(b.team_name, "pt-BR")
  );

  return (
    <section className="mb-14 space-y-7">
      <div className="overflow-hidden rounded-3xl border border-zinc-800 bg-zinc-900">
        <div className="border-b border-zinc-800 p-5 md:p-7">
          <p className="text-xs font-black uppercase tracking-widest text-green-400">Temporada 2026</p>
          <h2 className="mt-1 text-2xl font-black md:text-3xl">📊 {isFinal ? "Classificação final da Premier League" : "Classificação da Premier League"}</h2>
          <p className="mt-2 text-sm text-zinc-400">{isFinal ? "Temporada 2 · 38 rodadas" : "Tabela calculada automaticamente a partir dos resultados oficiais."}</p>
        </div>
        {loading ? <p className="p-6 text-zinc-400">Carregando classificação...</p> : error ? <p role="alert" className="p-6 text-red-400">{error}</p> : (
          <div className="overflow-x-auto">
            <table className="w-full min-w-[760px] text-left text-sm">
              <thead className="bg-zinc-950 text-xs uppercase text-zinc-400">
                <tr>{["#","Equipe","PTS","J","V","E","D","GP","GC","SG"].map((x) => <th key={x} className="px-3 py-4 first:pl-5">{x}</th>)}</tr>
              </thead>
              <tbody>{ordered.map((r, i) => (
                <tr key={r.team_id} className="border-t border-zinc-800">
                  <td className="py-3 pl-5 pr-3 text-zinc-400">{i + 1}</td>
                  <td className="px-3 py-3 font-bold"><span className="flex items-center gap-3">{club(r.team_id)?.logo_url && <img src={club(r.team_id)!.logo_url!} alt="" className="h-7 w-7 object-contain" />}{r.team_name}</span></td>
                  {[r.points,r.games,r.wins,r.draws,r.losses,r.goals_for,r.goals_against,r.goal_difference].map((n,j) => <td key={j} className={"px-3 py-3 tabular-nums " + (j===0 ? "font-black text-green-400" : "")}>{n}</td>)}
                </tr>
              ))}</tbody>
            </table>
            {ordered.length === 0 && <p className="p-6 text-zinc-400">Nenhuma equipe encontrada.</p>}
          </div>
        )}
      </div>
    </section>
  );
}
