"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";
import CompetitionScorers from "@/app/components/CompetitionScorers";
import CompetitionHonors from "@/app/components/CompetitionHonors";
import ChampionsBracket from "./ChampionsBracket";

type Club = { id: number; name: string; logo_url: string | null };
type Match = { id: number; bracket_slot: number | null; round_number: number | null; home_team_id: number; away_team_id: number; home_goals: number | null; away_goals: number | null };
type Standing = Club & { played: number; wins: number; draws: number; losses: number; gf: number; ga: number; points: number };
const groupLabels = ["A", "B", "C", "D", "E", "F"];
const sortStandings = (a: Standing, b: Standing) => b.points - a.points || b.wins - a.wins || (b.gf - b.ga) - (a.gf - a.ga) || b.gf - a.gf || a.name.localeCompare(b.name, "pt-BR");

function ClubLink({ club }: { club: Club | undefined }) {
  if (!club) return <span>Clube a definir</span>;
  return <Link href={`/teams/${club.id}`} className="inline-flex items-center gap-2 font-semibold hover:underline">
    {club.logo_url && <img src={club.logo_url} alt="" className="h-6 w-6 shrink-0 object-contain" />}
    {club.name}
  </Link>;
}

export default function ChampionsLeaguePage() {
  const [clubs, setClubs] = useState<Club[]>([]);
  const [matches, setMatches] = useState<Match[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  useEffect(() => {
    let active = true;
    async function load() {
      const season = await supabase.from("fz_seasons").select("id").eq("year", 2027).single();
      if (!active) return;
      if (season.error) { setError("Não foi possível carregar a temporada."); setLoading(false); return; }
      const [entries, results] = await Promise.all([
        supabase.from("fz_competition_teams").select("teams(id,name,logo_url)").eq("season_id", season.data.id).eq("competition_id", "champions_cup").overrideTypes<Array<{ teams: Club | null }>, { merge: false }>(),
        supabase.from("fz_matches").select("id,bracket_slot,round_number,home_team_id,away_team_id,home_goals,away_goals").eq("season_id", season.data.id).eq("competition_id", "champions_cup").eq("status", "final").order("round_number").order("id"),
      ]);
      if (!active) return;
      if (entries.error || results.error) setError("Não foi possível carregar os resultados. Atualize a página.");
      else { setClubs(entries.data.flatMap(({ teams }) => teams ? [teams] : [])); setMatches(results.data as Match[]); }
      setLoading(false);
    }
    void load();
    return () => { active = false; };
  }, []);
  const byId = new Map(clubs.map((club) => [club.id, club]));
  const groups = groupLabels.map((label, index) => {
    const games = matches.filter((match) => match.bracket_slot === index + 1);
    const standings = new Map<number, Standing>();
    for (const game of games) {
      for (const id of [game.home_team_id, game.away_team_id]) {
        const club = byId.get(id);
        if (club && !standings.has(id)) standings.set(id, { ...club, played: 0, wins: 0, draws: 0, losses: 0, gf: 0, ga: 0, points: 0 });
      }
      if (game.home_goals === null || game.away_goals === null) continue;
      for (const [id, gf, ga] of [[game.home_team_id,game.home_goals,game.away_goals],[game.away_team_id,game.away_goals,game.home_goals]]) {
        const row = standings.get(id);
        if (!row) continue;
        row.played++; row.gf += gf; row.ga += ga;
        if (gf > ga) { row.wins++; row.points += 3; } else if (gf === ga) { row.draws++; row.points++; } else row.losses++;
      }
    }
    return { label, games, standings: [...standings.values()].sort(sortStandings) };
  });
  const thirds = groups.flatMap((group) => group.standings[2] ? [{...group.standings[2], group: group.label}] : []).sort(sortStandings);
  return (
    <main className="min-h-screen bg-[#080c18] px-4 py-8 text-white md:px-8">
      <div className="mx-auto max-w-[1800px]">
        <h1 className="mb-8 text-center text-3xl font-black md:text-5xl">🏆 Champions Cup FZ</h1>
        <CompetitionHonors competition="champions_cup" />
        <CompetitionScorers competition="champions_cup" />
        <section aria-labelledby="champions-prizes" className="mb-8 rounded-2xl border border-sky-800/50 bg-[#0b1830] p-5 md:p-7">
          <h2 id="champions-prizes" className="mb-4 text-2xl font-black">Premiações da Champions</h2>
          <div className="grid gap-6 md:grid-cols-2">
            <div>
              <h3 className="mb-3 font-bold text-sky-200">Fase de grupos</h3>
              <dl className="divide-y divide-sky-950 rounded-xl bg-[#071120] px-4 text-sm">
                {[
                  ["Participação por jogo", "650 mil"],
                  ["Bônus por vitória", "+350 mil"],
                  ["Bônus por empate", "+200 mil"],
                ].map(([label, value]) => <div key={label} className="flex items-center justify-between gap-3 py-3"><dt>{label}</dt><dd className="font-bold tabular-nums">{value}</dd></div>)}
              </dl>
              <p className="mt-3 text-sm text-slate-300">Total por equipe: vitória 1 milhão, empate 850 mil, derrota 650 mil.</p>
            </div>
            <div>
              <h3 className="mb-3 font-bold text-sky-200">Classificação e mata-mata</h3>
              <dl className="divide-y divide-sky-950 rounded-xl bg-[#071120] px-4 text-sm">
                {[
                  ["Oitavas de final", "3 milhões"],
                  ["Quartas de final", "5 milhões"],
                  ["Semifinal", "16 milhões"],
                  ["Vice-campeão", "24 milhões"],
                  ["Campeão", "30 milhões"],
                  ["Artilheiro", "1,5 milhão"],
                ].map(([label, value]) => <div key={label} className="flex items-center justify-between gap-3 py-3"><dt>{label}</dt><dd className="font-bold tabular-nums">{value}</dd></div>)}
              </dl>
            </div>
          </div>
        </section>
        <section className="mb-8">
          <h2 className="mb-2 text-2xl font-black">Temporada 3 — Fase de grupos</h2>
          <p className="mb-5 text-sm text-slate-300">Seis grupos de cinco equipes. Os dois primeiros de cada grupo e os quatro melhores terceiros avançam às oitavas de final.</p>
          {loading && <p role="status">Carregando classificação...</p>}
          {error && <p role="alert" className="text-red-400">{error}</p>}
          {!loading && !error && matches.length === 0 && <p>Nenhuma partida registrada.</p>}
          {!loading && !error && matches.length > 0 && <>
            <div className="grid gap-5 xl:grid-cols-2">
              {groups.map((group) => <section key={group.label} className="overflow-hidden rounded-2xl border border-sky-800/50 bg-[#0b1830]">
                <h3 className="bg-sky-900/40 p-4 text-lg font-black">Grupo {group.label}</h3>
                <div className="overflow-x-auto">
                  <table className="w-full text-left text-sm tabular-nums">
                    <thead className="bg-[#071120] text-slate-300"><tr><th className="px-3 py-2">Pos.</th><th className="px-3 py-2">Clube</th>{["PTS","J","V","E","D","GP","GC","SG"].map((x) => <th key={x} className="px-2 py-2">{x}</th>)}</tr></thead>
                    <tbody>{group.standings.map((row, i) => <tr key={row.id} className={`border-t border-sky-950 ${i < 2 ? "bg-emerald-900/25" : ""}`}>
                      <td className="px-3 py-3">{i+1}</td><td className="whitespace-nowrap px-3 py-3"><ClubLink club={row} /></td>
                      {[row.points,row.played,row.wins,row.draws,row.losses,row.gf,row.ga,row.gf-row.ga].map((n,j) => <td key={j} className={`px-2 py-3 ${j===0?"font-bold":""}`}>{n}</td>)}
                    </tr>)}</tbody>
                  </table>
                </div>
                <details className="border-t border-sky-950 px-4 py-3">
                  <summary className="cursor-pointer font-semibold text-sky-200">Resultados ({group.games.length})</summary>
                  <div className="mt-3 space-y-2">
                    {group.games.map((game) => <div key={game.id} className="rounded-lg bg-[#071120] p-3 text-xs sm:text-sm"><p className="mb-2 text-slate-400">Rodada {game.round_number ?? "—"}</p><div className="grid grid-cols-[1fr_auto_1fr] items-center gap-2"><ClubLink club={byId.get(game.home_team_id)} /><strong>{game.home_goals} × {game.away_goals}</strong><div className="text-right"><ClubLink club={byId.get(game.away_team_id)} /></div></div></div>)}
                  </div>
                </details>
              </section>)}
            </div>
            <section className="mt-6 overflow-hidden rounded-2xl border border-sky-800/50 bg-[#0b1830]">
              <h3 className="bg-sky-900/40 p-4 text-lg font-black">Classificação dos terceiros colocados {matches.length < 60 ? "(provisória)" : "(fase de grupos concluída)"}</h3>
              <div className="divide-y divide-sky-950">{thirds.map((club,i) => <div key={club.id} className={`flex items-center gap-4 px-4 py-3 ${i<4?"bg-emerald-900/25":""}`}><span className="w-8">{i+1}º</span><ClubLink club={club} /><span className="ml-auto text-slate-300">Grupo {club.group} · {club.points} pts · SG {club.gf-club.ga}</span></div>)}</div>
            </section>
          </>}
        </section>
        <details className="mb-8 rounded-2xl border border-amber-500/40 bg-[#0b1830] p-5 md:p-7">
          <summary className="cursor-pointer text-lg font-bold text-amber-300">Histórico — Temporada 2 (2026)</summary>
          <p className="my-4 text-sm text-slate-200">Nacional de Patos FZ recebeu 1,5 milhão pelo prêmio de artilheiro.</p>
          <h2 className="mb-5 text-center text-2xl font-black">Chaveamento 2026 — Ida e Volta</h2>
          <ChampionsBracket />
        </details>
      </div>
    </main>
  );
}
