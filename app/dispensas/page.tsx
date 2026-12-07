"use client";

import Link from "next/link";
import { useCallback, useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

import CoachRelease from "./CoachRelease";

type Team = { id: number; name: string; budget: number | null; manager_id: string | null };
type Player = { id: number; name: string; position: string | null; value: number | null; drafted: boolean | null };
type Release = { id: string; team_id: number; player_name: string; refund: number; original_value: number; created_at: string };
type ReleaseList = { player_names: string[] };
const money = (value: number | null) => Number(value || 0).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
const messages: Record<string, string> = {
  INVALID_RELEASE_LIST: "Escolha de 1 a 3 jogadores diferentes.",
  RELEASE_LIST_ALREADY_SUBMITTED: "Esta seleção excede as vagas disponíveis ou inclui uma escolha já confirmada.",
  NOT_AUTHENTICATED: "Entre novamente para confirmar a dispensa.",
  TEAM_NOT_FOUND: "Sua conta não está vinculada a uma equipe.",
  PLAYER_NOT_FOUND: "Jogador não encontrado. Atualize a lista.",
  PLAYER_NOT_OWNED: "Esse jogador não pertence mais à sua equipe.",
  DRAFT_PLAYER_LOCKED: "Este jogador tem vínculo protegido e não pode ser dispensado.",
  PLAYER_ON_LOAN: "Resolva o empréstimo deste jogador antes da dispensa.",
  PLAYER_IN_NEGOTIATION: "Encerre a negociação ou o leilão deste jogador antes da dispensa.",
};

export default function FullRefundReleasesPage() {
  const [teams, setTeams] = useState<Team[]>([]);
  const [releases, setReleases] = useState<Release[]>([]);
  const [players, setPlayers] = useState<Player[]>([]);
  const [userId, setUserId] = useState<string | null>(null);
  const [listSelection, setListSelection] = useState<number[]>([]);
  const [receipt, setReceipt] = useState<ReleaseList | null>(null);
  const [listReady, setListReady] = useState(false);
  const [listError, setListError] = useState("");
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState("");

  const load = useCallback(async () => {
    try {
      const [auth, clubs, ledger] = await Promise.all([
        supabase.auth.getUser(),
        supabase.from("teams").select("id,name,budget,manager_id").order("name"),
        supabase.from("full_refund_releases").select("id,team_id,player_name,refund,original_value,created_at").order("created_at", { ascending: false }),
      ]);
      if (auth.error) throw auth.error;
      if (clubs.error) throw clubs.error;
      if (ledger.error) throw ledger.error;
      const uid = auth.data.user?.id || null;
      const allTeams = (clubs.data || []) as Team[];
      setUserId(uid);
      setTeams(allTeams);
      setReleases((ledger.data || []) as Release[]);
      const ownTeam = allTeams.find((team) => uid !== null && team.manager_id === uid);
      if (ownTeam) {
        const [result, list] = await Promise.all([
          supabase.from("players").select("id,name,position,value,drafted")
            .eq("team_id", ownTeam.id).order("name"),
          supabase.from("zero_refund_release_lists").select("player_names")
            .eq("team_id", ownTeam.id).maybeSingle(),
        ]);
        setListReady(!list.error && !result.error);
        if (list.error) setListError("Não foi possível consultar a lista de dispensas. Recarregue a página.");
        else setReceipt(list.data);
        if (result.error) throw result.error;
        setPlayers((result.data || []) as Player[]);
      } else setPlayers([]);
    } catch {
      setError("Não foi possível atualizar as dispensas. Recarregue a página para tentar novamente.");
    } finally { setLoading(false); }
  }, []);

  useEffect(() => { void Promise.resolve().then(load); }, [load]);


  const remaining = 3 - (receipt?.player_names.length ?? 0);

  async function submitReleaseList() {
    if (!listReady || listSelection.length > remaining || submitting || listSelection.length === 0) return;
    const names = players.filter((player) => listSelection.includes(player.id)).map((player) => player.name);
    if (!window.confirm(`Confirmar a dispensa de ${names.join(", ")}? O clube recebe R$ 0. Cada escolha confirmada é definitiva.`)) return;
    setSubmitting(true);
    setListError("");
    try {
      const result = await supabase.rpc("submit_zero_refund_release_list", { p_player_ids: listSelection });
      if (result.error) throw result.error;
      setReceipt(result.data);
      setListSelection([]);
      await load();
    } catch (failure) {
      const message = failure && typeof failure === "object" && "message" in failure ? String(failure.message) : "";
      setListError(Object.entries(messages).find(([code]) => message.includes(code))?.[1] || "Não foi possível confirmar a lista. Recarregue a página para conferir o envio.");
      if (message.includes("RELEASE_LIST_ALREADY_SUBMITTED")) await load();
    } finally {
      setSubmitting(false);
    }
  }

  const ownTeam = teams.find((team) => userId !== null && team.manager_id === userId);

  return <main className="min-h-screen bg-zinc-950 px-5 py-10 text-white md:px-10">
    <div className="mx-auto max-w-7xl">
      <p className="text-sm font-black uppercase tracking-widest text-emerald-400">FriendZone League FM</p>
      <h1 className="mt-2 text-4xl font-black md:text-5xl">Dispensas</h1>
      {ownTeam && <section id="dispensa-sem-reembolso" className="my-8 max-w-3xl scroll-mt-6 rounded-2xl border border-zinc-800 bg-zinc-900 p-5">
        <h2 className="text-2xl font-black">Dispensa sem reembolso</h2>
        <p className="mt-2 text-sm text-zinc-300">Escolha até três jogadores do seu elenco. Ao confirmar, eles voltam ao mercado, seu clube recebe R$ 0. Cada escolha é definitiva. Você pode completar as três vagas depois.</p>
        {listError && <p role="alert" className="mt-4 text-sm text-red-300">{listError}</p>}
        {receipt && <div className="mt-4">
          <p role="status" className="font-bold text-emerald-300">Dispensas confirmadas</p>
          <ul className="mt-2 list-inside list-disc">
            {receipt.player_names.map((name, index) => <li key={index}>{name}</li>)}
          </ul>
        </div>}
        {remaining > 0 && listReady && <div className="mt-4">
          <fieldset disabled={submitting} className="max-h-64 space-y-2 overflow-y-auto">
            <legend className="mb-2 font-bold">Jogadores de {ownTeam.name}</legend>
            {players.filter((player) => !player.drafted).map((player) => {
              const checked = listSelection.includes(player.id);
              return <label key={player.id} className="flex items-center gap-3 rounded-lg bg-zinc-950 px-3 py-2">
                <input type="checkbox" checked={checked} disabled={!checked && listSelection.length >= remaining}
                  onChange={() => setListSelection((previous) => checked
                    ? previous.filter((id) => id !== player.id)
                    : [...previous, player.id])} />
                <span>{player.name}{player.position && ` · ${player.position}`}</span>
              </label>;
            })}
          </fieldset>
          <p className="mt-3 text-sm text-zinc-300" aria-live="polite">{listSelection.length} de {remaining} vagas disponíveis selecionadas</p>
          <button type="button" disabled={submitting || listSelection.length === 0}
            onClick={() => void submitReleaseList()}
            className="mt-3 rounded-xl bg-emerald-600 px-5 py-3 font-bold hover:bg-emerald-500 disabled:opacity-40">
            {submitting ? "Confirmando..." : "Confirmar dispensas"}
          </button>
        </div>}
      </section>}
      {ownTeam && <CoachRelease key={ownTeam.id} teamId={ownTeam.id} />}
      <h2 className="mt-8 text-2xl font-black">Histórico de dispensas com reembolso</h2>
      <div className="mt-6 flex flex-wrap gap-3">
        <Link href="/bid" className="rounded-xl border border-zinc-700 px-5 py-3 font-bold hover:bg-zinc-800">Ver registros no BID</Link>
      </div>
      {!loading && <p className="mt-5 text-sm text-zinc-400">{releases.length} dispensas registradas no BID.</p>}
      {error && <p role="alert" className="mt-6 rounded-xl border border-red-500/30 bg-red-500/10 p-4 text-red-200">{error}</p>}
      {loading ? <p className="mt-10 text-zinc-400">Carregando equipes...</p> : <div className="mt-8 grid gap-5 md:grid-cols-2 xl:grid-cols-3">
        {teams.map((team) => {
          const teamReleases = releases.filter((item) => item.team_id === team.id);
          const receipt = teamReleases[0];
          if (!receipt) return null;
          const isOwner = userId !== null && team.manager_id === userId;
          return <section id={`equipe-${team.id}`} key={team.id} className={`scroll-mt-6 rounded-2xl border p-5 ${isOwner ? "border-emerald-500/60 bg-emerald-950/20" : "border-zinc-800 bg-zinc-900"}`}>
            <div className="flex items-start justify-between gap-3">
              <Link href={`/teams/${team.id}`} className="text-xl font-black hover:text-emerald-300">{team.name}</Link>
            </div>
            {receipt && <div className="mt-5">
              <p className="text-xs uppercase text-zinc-400">Última dispensa</p>
              <p className="mt-1 text-lg font-bold">{receipt.player_name}</p>
              <p className="mt-3 text-2xl font-black text-emerald-400">+ {money(receipt.refund)}</p>
              <p className="mt-2 text-sm text-zinc-400">Devolvido ao mercado · registrado no BID</p>
            </div>}
          </section>;
        })}
      </div>}
    </div>
  </main>;
}
