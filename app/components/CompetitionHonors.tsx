"use client";

import { useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

type Competition = "premier" | "champions_cup" | "friendzone_cup" | "super_cup";
type Club = { id: number; name: string; logo_url: string | null };
type Honors = { champion_team_id: number; runner_up_team_id: number };
type SeasonHonors = Honors & { seasonNumber: number };
type History = { clubs: Club[]; honors: SeasonHonors[] };

const seasons = [{ number: 1, year: 2025 }, { number: 2, year: 2026 }] as const;

const premierSeasons = [...seasons, { number: 3, year: 2027 }] as const;

async function loadFinal(competition: Competition) {
  if (competition !== "champions_cup" && competition !== "friendzone_cup") return null;
  const table = competition === "champions_cup" ? "fz_champions_ties" : "fz_cup_ties";

  return supabase.from(table).select("winner_team_id, home_team_id, away_team_id")
    .eq("season_year", 2026).eq("phase", "FINAL").not("settled_at", "is", null).maybeSingle();
}

export default function CompetitionHonors({ competition }: { competition: Competition }) {
  const isPremier = competition === "premier";
  const includesCurrentSeason = isPremier || competition === "super_cup";
  const displayedSeasons = includesCurrentSeason ? premierSeasons : seasons;
  const [history, setHistory] = useState<History | null>(null);
  const [error, setError] = useState(false);

  useEffect(() => {
    let active = true;

    async function load() {
      try {
        const [seasonRows, hall, teams, final] = await Promise.all([
          supabase.from("fz_seasons").select("id, year").in("year", displayedSeasons.map(({ year }) => year)),
          supabase.from("fz_hall_of_fame").select("season_id, champion_team_id, runner_up_team_id").eq("competition_id", competition),
          supabase.from("teams").select("id, name, logo_url"),
          loadFinal(competition),
        ]);
        if (!active) return;
        if (seasonRows.error || hall.error || teams.error || final?.error) {
          setError(true);
          return;
        }

        const honors = displayedSeasons.flatMap<SeasonHonors>(({ number, year }) => {
          const season = seasonRows.data.find((row) => row.year === year);
          const official = hall.data.find((row) => row.season_id === season?.id);
          if (official) return [{ ...official, seasonNumber: number }];

          const tie = final?.data;
          if (year !== 2026 || !tie?.winner_team_id || !tie.home_team_id || !tie.away_team_id) return [];
          if (![tie.home_team_id, tie.away_team_id].includes(tie.winner_team_id)) return [];

          return [{
            seasonNumber: number,
            champion_team_id: tie.winner_team_id,
            runner_up_team_id: tie.winner_team_id === tie.home_team_id ? tie.away_team_id : tie.home_team_id,
          }];
        });
        setHistory({ clubs: teams.data, honors });
      } catch {
        if (active) setError(true);
      }
    }

    void load();
    return () => { active = false; };
  }, [competition, displayedSeasons]);

  return (
    <section className="mb-8 rounded-2xl border border-amber-500/40 bg-[#0b1830] p-5 md:p-7">
      <h2 className="text-2xl font-black text-amber-300">🏆 Hall da Fama</h2>
      {error ? <p role="alert" className="mt-4 text-slate-300">Não foi possível carregar o histórico.</p> :
        !history ? <p role="status" className="mt-4 text-slate-300">Carregando histórico...</p> : (
          <div className={`mt-5 grid gap-4 ${includesCurrentSeason ? "lg:grid-cols-3" : "lg:grid-cols-2"}`}>
            {displayedSeasons.map(({ number, year }) => {
              const result = history.honors.find((honor) => honor.seasonNumber === number);
              return (
                <div key={number} className="rounded-xl bg-[#071120] p-4">
                  <h3 className="font-bold">Temporada {number} {!isPremier && <span className="font-normal text-slate-300">· {year}</span>}</h3>
                  {result ? (
                    <div className="mt-4 grid gap-3 sm:grid-cols-2">
                      {([
                        ["🥇 Campeão", result.champion_team_id],
                        ["🥈 Vice-campeão", result.runner_up_team_id],
                      ] as const).map(([label, id]) => {
                        const club = history.clubs.find((team) => team.id === id);
                        const isOesteBrasilTitle = competition === "champions_cup" && number === 1
                          && label === "🥇 Campeão" && id === 39;
                        const clubName = isOesteBrasilTitle ? "Oeste Brasil" : club?.name;
                        return (
                          <div key={label} className="flex items-center gap-3">
                            {!isOesteBrasilTitle && club?.logo_url && <img src={club.logo_url} alt="" className="size-10 shrink-0 object-contain" />}
                            <div>
                              <p className="text-sm text-amber-300">{label}</p>
                              <p className="font-bold">{clubName ?? "Clube indisponível"}</p>
                            </div>
                          </div>
                        );
                      })}
                    </div>
                  ) : (
                    <p className="mt-3 text-sm text-slate-300">
                      {number === 1 ? "Sem resultado registrado." : "Campeão e vice a definir."}
                    </p>
                  )}
                </div>
              );
            })}
          </div>
        )}
    </section>
  );
}
