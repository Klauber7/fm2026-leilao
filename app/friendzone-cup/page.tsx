import CompetitionHonors from "@/app/components/CompetitionHonors";
import CupBracket from "./CupBracket";

export default function FriendZoneCupPage() {
  return (
    <main className="min-h-screen bg-[#080c18] px-4 py-8 text-white md:px-8">
      <div className="mx-auto max-w-[1800px]">
        <h1 className="mb-8 text-center text-3xl font-black md:text-5xl">🏆 FriendZone Cup FZ</h1>
        <CompetitionHonors competition="friendzone_cup" />
        <section className="mb-8 rounded-2xl border border-amber-500/40 bg-[#0b1830] p-5 md:p-7">
          <h2 className="text-lg font-bold text-amber-300">Artilharia da Temporada 2</h2>
          <p className="mt-2 text-sm text-slate-200">
            Grêmio FZ e Nacional de Patos FZ dividiram a artilharia. Cada clube recebeu 1,5 milhão.
          </p>
        </section>
        <h2 className="mb-5 text-center text-2xl font-black">Chaveamento 2026 — 20 clubes — Ida e Volta</h2>
        <CupBracket />
      </div>
    </main>
  );
}
