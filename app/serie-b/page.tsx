"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

type Club = { id: number; name: string };
type Standing = Club & {
  played: number;
  won: number;
  drawn: number;
  lost: number;
  scored: number;
  conceded: number;
  points: number;
};

export default function SerieBPage() {
  const [standings, setStandings] = useState<Standing[] | null>(null);
  const [error, setError] = useState(false);

  useEffect(() => {
    let active = true;

    async function load() {
      const season = await supabase.from("fz_seasons").select("id").eq("year", 2027).single();
      if (!active) return;
      if (season.error) {
        setError(true);
        return;
      }

      const [entries, matches] = await Promise.all([
        supabase.from("fz_competition_teams").select("teams(id, name)")
          .eq("season_id", season.data.id).eq("competition_id", "serie_b")
          .overrideTypes<Array<{ teams: Club | null }>, { merge: false }>(),
        supabase.from("fz_matches").select("home_team_id, away_team_id, home_goals, away_goals")
          .eq("season_id", season.data.id).eq("competition_id", "serie_b").eq("status", "final"),
      ]);
      if (!active) return;
      if (entries.error || matches.error) {
        setError(true);
        return;
      }

      const rows = new Map<number, Standing>();
      for (const { teams: club } of entries.data) {
        if (club) rows.set(club.id, {
          ...club, played: 0, won: 0, drawn: 0, lost: 0, scored: 0, conceded: 0, points: 0,
        });
      }

      for (const match of matches.data) {
        const home = rows.get(match.home_team_id);
        const away = rows.get(match.away_team_id);
        const { home_goals: homeGoals, away_goals: awayGoals } = match;
        if (!home || !away || homeGoals == null || awayGoals == null) continue;
        recordResult(home, homeGoals, awayGoals);
        recordResult(away, awayGoals, homeGoals);
      }

      setStandings([...rows.values()].sort((a, b) =>
        b.points - a.points || b.won - a.won ||
        (b.scored - b.conceded) - (a.scored - a.conceded) ||
        b.scored - a.scored || a.name.localeCompare(b.name, "pt-BR")
      ));
    }

    void load();
    return () => { active = false; };
  }, []);

  const hasResults = standings?.some((club) => club.played > 0);
  return (
    <main className="mx-auto max-w-6xl space-y-6 px-4 py-8 md:px-8">
      <header>
        <p className="text-sm font-semibold text-green-400">Temporada 3 · FM27</p>
        <h1 className="mt-1 text-3xl font-black md:text-4xl">FriendZone Série B</h1>
      </header>
      {error && <p role="alert" className="text-red-400">Não foi possível carregar a Série B. Atualize a página para tentar novamente.</p>}
      {!error && standings === null && <p role="status" className="text-zinc-400">Carregando clubes…</p>}
      {standings && (
        <section className="overflow-hidden rounded-3xl border border-zinc-800 bg-zinc-900">
          <h2 className="px-5 py-4 text-xl font-bold">{hasResults ? "Classificação" : "Clubes inscritos"}</h2>
          {standings.length === 0 ? <p className="px-5 pb-4 text-zinc-400">Nenhum clube inscrito.</p> : (
            <div className="overflow-x-auto">
              <table className="w-full text-left text-sm">
                <thead className="bg-zinc-950 text-zinc-400">
                  <tr>
                    {hasResults && <th scope="col" className="px-4 py-3">Pos.</th>}
                    <th scope="col" className="px-5 py-3">Clube</th>
                    {hasResults && ["PTS", "J", "V", "E", "D", "GP", "GC", "SG"].map((label) => (
                      <th scope="col" key={label} className="px-3 py-3">{label}</th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {standings.map((club, index) => (
                    <tr key={club.id} className="border-t border-zinc-800">
                      {hasResults && <td className="px-4 py-3">{index + 1}</td>}
                      <th scope="row" className="whitespace-nowrap px-5 py-3 font-semibold">
                        <Link href={`/teams/${club.id}`} className="hover:text-green-400 hover:underline">{club.name}</Link>
                      </th>
                      {hasResults && <>
                        <td className="px-3 py-3 font-bold text-green-400">{club.points}</td>
                        <td className="px-3 py-3">{club.played}</td>
                        <td className="px-3 py-3">{club.won}</td>
                        <td className="px-3 py-3">{club.drawn}</td>
                        <td className="px-3 py-3">{club.lost}</td>
                        <td className="px-3 py-3">{club.scored}</td>
                        <td className="px-3 py-3">{club.conceded}</td>
                        <td className="px-3 py-3">{club.scored - club.conceded}</td>
                      </>}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>
      )}
    </main>
  );
}

function recordResult(club: Standing, goalsFor: number, goalsAgainst: number) {
  club.played++;
  club.scored += goalsFor;
  club.conceded += goalsAgainst;

  if (goalsFor > goalsAgainst) {
    club.won++;
    club.points += 3;
  } else if (goalsFor === goalsAgainst) {
    club.drawn++;
    club.points++;
  } else {
    club.lost++;
  }
}
