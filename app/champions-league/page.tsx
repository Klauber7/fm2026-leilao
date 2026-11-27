import CompetitionHonors from "@/app/components/CompetitionHonors";
import ChampionsBracket from "./ChampionsBracket";

export default function ChampionsLeaguePage() {
  return (
    <main className="min-h-screen bg-[#080c18] px-4 py-8 text-white md:px-8">
      <div className="mx-auto max-w-[1800px]">
        <h1 className="mb-8 text-center text-3xl font-black md:text-5xl">🏆 Champions Cup FZ</h1>
        <CompetitionHonors competition="champions_cup" />
        <h2 className="mb-5 text-center text-2xl font-black">Chaveamento 2026 — Ida e Volta</h2>
        <ChampionsBracket />
      </div>
    </main>
  );
}
