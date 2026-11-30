import LeagueStandings2027 from "@/app/components/LeagueStandings2027";

export default function SerieBPage() {
  return (
    <main className="mx-auto max-w-6xl space-y-6 px-4 py-8 md:px-8">
      <header>
        <p className="text-sm font-semibold text-green-400">Temporada 3 · FM27</p>
        <h1 className="mt-1 text-3xl font-black md:text-4xl">FriendZone Série B</h1>
      </header>
      <LeagueStandings2027 competition="serie_b" />
    </main>
  );
}
