import CompetitionScorers from "@/app/components/CompetitionScorers";
import LeagueStandings2027 from "@/app/components/LeagueStandings2027";

export default function SerieBPage() {
  return (
    <main className="mx-auto max-w-6xl space-y-6 px-4 py-8 md:px-8">
      <header>
        <p className="text-sm font-semibold text-emerald-700 dark:text-emerald-300">Temporada 3 · FM27</p>
        <h1 className="mt-1 text-3xl font-black md:text-4xl">FriendZone Série B</h1>
      </header>
      <section className="rounded-2xl border border-amber-500/40 bg-[#0b1830] p-5 md:p-7">
        <h2 className="text-2xl font-black text-amber-300">Hall da Fama</h2>
        <div className="mt-5 rounded-xl bg-[#071120] p-4 text-white">
          <h3 className="font-bold">Temporada 3</h3>
          <p className="mt-3 text-sm text-slate-300">Campeão —</p>
          <p className="text-sm text-slate-300">Vice-campeão —</p>
        </div>
      </section>
      <LeagueStandings2027 competition="serie_b" />
        <CompetitionScorers competition="serie_b" />
    </main>
  );
}
