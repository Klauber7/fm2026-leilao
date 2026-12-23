"use client";
import { useEffect, useState } from "react";
import { supabase, readActiveTeamId, setActiveTeamId } from "@/lib/supabase";

import { hasActiveTeamChanged } from "@/lib/active-president-team";

type Team = { id: number; name: string; logo_url: string | null; presidency_slot: number };
export default function ChooseTeamPage() {
  const [teams, setTeams] = useState<Team[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  useEffect(() => {
    let mounted = true;
    async function load() {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) { window.location.replace("/login"); return; }
      const { data, error } = await supabase.from("teams").select("id,name,logo_url,presidency_slot").eq("manager_id",user.id).order("presidency_slot");
      if (!mounted) return;
      if (error || !data?.length) setError("Nenhum clube vinculado. Fale com a administração.");
      else setTeams(data as Team[]);
      setLoading(false);
    }
    void load();
    return () => { mounted = false; };
  }, []);
  return <main className="min-h-screen bg-zinc-950 p-6 pt-12 text-white">
    <div className="mx-auto max-w-2xl">
      <p className="font-bold text-green-400">FriendZone League FM</p>
      <h1 className="mt-2 text-3xl font-black">Escolha sua equipe</h1>
      <p className="mt-3 text-zinc-400">Selecione o clube que deseja administrar nesta sessão.</p>
      {loading && <p className="mt-6">Carregando equipes...</p>}
      {error && <p className="mt-6 rounded-xl bg-red-950 p-4 text-red-300">{error}</p>}
      <div className="mt-8 grid gap-4 sm:grid-cols-2">
        {teams.map(team => <button key={team.id} type="button" onClick={() => {if (hasActiveTeamChanged()) { window.location.reload(); return; } setActiveTeamId(Number(team.id)); window.location.replace("/dashboard");}}
          className="rounded-2xl border border-zinc-700 bg-zinc-900 p-6 text-left transition hover:border-green-400 focus-visible:outline-2 focus-visible:outline-green-400">
          {team.logo_url && <img src={team.logo_url} alt="" className="mb-4 h-16 w-16 object-contain" />}
          <p className="text-sm font-bold text-green-400">{team.presidency_slot===2 ? "Segunda equipe" : "Equipe principal"}</p>
          <h2 className="mt-2 text-xl font-black">{team.name}</h2>
          <p className="mt-3 text-sm text-zinc-400">{readActiveTeamId()===team.id ? "Equipe ativa" : "Administrar equipe"}</p>
        </button>)}
      </div>
      <button type="button" className="mt-8 text-zinc-400 underline" onClick={async () => {setActiveTeamId(null); await supabase.auth.signOut(); window.location.replace("/login");}}>Sair</button>
    </div>
  </main>;
}
