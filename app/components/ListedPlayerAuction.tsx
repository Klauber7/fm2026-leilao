"use client";

import { useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

type Auction = { id: string; leader_team_id: number; current_bid: number; ends_at: string; status: string };
type Bid = { id: string; team_name: string; amount: number };
const money = new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" });
export function auctionClock(ends: string, now: number) {
  const seconds = Math.max(0, Math.ceil((Date.parse(ends)-now)/1000));
  return [Math.floor(seconds/3600),Math.floor(seconds/60)%60,seconds%60].map(n => String(n).padStart(2,"0")).join(":");
}

export default function ListedPlayerAuction({ listingId, sellerTeamId, buyerTeamId, askingPrice }: {
  listingId: string; sellerTeamId: number; buyerTeamId?: number | null; askingPrice: number;
}) {
  const [auction,setAuction] = useState<Auction|null>(null);
  const [bids,setBids] = useState<Bid[]>([]);
  const [now,setNow] = useState(0);
  const [amount,setAmount] = useState("");
  const [busy,setBusy] = useState(false);
  const [ready,setReady] = useState(false);
  const [message,setMessage] = useState("");
  async function refresh() {
    const result = await supabase.from("listed_player_auctions").select("id,leader_team_id,current_bid,ends_at,status").eq("listing_id",listingId).order("started_at",{ascending:false}).limit(1).maybeSingle();
    if (result.error) { setReady(false); setMessage("Não foi possível carregar o leilão. Tente novamente."); return; }
    setReady(true);
    setAuction(result.data);
    if (result.data) {
      const history = await supabase.from("listed_player_bids").select("id,team_name,amount").eq("auction_id",result.data.id).order("created_at",{ascending:false}).limit(20);
      if (!history.error) setBids(history.data || []);
    }
  }
  useEffect(() => {
    void refresh();
    const poll = setInterval(() => void refresh(), 5000);
    const clock = setInterval(() => setNow(Date.now()), 1000);
    setNow(Date.now());
    return () => { clearInterval(poll);clearInterval(clock); };
    // listingId determines the identity of the auction.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  },[listingId]);
  const minimum = auction ? Math.round((Number(auction.current_bid)+0.01)*100)/100 : Number(askingPrice);
  const value = Number(amount.replace(",","."));
  const valid = /^\d+(?:[,.]\d{1,2})?$/.test(amount) && value >= minimum && value <= 1e12;
  const expired = Boolean(auction && (auction.status==="closed" || Date.parse(auction.ends_at)<=now));
  const canBid=Boolean(ready && buyerTeamId && buyerTeamId!==sellerTeamId && !expired);
  async function send() {
    if (!canBid || !valid || busy) return;
    if (!window.confirm("Confirmar lance de "+money.format(value)+"? A verba ficará reservada e o lance não poderá ser cancelado.")) return;
    setBusy(true);setMessage("");
    const {error} = await supabase.rpc("place_listed_player_bid",{p_listing_id:listingId,p_amount:value});
    if(error) setMessage(error.message);
    else {setMessage("Lance registrado! Verba reservada.");setAmount("");}
    await refresh();setBusy(false);
  }
  return <div className="w-full rounded-lg border border-emerald-500/30 bg-zinc-950 p-3 text-sm">
    <div className="flex flex-wrap justify-between gap-2"><strong className="text-emerald-300">Leilão de jogador listado · 24h</strong>
      {auction && <strong className="tabular-nums text-amber-300">{auction.status==="closed"?"Finalizado":expired?"Finalizando…":auctionClock(auction.ends_at,now)}</strong>}</div>
    <p className="mt-1 text-zinc-300">{auction ? "Maior lance: "+money.format(auction.current_bid) : "Preço mínimo: "+money.format(askingPrice)}</p>
    {auction && bids[0] && <p className="text-zinc-300">Líder: {bids[0].team_name}{auction.leader_team_id===buyerTeamId?" (seu clube)":""}</p>}
    {!auction && <p className="mt-1 text-xs text-zinc-400">O primeiro lance inicia 1 hora. O vencedor compra automaticamente, sem aprovação do vendedor.</p>}
    {auction?.status==="active" && <p className="mt-1 text-xs text-zinc-400">O horário de encerramento não muda com novos lances. O anúncio está bloqueado.</p>}
    {canBid && <form className="mt-3 flex flex-wrap items-end gap-2" onSubmit={e=>{e.preventDefault();void send();}}>
      <label className="grid gap-1 text-xs text-zinc-300">Seu lance (mín. {money.format(minimum)})
        <input className="rounded-lg border border-zinc-700 bg-zinc-900 p-2 text-white" value={amount} onChange={e=>setAmount(e.target.value)} placeholder={String(minimum)} inputMode="decimal" required/>
      </label>
      <button disabled={!valid||busy} className="rounded-lg bg-emerald-400 px-3 py-2 font-black text-zinc-950 disabled:opacity-50">{busy?"Registrando…":auction?"Dar lance":"Iniciar leilão"}</button>
    </form>}
    {message && <p role="status" className="mt-2 text-xs text-zinc-200">{message}</p>}
    {bids.length>0 && <details className="mt-2 text-xs"><summary className="cursor-pointer text-zinc-300">Histórico de lances</summary><ul>{bids.map(b=><li key={b.id} className="flex justify-between gap-2 border-b border-zinc-800 py-1"><span>{b.team_name}</span><strong>{money.format(b.amount)}</strong></li>)}</ul></details>}
  </div>;
}
