-- Fixed-duration, 24/7 auctions for voluntarily listed players only.
create table public.listed_player_auctions (
 id uuid primary key default gen_random_uuid(),
 listing_id uuid not null,
 player_id bigint not null,
 player_name text not null,
 seller_team_id bigint not null references public.teams(id),
 asking_price numeric not null check (asking_price > 0),
 leader_team_id bigint not null references public.teams(id),
 current_bid numeric not null check (current_bid >= asking_price),
 reservation_transaction_id bigint not null references public.financial_transactions(id),
 started_at timestamptz not null,
 ends_at timestamptz not null,
 status text not null default 'active' check (status in ('active','closed')),
 closed_at timestamptz,
 check (leader_team_id <> seller_team_id),
 check (ends_at = started_at + interval '1 hour')
);
create unique index listed_player_active_idx on public.listed_player_auctions(player_id) where status='active';
create index listed_player_listing_idx on public.listed_player_auctions(listing_id, started_at desc);
create index listed_player_due_idx on public.listed_player_auctions(ends_at) where status='active';
create table public.listed_player_bids (
 id uuid primary key default gen_random_uuid(),
 auction_id uuid not null references public.listed_player_auctions(id),
 team_id bigint not null references public.teams(id),
 team_name text not null,
 amount numeric not null check (amount > 0),
 created_at timestamptz not null default clock_timestamp()
);
create index listed_player_bids_auction_idx on public.listed_player_bids(auction_id,created_at desc);
alter table public.listed_player_auctions enable row level security;
alter table public.listed_player_bids enable row level security;
revoke all on public.listed_player_auctions, public.listed_player_bids from public, anon, authenticated;
grant select on public.listed_player_auctions,public.listed_player_bids to authenticated;
create policy listed_auction_read on public.listed_player_auctions for select to authenticated using (true);
create policy listed_bid_read on public.listed_player_bids for select to authenticated using (true);

-- Escrow is deducted from spendable budget, so old transfer/auction/staff paths
-- cannot spend it. Every movement is recorded, and the winning reserve is the purchase debit.
create function internal_market_private.place_listed_bid(p_listing_id uuid,p_amount numeric)
returns uuid language plpgsql security definer set search_path='' as $$
declare
 l public.internal_player_listings%rowtype;
 a public.listed_player_auctions%rowtype;
 buyer public.teams%rowtype;
 prev public.teams%rowtype;
 p public.players%rowtype;
 buyer_id bigint;
 reserve_id bigint;
 auction_id uuid;
 t timestamptz;
 available numeric;
 minimum numeric;
begin
 if auth.uid() is null then raise exception 'Entre na sua conta para dar um lance.'; end if;
 buyer_id := public.get_active_president_team_id();
 if buyer_id is null then raise exception 'Selecione seu clube.'; end if;
 if p_amount is null or p_amount <= 0 or p_amount > 1000000000000 or p_amount <> round(p_amount,2) then
   raise exception 'Informe um valor válido.'; end if;
 -- Serializes against ordinary accepted/future transfers and listed settlements.
 perform pg_advisory_xact_lock(hashtext('friendzone_transfer_window'));
 select * into l from public.internal_player_listings where id=p_listing_id for update;
 if not found then raise exception 'Jogador não está listado para transferência.'; end if;
 select * into a from public.listed_player_auctions where listing_id=l.id and status='active' for update;
 perform 1 from public.teams where id in (buyer_id,l.team_id,a.leader_team_id) order by id for update;
 select * into buyer from public.teams where id=buyer_id and manager_id=auth.uid();
 if not found or buyer.id=l.team_id then raise exception 'Você não pode dar lance no próprio clube.'; end if;
 if exists(select 1 from public.teams where id=l.team_id and manager_id=auth.uid()) then
   raise exception 'Não é permitido negociar consigo mesmo.'; end if;
 select * into p from public.players where id=l.player_id and team_id=l.team_id for update;
 if not found then raise exception 'Jogador não pertence mais ao vendedor.'; end if;
 if exists(select 1 from public.auctions where player_id=p.id and status in ('active','paused'))
 or exists(select 1 from public.transfer_player_locks where player_id=p.id)
 or exists(select 1 from public.player_loans where player_id=p.id and status in ('accepted','active','pending'))
 or exists(select 1 from public.negotiations n where n.status='future_transfer' and
 (n.player_id=p.id or exists(select 1 from public.negotiation_players np where np.negotiation_id=n.id and np.player_id=p.id)))
 then raise exception 'Jogador comprometido em outra operação.'; end if;
 t:=clock_timestamp();
 if a.id is not null and a.ends_at <= t then raise exception 'Leilão encerrado. Aguarde a finalização automática.'; end if;
 minimum:= case when a.id is null then l.asking_price else a.current_bid + 0.01 end;
 if p_amount < minimum then raise exception 'Lance mínimo: R$ %.',minimum; end if;
 if exists(select 1 from public.negotiation_installments where payer_team_id=buyer.id and status='failed') then
 raise exception 'Quite as parcelas vencidas antes de dar um lance.'; end if;
 available:=coalesce(buyer.budget,0)
   - coalesce((select sum(current_bid) from public.auctions where status in ('active','paused') and winner_team_id=buyer.id),0)
   - coalesce((select sum(current_bid) from public.staff_auctions where status='active' and winner_team_id=buyer.id),0)
   + case when a.leader_team_id=buyer.id then a.current_bid else 0 end;
 if p_amount > available then raise exception 'Saldo disponível insuficiente: R$ %. Valor do lance: R$ %.',available,p_amount; end if;
 auction_id:=coalesce(a.id,gen_random_uuid());
 if a.id is not null then
   select * into prev from public.teams where id=a.leader_team_id;
   update public.teams set budget=coalesce(budget,0)+a.current_bid where id=prev.id;
   insert into public.financial_transactions(team_id,team_name,transaction_type,amount,reason,balance_before,balance_after)
   values(prev.id,prev.name,'credit',a.current_bid,'Estorno de reserva | Leilão de listado: '||p.name||' | '||auction_id,coalesce(prev.budget,0),coalesce(prev.budget,0)+a.current_bid);
 end if;
 select * into buyer from public.teams where id=buyer_id;
 update public.teams set budget=coalesce(budget,0)-p_amount where id=buyer.id;
 insert into public.financial_transactions(team_id,team_name,transaction_type,amount,reason,balance_before,balance_after)
 values(buyer.id,buyer.name,'debit',p_amount,'Reserva de lance | Leilão de listado: '||p.name||' | '||auction_id,coalesce(buyer.budget,0),coalesce(buyer.budget,0)-p_amount)
 returning id into reserve_id;
 if a.id is null then
  insert into public.listed_player_auctions(id,listing_id,player_id,player_name,seller_team_id,asking_price,leader_team_id,current_bid,reservation_transaction_id,started_at,ends_at)
  values(auction_id,l.id,p.id,p.name,l.team_id,l.asking_price,buyer.id,p_amount,reserve_id,t,t+interval '1 hour');
 else
  update public.listed_player_auctions set leader_team_id=buyer.id,current_bid=p_amount,reservation_transaction_id=reserve_id where id=auction_id;
 end if;
 insert into public.listed_player_bids(auction_id,team_id,team_name,amount) values(auction_id,buyer.id,buyer.name,p_amount);
 return auction_id;
end $$;
revoke all on function internal_market_private.place_listed_bid(uuid,numeric) from public,anon,authenticated;
grant usage on schema internal_market_private to authenticated;
grant execute on function internal_market_private.place_listed_bid(uuid,numeric) to authenticated;
create function public.place_listed_player_bid(p_listing_id uuid,p_amount numeric)
returns uuid language sql security invoker set search_path='' as $$
 select internal_market_private.place_listed_bid(p_listing_id,p_amount)
$$;
revoke all on function public.place_listed_player_bid(uuid,numeric) from public,anon,authenticated;
grant execute on function public.place_listed_player_bid(uuid,numeric) to authenticated;

create function internal_market_private.settle_listed_auction(p_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare a public.listed_player_auctions%rowtype; seller public.teams%rowtype;
begin
 perform pg_advisory_xact_lock(hashtext('friendzone_transfer_window'));
 select * into a from public.listed_player_auctions where id=p_id for update;
 if not found or a.status<>'active' or a.ends_at>clock_timestamp() then return; end if;
 perform 1 from public.teams where id in (a.seller_team_id,a.leader_team_id) order by id for update;
 select * into seller from public.teams where id=a.seller_team_id;
 perform 1 from public.players where id=a.player_id and team_id=a.seller_team_id for update;
 if not found then raise exception 'Propriedade do jogador alterada: %',a.player_id; end if;
 -- Mark closed first to release the listing/player guards in the same atomic transaction.
 update public.listed_player_auctions set status='closed',closed_at=clock_timestamp() where id=a.id;
 update public.players set team_id=a.leader_team_id where id=a.player_id and team_id=a.seller_team_id;
 delete from public.internal_player_listings where id=a.listing_id;
 update public.teams set budget=coalesce(budget,0)+a.current_bid where id=seller.id;
 update public.financial_transactions set reason='Compra | Leilão de listado: '||a.player_name||' | '||a.id where id=a.reservation_transaction_id;
 insert into public.financial_transactions(team_id,team_name,transaction_type,amount,reason,balance_before,balance_after)
 values(seller.id,seller.name,'credit',a.current_bid,'Venda | Leilão de listado: '||a.player_name||' | '||a.id,coalesce(seller.budget,0),coalesce(seller.budget,0)+a.current_bid);
 -- Existing BID consumes transfer_history; no duplicate legacy auction entry.
 insert into public.transfer_history(player_id,buyer_team_id,seller_team_id,amount,payment_type,installments,installment_1,installment_2,archived_player_name)
 values(a.player_id,a.leader_team_id,a.seller_team_id,a.current_bid,'listed_auction',1,a.current_bid,0,a.player_name);
end $$;
revoke all on function internal_market_private.settle_listed_auction(uuid) from public,anon,authenticated;
create function internal_market_private.process_listed_auctions() returns void
language plpgsql security definer set search_path='' as $$
declare a record;
begin
 for a in select id from public.listed_player_auctions where status='active' and ends_at<=clock_timestamp() order by ends_at loop
  begin perform internal_market_private.settle_listed_auction(a.id);
  exception when others then raise warning 'Leilão de listado %: %',a.id,sqlerrm; end;
 end loop;
end $$;
revoke all on function internal_market_private.process_listed_auctions() from public,anon,authenticated;

create function internal_market_private.guard_listed_auction() returns trigger
language plpgsql security definer set search_path='' as $$
declare pid bigint;
begin
 if tg_table_name='players' then pid:=old.id;
 elsif tg_table_name='internal_player_listings' then pid:=old.player_id;
 else pid:=new.player_id; end if;
 if tg_table_name='auctions' and exists(select 1 from public.internal_player_listings where player_id=pid) then
  raise exception 'Jogador listado: utilize o leilão de 1 hora no Mercado Interno.';
 end if;
 if exists(select 1 from public.listed_player_auctions where player_id=pid and status='active') then
  raise exception 'Jogador bloqueado: leilão de 1 hora em andamento.';
 end if;
 if tg_op='DELETE' then return old; end if;
 return new;
end $$;
revoke all on function internal_market_private.guard_listed_auction() from public,anon,authenticated;
create trigger listed_lock_listing before update or delete on public.internal_player_listings for each row execute function internal_market_private.guard_listed_auction();
create trigger listed_lock_player_move before update of team_id on public.players for each row when(old.team_id is distinct from new.team_id) execute function internal_market_private.guard_listed_auction();
create trigger listed_lock_player_delete before delete on public.players for each row execute function internal_market_private.guard_listed_auction();
create trigger listed_lock_regular_auction before insert on public.auctions for each row execute function internal_market_private.guard_listed_auction();

-- The old proposal route may not bypass the listed-player auction, including player exchanges.
create function internal_market_private.guard_listed_proposal() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='negotiations' then
  if new.status not in ('pending','future_transfer','accepted') then return new; end if;
  if tg_op='UPDATE' and old.status='future_transfer' and new.status='accepted' then return new; end if;
  if exists(select 1 from public.internal_player_listings l where l.player_id=new.player_id
   or l.player_id in(select player_id from public.negotiation_players where negotiation_id=new.id)) then
   raise exception 'Jogador listado: utilize o leilão de 1 hora no Mercado Interno.'; end if;
 else
  if exists(select 1 from public.internal_player_listings where player_id=new.player_id) then
   raise exception 'Jogador listado: utilize o leilão de 1 hora no Mercado Interno.'; end if;
 end if;
 return new;
end $$;
revoke all on function internal_market_private.guard_listed_proposal() from public,anon,authenticated;
create trigger listed_guard_negotiations before insert or update of status on public.negotiations for each row execute function internal_market_private.guard_listed_proposal();
create trigger listed_guard_exchange before insert or update of player_id on public.negotiation_players for each row execute function internal_market_private.guard_listed_proposal();
create trigger listed_guard_offer_players before insert or update of player_id on public.transfer_offer_players for each row execute function internal_market_private.guard_listed_proposal();
create trigger listed_guard_loans before insert or update of status on public.player_loans for each row when(new.status in ('pending','accepted','active')) execute function internal_market_private.guard_listed_proposal();
-- Prevent a president from altering their own spendable budget directly.
create function internal_market_private.guard_direct_budget() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if current_user in ('anon','authenticated') and new.budget is distinct from old.budget
    and not coalesce(public.is_admin(auth.uid()),false) then
   raise exception 'Alteração direta de saldo não permitida.';
 end if;
 return new;
end $$;
revoke all on function internal_market_private.guard_direct_budget() from public,anon,authenticated;
create trigger listed_guard_budget before update of budget on public.teams for each row execute function internal_market_private.guard_direct_budget();
select cron.schedule('friendzone-listed-auctions','5 seconds','select internal_market_private.process_listed_auctions()');
