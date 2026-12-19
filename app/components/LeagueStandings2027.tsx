"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

type Club = { id: number; name: string; logo_url: string | null };
type Standing = Club & {
  played: number;
  won: number;
  drawn: number;
  lost: number;
  scored: number;
  conceded: number;
  points: number;
};

function rowColor(competition: "premier" | "serie_b", index: number, count: number) {
  if (index === 0) return "bg-green-900 text-white";
  if (competition === "serie_b" && index === 1) return "bg-green-200 text-green-950";
  if (competition === "premier" && index >= count - 2) return "bg-red-800 text-white";
  return "";
}

export default function LeagueStandings2027({
  competition,
}: {
  competition: "premier" | "serie_b";
}) {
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
        supabase.from("fz_competition_teams").select("teams(id, name, logo_url)")
          .eq("season_id", season.data.id).eq("competition_id", competition)
          .overrideTypes<Array<{ teams: Club | null }>, { merge: false }>(),
        supabase.from("fz_matches").select("home_team_id, away_team_id, home_goals, away_goals")
          .eq("season_id", season.data.id).eq("competition_id", competition).eq("status", "final"),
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
  }, [competition]);

  const hasResults = standings?.some((club) => club.played > 0);

  return (
    <section className="mb-10 overflow-hidden rounded-3xl border border-zinc-800 bg-zinc-900 text-white">
      <h2 className="px-5 py-4 text-xl font-bold">Classificação · Temporada 3</h2>
      {error && <p role="alert" className="px-5 pb-4 text-red-400">Não foi possível carregar a classificação. Atualize a página para tentar novamente.</p>}
      {!error && standings === null && <p role="status" className="px-5 pb-4 text-zinc-400">Carregando clubes…</p>}
      {standings && (standings.length === 0 ? <p className="px-5 pb-4 text-zinc-400">Nenhum clube inscrito.</p> : (
        <div className="overflow-x-auto">
          <table className="w-full text-left text-base tabular-nums">
            <thead className="bg-zinc-950 text-zinc-200">
              <tr>
                <th scope="col" className="px-4 py-3">Pos.</th>
                <th scope="col" className="px-5 py-3">Clube</th>
                {["PTS", "J", "V", "E", "D", "GP", "GC", "SG"].map((label) => (
                  <th scope="col" key={label} className="px-3 py-3">{label}</th>
          
      ))}
            </tr>
          </thead>
          <tbody>
            {standings.map((club, index) => (
              <tr key={club.id} className={`border-t border-zinc-800 ${rowColor(competition, index, standings.length)}`}>
                <td className="px-4 py-3">{hasResults ? index + 1 : "—"}</td>
                <th scope="row" className="whitespace-nowrap px-5 py-3 font-semibold">
                  <Link href={`/teams/${club.id}`} className="inline-flex items-center gap-3 text-inherit hover:underline">
                    {club.logo_url && <img src={club.logo_url} alt="" width={32} height={32} className="size-8 shrink-0 object-contain" />}
                    {club.name}
                  </Link>
                </th>
                <td className="px-3 py-3 font-bold">{club.points}</td>
                <td className="px-3 py-3">{club.played}</td>
                <td className="px-3 py-3">{club.won}</td>
                <td className="px-3 py-3">{club.drawn}</td>
                <td className="px-3 py-3">{club.lost}</td>
                <td className="px-3 py-3">{club.scored}</td>
                <td className="px-3 py-3">{club.conceded}</td>
                <td className="px-3 py-3">{club.scored - club.conceded}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      ))}
      <section aria-label="Premiação da temporada" className="border-t border-zinc-800 px-5 py-6">
        <h2 className="text-xl font-bold">Premiação · {competition === "serie_b" ? "Série B" : "Série A"}</h2>
        <p className="mt-2 text-sm text-zinc-300">Por partida: 650 mil de participação, mais 350 mil por vitória ou 200 mil por empate.</p>
        <h3 className="mb-3 mt-5 font-bold text-emerald-300">Classificação final — {competition === "serie_b" ? "14 equipes" : "16 equipes"}</h3>
        <div className="overflow-x-auto rounded-xl border border-zinc-800">
          <table className="w-full text-sm tabular-nums">
            <thead className="bg-zinc-950 text-zinc-200"><tr>
              <th scope="col" className="px-4 py-3 text-left">Posição</th>
              <th scope="col" className="px-4 py-3 text-right">Premiação</th>
              {competition === "serie_b" && <>
                <th scope="col" className="px-4 py-3 text-right">Bônus de acesso</th>
                <th scope="col" className="px-4 py-3 text-right">Total</th>
              </>}
            </tr></thead>
            <tbody>
              {[
                ["1º — Campeão", 40, 50],
                ["2º — Vice-campeão", 35, 50],
                ["3º lugar", 32, 0],
                ["4º lugar", 27, 0],
                ["5º ao 12º lugar", 23, 0],
                [competition === "serie_b" ? "13º ao 14º lugar" : "13º ao 16º lugar", 19, 0],
              ].map(([label, amount, bonus]) => <tr key={String(label)} className="border-t border-zinc-800">
                <th scope="row" className="px-4 py-3 text-left font-semibold">{label}</th>
                <td className="px-4 py-3 text-right">{amount} M</td>
                {competition === "serie_b" && <>
                  <td className="px-4 py-3 text-right text-emerald-300">{Number(bonus) > 0 ? "+" + bonus + " M" : "—"}</td>
                  <td className="px-4 py-3 text-right font-bold">{Number(amount) + Number(bonus)} M</td>
                </>}
              </tr>)}
            </tbody>
          </table>
        </div>
        <p className="mt-3 text-sm text-zinc-400">Pagamento pela classificação final{competition === "serie_b" ? " e pelo acesso" : ""} ao encerramento da competição.</p>
      </section>
    </section>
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
