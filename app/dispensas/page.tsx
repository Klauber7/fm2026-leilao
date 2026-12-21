"use client";

import { useCallback, useEffect, useState } from "react";
import { supabase, activeTeamId } from "@/lib/supabase";

type Team = { id: number; name: string; budget: number | null };
type Player = { id: number; name: string; position: string | null; value: number | null; drafted: boolean | null };
const money = (value: number | null) => Number(value || 0).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
const messages: Record<string, string> = {
  FULL_REFUND_ALREADY_USED: "Sua equipe já utilizou a dispensa de 100%.",
  NOT_AUTHENTICATED: "Entre novamente para confirmar a dispensa.",
  TEAM_NOT_FOUND: "Selecione sua equipe no menu.",
  PLAYER_NOT_FOUND: "Jogador não encontrado. Atualize a lista.",
  PLAYER_NOT_OWNED: "Este jogador não pertence à sua equipe.",
  DRAFT_PLAYER_LOCKED: "Este jogador tem vínculo protegido.",
  INVALID_PLAYER_VALUE: "O jogador não possui valor válido para reembolso.",
  PLAYER_ON_LOAN: "Resolva o empréstimo antes da dispensa.",
  PLAYER_IN_NEGOTIATION: "Encerre a negociação ou o leilão antes da dispensa.",
};

export default function FullRefundReleasesPage() {
  const [team, setTeam] = useState<Team | null>(null);
  const [players, setPlayers] = useState<Player[]>([]);
  const [remaining, setRemaining] = useState(0);
  const [selectedId, setSelectedId] = useState("");
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState("");
  const [receipt, setReceipt] = useState("");
  const selected = players.find((player) => String(player.id) === selectedId);

  const load = useCallback(async () => {
    setLoading(true);
    setError("");
    try {
      const auth = await supabase.auth.getUser();
      if (auth.error || !auth.data.user) {
        setTeam(null);
        setError("Entre na sua conta para acessar a dispensa de 100%.");
        return;
      }
      const id = await activeTeamId();
      const club = await supabase.from("teams").select("id,name,budget").eq("id", id)
        .eq("manager_id", auth.data.user.id).maybeSingle();
      if (club.error) throw club.error;
      if (!club.data) {
        setTeam(null);
        setError("Selecione sua equipe no menu para acessar a dispensa.");
        return;
      }
      const [squad, quota, used] = await Promise.all([
        supabase.from("players").select("id,name,position,value,drafted").eq("team_id", id).order("name"),
        supabase.from("full_refund_release_limits").select("allowance").eq("team_id", id).maybeSingle(),
        supabase.from("full_refund_releases").select("id", { count: "exact", head: true }).eq("team_id", id),
      ]);
      if (squad.error || quota.error || used.error) throw squad.error || quota.error || used.error;
      setTeam(club.data as Team);
      setPlayers(((squad.data || []) as Player[]).filter((player) => !player.drafted && Number(player.value) > 0));
      setRemaining(Math.max(0, Number(quota.data?.allowance ?? 0) - Number(used.count ?? 0)));
      setSelectedId("");
    } catch {
      setTeam(null);
      setRemaining(0);
      setError("Não foi possível carregar a dispensa. Recarregue a página.");
    } finally { setLoading(false); }
  }, []);

  useEffect(() => { void Promise.resolve().then(load); }, [load]);

  async function release() {
    if (!selected || remaining < 1 || submitting || loading) return;
    if (!window.confirm(`Dispensar ${selected.name}? O jogador voltará ao mercado e seu clube receberá ${money(selected.value)} (100%). A operação é definitiva.`)) return;
    setSubmitting(true);
    setError("");
    try {
      const result = await supabase.rpc("release_player_full_refund", { p_player_id: selected.id });
      if (result.error) throw result.error;
      setReceipt(`${result.data.player_name} dispensado. Crédito de ${money(result.data.refund)} registrado no BID.`);
      await load();
    } catch (failure) {
      const message = failure && typeof failure === "object" && "message" in failure ? String(failure.message) : "";
      if (message.includes("FULL_REFUND_ALREADY_USED")) await load();
      setError(Object.entries(messages).find(([code]) => message.includes(code))?.[1] || "Não foi possível confirmar a dispensa. Confira o BID antes de tentar novamente.");
    } finally { setSubmitting(false); }
  }

  return <main className="min-h-screen bg-zinc-950 px-5 py-10 text-white md:px-10">
    <div className="mx-auto max-w-3xl">
      <p className="text-sm font-black uppercase tracking-widest text-emerald-400">FriendZone League FM</p>
      <h1 className="mt-2 text-4xl font-black md:text-5xl">Dispensa 100%</h1>
      <p className="mt-3 text-zinc-300">Dispense um jogador do elenco e receba 100% do seu valor atual. A operação será registrada no BID.</p>
      {error && <p role="alert" className="mt-6 rounded-xl border border-red-500/30 bg-red-500/10 p-4 text-red-200">{error}</p>}
      {receipt && <p role="status" className="mt-6 rounded-xl border border-emerald-500/30 bg-emerald-500/10 p-4 text-emerald-300">{receipt}</p>}
      {loading ? <p className="mt-8 text-zinc-400">Carregando equipe...</p> : team && <section className="mt-8 rounded-2xl border border-zinc-800 bg-zinc-900 p-5">
        <h2 className="text-2xl font-black">{team.name}</h2>
        <p className="mt-2 text-zinc-400">Saldo: <span className="font-bold text-white">{money(team.budget)}</span></p>
        <p className="mt-3 font-bold text-emerald-400" aria-live="polite">{remaining} dispensa de 100% disponível</p>
        {remaining > 0 ? <div className="mt-6">
          <label htmlFor="release-player" className="mb-2 block font-bold">Jogador</label>
          <select id="release-player" className="w-full rounded-xl border border-zinc-700 bg-zinc-950 p-3"
            value={selectedId} disabled={submitting} onChange={(event) => setSelectedId(event.target.value)}>
            <option value="">Selecione um jogador</option>
            {players.map((player) => <option key={player.id} value={player.id}>{player.name}{player.position ? " · " + player.position : ""} · {money(player.value)}</option>)}
          </select>
          {players.length === 0 && <p className="mt-3 text-sm text-zinc-400">Não há jogadores elegíveis para dispensa.</p>}
          {selected && <p className="mt-4 text-lg font-bold text-emerald-300">Reembolso: {money(selected.value)}</p>}
          <button type="button" disabled={!selected || submitting} onClick={() => void release()}
            className="mt-5 w-full rounded-xl bg-emerald-600 px-5 py-3 font-bold hover:bg-emerald-500 disabled:cursor-not-allowed disabled:opacity-40">
            {submitting ? "Confirmando..." : "Confirmar dispensa 100%"}
          </button>
        </div> : <p className="mt-5 text-zinc-300">Não há dispensas de 100% restantes para esta equipe.</p>}
      </section>}
    </div>
  </main>;
}
