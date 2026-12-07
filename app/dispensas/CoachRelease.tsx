"use client";

import { useCallback, useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

type Coach = { id: number; name: string; value: number | null };
type Receipt = { item_name: string; amount: number };

const money = (value: number | null) =>
  Number(value ?? 0).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });

export default function CoachRelease({ teamId }: { teamId: number }) {
  const [coaches, setCoaches] = useState<Coach[]>([]);
  const [selectedId, setSelectedId] = useState("");
  const [receipt, setReceipt] = useState<Receipt | null>(null);
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState("");
  const selected = coaches.find((coach) => String(coach.id) === selectedId);

  const load = useCallback(async () => {
    try {
      const [staff, history] = await Promise.all([
        supabase.from("coaches").select("id,name,value").eq("team_id", teamId)
          .eq("role", "Treinador").order("name"),
        supabase.from("bid_feed").select("item_name,amount").eq("origin_team_id", teamId)
          .eq("item_type", "staff").eq("pricing_type", "release100").maybeSingle(),
      ]);
      if (staff.error || history.error) throw staff.error || history.error;
      setCoaches(staff.data);
      setReceipt(history.data);
    } catch {
      setError("Não foi possível consultar a dispensa de treinador. Recarregue a página.");
    } finally {
      setLoading(false);
    }
  }, [teamId]);

  useEffect(() => { void Promise.resolve().then(load); }, [load]);

  async function release() {
    if (!selected || receipt || submitting) return;
    if (!window.confirm(`Dispensar ${selected.name}? O treinador volta ao mercado e o clube recebe ${money(selected.value)}.`)) return;
    setError("");
    setSubmitting(true);
    try {
      const { data, error } = await supabase.rpc("release_head_coach_full_refund", {
        p_coach_id: selected.id,
      });
      if (error) {
        if (error.message.includes("COACH_RELEASE_ALREADY_USED")) {
          await load();
          return;
        }
        setError(error.message.includes("COACH_IN_AUCTION")
          ? "Encerre o leilão do treinador antes da dispensa."
          : "Não foi possível confirmar a dispensa. Confira o registro antes de tentar novamente.");
        await load();
        return;
      }
      setReceipt({ item_name: data.coach_name, amount: data.refund });
    } catch {
      setError("Não foi possível confirmar a dispensa. Confira o registro antes de tentar novamente.");
      await load();
    } finally {
      setSubmitting(false);
    }
  }

  return <section id="dispensa-treinador" className="my-8 max-w-3xl scroll-mt-6 rounded-2xl border border-zinc-800 bg-zinc-900 p-5">
    <h2 className="text-2xl font-black">Dispensa de treinador a 100%</h2>
    <p className="mt-2 text-sm text-zinc-300">Seu clube pode dispensar um treinador principal e receber 100% do valor de mercado.</p>
    {error && <p role="alert" className="mt-4 text-sm text-red-300">{error}</p>}
    {receipt ? <p role="status" className="mt-4 font-bold text-emerald-300">
      {receipt.item_name} dispensado. Crédito de {money(receipt.amount)}.
    </p> : loading ? <p className="mt-4 text-zinc-400">Carregando treinadores...</p>
      : coaches.length > 0 ? <div className="mt-4">
        <label htmlFor="release-coach" className="mb-2 block font-bold">Treinador</label>
        <select id="release-coach" className="w-full rounded-lg border border-zinc-700 bg-zinc-950 p-3"
          value={selectedId} disabled={submitting} onChange={(event) => setSelectedId(event.target.value)}>
          <option value="">Selecione o treinador</option>
          {coaches.map((coach) => <option key={coach.id} value={coach.id}>
            {coach.name} · {money(coach.value)}
          </option>)}
        </select>
        <button type="button" disabled={!selected || submitting} onClick={() => void release()}
          className="mt-3 rounded-xl bg-emerald-600 px-5 py-3 font-bold hover:bg-emerald-500 disabled:opacity-40">
          {submitting ? "Confirmando..." : "Confirmar dispensa do treinador"}
        </button>
      </div> : !error && <p className="mt-4 text-zinc-400">Seu clube não tem treinador disponível para dispensa.</p>}
  </section>;
}
