-- SECONDARY CLUB AUCTIONS
alter table public.auctions add column seller_team_id bigint references public.teams(id);
create index fz_auctions_seller_active_idx on public.auctions(seller_team_id,player_id) where seller_team_id is not null and status in ('active','paused');

-- Prevent sale of a player already committed to a future transfer or loan.
create or replace function public.secondary_player_auction_eligible(p_player_id bigint, p_team_id bigint)
returns boolean language sql stable security invoker set search_path = '' as $$
select exists (select 1 from public.teams t where t.id=p_team_id and t.manager_id is not null and t.presidency_slot=2)
and not exists(select 1 from public.player_loans l where l.player_id=p_player_id and l.status in ('active','pending'))
and not exists(select 1 from public.transfer_player_locks l where l.player_id=p_player_id)
and not exists(select 1 from public.negotiations n where n.status='future_transfer' and
(n.player_id=p_player_id or exists(select 1 from public.negotiation_players np where np.negotiation_id=n.id and np.player_id=p_player_id)));
$$;
revoke all on function public.secondary_player_auction_eligible(bigint,bigint) from public,anon,authenticated;
grant execute on function public.secondary_player_auction_eligible(bigint,bigint) to service_role;

create or replace function public.get_secondary_auction_players()
returns table (id bigint,name text,player_value numeric,"position" text,ca bigint,team_id bigint,team_name text)
language sql stable security definer set search_path = '' as $$
select p.id,p.name,p.value,p.position,p.ca,t.id,t.name from public.players p join public.teams t on t.id=p.team_id
where auth.uid() is not null and t.presidency_slot=2 and t.manager_id is not null
and t.id is distinct from public.get_active_president_team_id()
and exists(select 1 from public.auction_settings where id=1 and player_auctions_open)
and p.value>0 and public.secondary_player_auction_eligible(p.id,t.id)
and not exists(select 1 from public.auctions a where a.player_id=p.id and a.status in ('active','paused'))
order by t.name,p.ca desc nulls last,p.name;
$$;
revoke all on function public.get_secondary_auction_players() from public,anon;
grant execute on function public.get_secondary_auction_players() to authenticated;

-- Protect an in-progress sale against release, transfer or loan before settlement.
create or replace function public.protect_secondary_auction_player()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists(select 1 from public.auctions a where a.player_id=old.id and a.seller_team_id=old.team_id and a.status in ('active','paused')) then
    raise exception 'PLAYER_IN_SECONDARY_AUCTION';
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;
revoke all on function public.protect_secondary_auction_player() from public,anon,authenticated;
create trigger fz_protect_secondary_auction_move before update of team_id on public.players for each row when(old.team_id is distinct from new.team_id) execute function public.protect_secondary_auction_player();
create trigger fz_protect_secondary_auction_delete before delete on public.players for each row execute function public.protect_secondary_auction_player();

CREATE OR REPLACE FUNCTION public.start_player_auction(player_id_input bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid;
  v_team public.teams%rowtype;
  v_player public.players%rowtype;
  v_auction_id bigint;
  v_initial_bid numeric;
  v_committed_players numeric := 0;
  v_committed_staff numeric := 0;
  v_available_budget numeric := 0;
begin
  v_user_id := auth.uid();
  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  if not exists (
    select 1 from public.auction_settings
    where id = 1 and player_auctions_open = true
  ) then
    raise exception 'TRANSFER_WINDOW_CLOSED';
  end if;

  select * into v_team
  from public.teams
  where manager_id = v_user_id and id=public.get_active_president_team_id()
  limit 1
  for update;

  if not found then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  select * into v_player
  from public.players
  where id = player_id_input
  for update;

  if not found then
    raise exception 'PLAYER_NOT_FOUND';
  end if;

  if coalesce(v_player.attributes @> '{"fz_retired_market":true}'::jsonb, false) and v_player.team_id is null then
    raise exception 'PLAYER_NOT_AVAILABLE';
  end if;

  if v_player.team_id is not null then
    if v_player.team_id = v_team.id then raise exception 'PLAYER_ALREADY_OWNED'; end if;
    if not public.secondary_player_auction_eligible(v_player.id,v_player.team_id) then
      raise exception 'PLAYER_ALREADY_CONTRACTED';
    end if;
  end if;

  -- Ao abordar um jogador, ele entra automaticamente na lista preferencial.
  insert into public.player_shopping_list (team_id, player_id)
  values (v_team.id, v_player.id)
  on conflict (team_id, player_id) do nothing;

  select id into v_auction_id
  from public.auctions
  where player_id = v_player.id and status in ('active','paused')
  order by id desc
  limit 1;

  if v_auction_id is not null then
    return v_auction_id;
  end if;

  v_initial_bid := coalesce(v_player.value, 0);
  if v_initial_bid <= 0 then
    raise exception 'PLAYER_HAS_NO_VALUE';
  end if;

  select coalesce(sum(current_bid), 0)
  into v_committed_players
  from public.auctions
  where status = 'active'
    and winner_team_id = v_team.id;

  select coalesce(sum(current_bid), 0)
  into v_committed_staff
  from public.staff_auctions
  where status = 'active'
    and winner_team_id = v_team.id;

  v_available_budget := coalesce(v_team.budget, 0)
    - coalesce(v_committed_players, 0)
    - coalesce(v_committed_staff, 0);

  if v_initial_bid > v_available_budget then
    raise exception 'INSUFFICIENT_AVAILABLE_BUDGET';
  end if;

  insert into public.auctions (
    player_id,
    seller_team_id,
    item_type,
    starting_value,
    current_bid,
    current_team_id,
    winner_team_id,
    status,
    ends_at
  ) values (
    v_player.id,
    v_player.team_id,
    'player',
    v_initial_bid,
    v_initial_bid,
    v_team.id,
    v_team.id,
    'active',
    now() + interval '1 hour'
  )
  returning id into v_auction_id;

  insert into public.bids (
    auction_id,
    player_id,
    team_id,
    team_name,
    amount,
    created_at
  ) values (
    v_auction_id,
    v_player.id,
    v_team.id,
    v_team.name,
    v_initial_bid,
    now()
  );

  return v_auction_id;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.place_auction_bid(auction_id_input bigint, amount_input numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid;
  v_team public.teams%rowtype;
  v_auction public.auctions%rowtype;
  v_current_value numeric;
  v_minimum_bid numeric;
  v_committed_players numeric := 0;
  v_committed_staff numeric := 0;
  v_available_budget numeric := 0;
begin
  v_user_id := auth.uid();
  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  if not exists (
    select 1 from public.auction_settings
    where id = 1 and player_auctions_open = true
  ) then
    raise exception 'TRANSFER_WINDOW_CLOSED';
  end if;

  select * into v_team
  from public.teams
  where manager_id = v_user_id and id=public.get_active_president_team_id()
  limit 1
  for update;

  if not found then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  select * into v_auction
  from public.auctions
  where id = auction_id_input
  for update;

  if not found then
    raise exception 'AUCTION_NOT_FOUND';
  end if;

  if v_auction.status <> 'active' then
    raise exception 'AUCTION_NOT_ACTIVE';
  end if;

  if v_auction.ends_at is null or v_auction.ends_at <= now() then
    raise exception 'AUCTION_EXPIRED';
  end if;

  if v_auction.seller_team_id = v_team.id then
    raise exception 'PLAYER_ALREADY_OWNED';
  end if;
  if v_auction.seller_team_id is not null and not exists(
    select 1 from public.players p join public.teams t on t.id=p.team_id
     where p.id=v_auction.player_id and p.team_id=v_auction.seller_team_id and t.presidency_slot=2 and t.manager_id is not null
  ) then raise exception 'PLAYER_NOT_AVAILABLE'; end if;

  if amount_input is null or amount_input <= 0 then
    raise exception 'INVALID_BID';
  end if;

  -- Ao participar do leilão, garante que o jogador esteja na lista preferencial.
  insert into public.player_shopping_list (team_id, player_id)
  values (v_team.id, v_auction.player_id)
  on conflict (team_id, player_id) do nothing;

  v_current_value := greatest(
    coalesce(v_auction.current_bid, 0),
    coalesce(v_auction.starting_value, 0)
  );

  v_minimum_bid := ceil(v_current_value * 1.15);

  if amount_input < v_minimum_bid then
    raise exception 'BID_TOO_LOW_MINIMUM_%', v_minimum_bid;
  end if;

  select coalesce(sum(current_bid), 0)
  into v_committed_players
  from public.auctions
  where status = 'active'
    and winner_team_id = v_team.id
    and id <> v_auction.id;

  select coalesce(sum(current_bid), 0)
  into v_committed_staff
  from public.staff_auctions
  where status = 'active'
    and winner_team_id = v_team.id;

  v_available_budget := coalesce(v_team.budget, 0)
    - coalesce(v_committed_players, 0)
    - coalesce(v_committed_staff, 0);

  if amount_input > v_available_budget then
    raise exception 'INSUFFICIENT_AVAILABLE_BUDGET';
  end if;

  insert into public.bids (
    auction_id,
    player_id,
    team_id,
    team_name,
    amount,
    created_at
  ) values (
    v_auction.id,
    v_auction.player_id,
    v_team.id,
    v_team.name,
    amount_input,
    now()
  );

  update public.auctions
  set current_bid = amount_input,
      current_team_id = v_team.id,
      winner_team_id = v_team.id,
      ends_at = now() + interval '1 hour'
  where id = v_auction.id;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.close_expired_auction(auction_id_input bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  selected_auction public.auctions%rowtype;
  selected_team public.teams%rowtype;
  seller_team public.teams%rowtype;
  player_team_id bigint;

  winning_team_id bigint;
  final_value numeric;
begin
  if auction_id_input is null or auction_id_input <= 0 then
    raise exception 'Leilão inválido.';
  end if;


  -- Bloqueia o leilão para impedir encerramento duplicado.
  select *
  into selected_auction
  from public.auctions
  where id = auction_id_input
  for update;

  if not found then
    raise exception 'Leilão não encontrado.';
  end if;


  -- Se já foi encerrado ou cancelado, não faz nada.
  if selected_auction.status <> 'active' then
    return;
  end if;


  -- Não permite encerrar antes do horário.
  if selected_auction.ends_at is null
     or selected_auction.ends_at > now() then
    return;
  end if;


  winning_team_id := coalesce(
    selected_auction.winner_team_id,
    selected_auction.current_team_id
  );

  final_value := coalesce(
    selected_auction.current_bid,
    0
  );


  -- Leilão sem lance: encerra sem vencedor.
  if winning_team_id is null or final_value <= 0 then
    update public.auctions
    set
      status = 'closed',
      current_team_id = null,
      winner_team_id = null,
      closed_at = now()
    where id = selected_auction.id;

    return;
  end if;


  -- O leilão precisa possuir um jogador.
  if selected_auction.player_id is null then
    update public.auctions
    set
      status = 'cancelled',
      current_team_id = null,
      winner_team_id = null,
      closed_at = now()
    where id = selected_auction.id;

    return;
  end if;


  -- Validate the original ownership, lock the buyer and seller together and use the
  -- same atomic settlement for both free-market and secondary-club players.
  select team_id into player_team_id from public.players where id=selected_auction.player_id for update;
  if not found or player_team_id is distinct from selected_auction.seller_team_id
    or selected_auction.seller_team_id = winning_team_id then
    update public.auctions set status='cancelled',current_team_id=null,winner_team_id=null,closed_at=now() where id=selected_auction.id;
    return;
  end if;

  perform 1 from public.teams where id in (winning_team_id,selected_auction.seller_team_id) order by id for update;
  select * into selected_team from public.teams where id=winning_team_id;
  if not found then
    update public.auctions set status='cancelled',current_team_id=null,winner_team_id=null,closed_at=now() where id=selected_auction.id;
    return;
  end if;
  if selected_auction.seller_team_id is not null then
    select * into seller_team from public.teams where id=selected_auction.seller_team_id;
    if not found or seller_team.presidency_slot<>2 or seller_team.manager_id is null
      or not public.secondary_player_auction_eligible(selected_auction.player_id,seller_team.id) then
      update public.auctions set status='cancelled',current_team_id=null,winner_team_id=null,closed_at=now() where id=selected_auction.id;
      return;
    end if;
  end if;

  -- Segurança final antes da cobrança.
  if coalesce(selected_team.budget, 0) < final_value then
    update public.auctions
    set
      status = 'cancelled',
      current_team_id = null,
      winner_team_id = null,
      closed_at = now()
    where id = selected_auction.id;

    return;
  end if;


  -- Desconta o valor do orçamento.
  update public.teams
  set budget = coalesce(budget, 0) - final_value
  where id = selected_team.id;

  INSERT INTO public.financial_transactions
    (team_id, team_name, transaction_type, amount, reason, balance_before, balance_after, created_at)
  SELECT selected_team.id, selected_team.name, 'debit', final_value,
    'Leilão de jogador #' || selected_auction.id || ': ' || coalesce(item.name, 'Jogador'), coalesce(selected_team.budget, 0), coalesce(selected_team.budget, 0) - final_value, clock_timestamp()
  FROM public.players item WHERE item.id = selected_auction.player_id;


  if seller_team.id is not null then
    update public.teams set budget=coalesce(budget,0)+final_value where id=seller_team.id;
    insert into public.financial_transactions
      (team_id,team_name,transaction_type,amount,reason,balance_before,balance_after,created_at)
    select seller_team.id,seller_team.name,'credit',final_value,
      'Venda em leilão #'||selected_auction.id||': '||coalesce(p.name,'Jogador'),
      coalesce(seller_team.budget,0),coalesce(seller_team.budget,0)+final_value,clock_timestamp()
    from public.players p where p.id=selected_auction.player_id;
  end if;

  -- Mark closed before the player move (both remain in the same transaction).
  update public.auctions set status='closed',current_team_id=selected_team.id,winner_team_id=selected_team.id,current_bid=final_value,closed_at=now() where id=selected_auction.id;

  -- Transfere o jogador ao clube vencedor.
  update public.players
  set team_id = selected_team.id
  where id = selected_auction.player_id
    and team_id is not distinct from selected_auction.seller_team_id;

  if not found then
    raise exception
      'Não foi possível transferir o jogador ao clube vencedor.';
  end if;


  -- Finaliza o leilão.
  update public.auctions
  set
    status = 'closed',
    current_team_id = selected_team.id,
    winner_team_id = selected_team.id,
    current_bid = final_value,
    closed_at = now()
  where id = selected_auction.id;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.close_auction(auction_id_input bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
declare
  auction_record public.auctions%rowtype;
  winning_team public.teams%rowtype;
begin
  select *
  into auction_record
  from auctions
  where id = auction_id_input
  for update;

  if auction_record.seller_team_id is not null then
    perform public.close_expired_auction(auction_id_input);
    return;
  end if;

  if auction_record.status <> 'active' then
    raise exception 'Leilão já está encerrado.';
  end if;

  if auction_record.winner_team_id is null then
    raise exception 'Leilão sem vencedor.';
  end if;

  update players
  set team_id = auction_record.winner_team_id
  where id = auction_record.player_id;

  update teams
  set budget = budget - auction_record.current_bid
  where id = auction_record.winner_team_id
  returning * into winning_team;

  INSERT INTO public.financial_transactions
    (team_id, team_name, transaction_type, amount, reason, balance_before, balance_after, created_at)
  SELECT winning_team.id, winning_team.name, 'debit', auction_record.current_bid,
    'Leilão de jogador #' || auction_record.id || ': ' || p.name, winning_team.budget + auction_record.current_bid, winning_team.budget, clock_timestamp()
  FROM public.players p WHERE p.id = auction_record.player_id AND winning_team.budget IS NOT NULL AND auction_record.current_bid > 0;

  update auctions
  set status = 'closed',
      closed_at = now()
  where id = auction_id_input;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.can_insert_internal_negotiation(p_buyer_team_id bigint, p_seller_team_id bigint, p_player_id bigint, p_created_by_team_id bigint, p_parent_id bigint, p_status text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
 IF auth.uid() IS NULL OR p_status <> 'pending'
  OR p_buyer_team_id IS NULL OR p_seller_team_id IS NULL
  OR p_buyer_team_id=p_seller_team_id
  OR p_created_by_team_id NOT IN (p_buyer_team_id,p_seller_team_id)
  OR NOT EXISTS (SELECT 1 FROM public.teams t
   WHERE t.id=p_created_by_team_id AND t.manager_id=auth.uid() and t.id=public.get_active_president_team_id()) THEN
   RETURN FALSE;
 END IF;
 IF EXISTS(select 1 from public.auctions a where a.player_id=p_player_id and a.seller_team_id is not null and a.status in ('active','paused')) THEN RETURN FALSE; END IF;
 IF p_parent_id IS NULL THEN
   RETURN p_created_by_team_id=p_buyer_team_id;
 END IF;
 RETURN EXISTS (SELECT 1 FROM public.negotiations parent
  WHERE parent.id=p_parent_id AND parent.status IN ('pending','countered')
    AND parent.player_id=p_player_id AND parent.buyer_team_id=p_buyer_team_id
    AND parent.seller_team_id=p_seller_team_id
    AND parent.created_by_team_id<>p_created_by_team_id);
END;
$function$
;

create or replace view public.bid_feed as  SELECT fz_bid_roster_reset_archive.feed_id,
    fz_bid_roster_reset_archive.item_type,
    fz_bid_roster_reset_archive.item_name,
    fz_bid_roster_reset_archive.staff_role,
    fz_bid_roster_reset_archive.origin_name,
    fz_bid_roster_reset_archive.destination_name,
    fz_bid_roster_reset_archive.amount,
    fz_bid_roster_reset_archive.pricing_type,
    fz_bid_roster_reset_archive.completed_at,
    fz_bid_roster_reset_archive.player_id,
    fz_bid_roster_reset_archive.coach_id,
    fz_bid_roster_reset_archive.origin_team_id,
    fz_bid_roster_reset_archive.destination_team_id
   FROM fz_bid_roster_reset_archive
UNION ALL
 SELECT live.feed_id,
    live.item_type,
    live.item_name,
    live.staff_role,
    live.origin_name,
    live.destination_name,
    live.amount,
    live.pricing_type,
    live.completed_at,
    live.player_id,
    live.coach_id,
    live.origin_team_id,
    live.destination_team_id
   FROM ( SELECT ('player-'::text || (th.id)::text) AS feed_id,
            'player'::text AS item_type,
            p.name AS item_name,
            NULL::text AS staff_role,
            COALESCE(st.name, ('Clube #'::text || (th.seller_team_id)::text)) AS origin_name,
            COALESCE(bt.name, ('Clube #'::text || (th.buyer_team_id)::text)) AS destination_name,
            th.amount,
            th.payment_type AS pricing_type,
            th.completed_at,
            th.player_id,
            NULL::bigint AS coach_id,
            th.seller_team_id AS origin_team_id,
            th.buyer_team_id AS destination_team_id
           FROM (((transfer_history th
             LEFT JOIN players p ON ((p.id = th.player_id)))
             LEFT JOIN teams st ON ((st.id = th.seller_team_id)))
             LEFT JOIN teams bt ON ((bt.id = th.buyer_team_id)))
        UNION ALL
         SELECT ('auction-player-'::text || (a.id)::text) AS feed_id,
            'player'::text AS item_type,
            p.name AS item_name,
            NULL::text AS staff_role,
            COALESCE((select seller.name from public.teams seller where seller.id=a.seller_team_id),'Mercado / Leilão'::text) AS origin_name,
            COALESCE(t.name, ('Clube #'::text || (a.winner_team_id)::text)) AS destination_name,
            COALESCE(a.current_bid, a.starting_value, (0)::numeric) AS amount,
            'auction'::text AS pricing_type,
            COALESCE(a.closed_at, a.ends_at, a.created_at) AS completed_at,
            a.player_id,
            NULL::bigint AS coach_id,
            a.seller_team_id AS origin_team_id,
            a.winner_team_id AS destination_team_id
           FROM ((auctions a
             LEFT JOIN players p ON ((p.id = a.player_id)))
             LEFT JOIN teams t ON ((t.id = a.winner_team_id)))
          WHERE ((a.status = 'closed'::text) AND (a.winner_team_id IS NOT NULL) AND (a.player_id IS NOT NULL) AND (NOT (EXISTS ( SELECT 1
                   FROM draft_transfers dt
                  WHERE ((dt.player_id = a.player_id) AND (dt.to_team_id = a.winner_team_id) AND (COALESCE(dt.amount, (0)::numeric) = COALESCE(a.current_bid, a.starting_value, (0)::numeric)))))))
        UNION ALL
         SELECT ('draft-player-'::text || (dt.id)::text) AS feed_id,
            'player'::text AS item_type,
            dt.player_name AS item_name,
            NULL::text AS staff_role,
            COALESCE(dt.from_team_name, 'Mercado / Draft'::text) AS origin_name,
            dt.to_team_name AS destination_name,
            dt.amount,
            dt.transfer_type AS pricing_type,
            dt.created_at AS completed_at,
            dt.player_id,
            NULL::bigint AS coach_id,
            dt.from_team_id AS origin_team_id,
            dt.to_team_id AS destination_team_id
           FROM draft_transfers dt
        UNION ALL
         SELECT ('auction-staff-'::text || (sa.id)::text) AS feed_id,
            'staff'::text AS item_type,
            c.name AS item_name,
            c.role AS staff_role,
            'Mercado / Leilão'::text AS origin_name,
            COALESCE(t.name, ('Clube #'::text || (sa.winner_team_id)::text)) AS destination_name,
            COALESCE(sa.current_bid, sa.starting_value, (0)::numeric) AS amount,
            'auction'::text AS pricing_type,
            COALESCE(sa.closed_at, sa.ends_at, sa.created_at) AS completed_at,
            NULL::bigint AS player_id,
            sa.coach_id,
            NULL::bigint AS origin_team_id,
            sa.winner_team_id AS destination_team_id
           FROM ((staff_auctions sa
             LEFT JOIN coaches c ON ((c.id = sa.coach_id)))
             LEFT JOIN teams t ON ((t.id = sa.winner_team_id)))
          WHERE ((sa.status = 'closed'::text) AND (sa.winner_team_id IS NOT NULL) AND (sa.coach_id IS NOT NULL) AND (NOT (EXISTS ( SELECT 1
                   FROM staff_draft_transfers sdt
                  WHERE ((sdt.coach_id = sa.coach_id) AND (sdt.to_team_id = sa.winner_team_id) AND (COALESCE(sdt.amount, (0)::numeric) = COALESCE(sa.current_bid, sa.starting_value, (0)::numeric)))))))
        UNION ALL
         SELECT ('staff-'::text || (sdt.id)::text) AS feed_id,
            'staff'::text AS item_type,
            sdt.coach_name AS item_name,
            c.role AS staff_role,
            COALESCE(sdt.from_team_name, 'Mercado / Draft'::text) AS origin_name,
            sdt.to_team_name AS destination_name,
            sdt.amount,
            sdt.transfer_type AS pricing_type,
            sdt.created_at AS completed_at,
            NULL::bigint AS player_id,
            sdt.coach_id,
            sdt.from_team_id AS origin_team_id,
            sdt.to_team_id AS destination_team_id
           FROM (staff_draft_transfers sdt
             LEFT JOIN coaches c ON ((c.id = sdt.coach_id)))
        UNION ALL
         SELECT player_release_bid_events.feed_id,
            'player'::text AS item_type,
            player_release_bid_events.item_name,
            NULL::text AS staff_role,
            player_release_bid_events.origin_name,
            'Mercado / Dispensa'::text AS destination_name,
            player_release_bid_events.amount,
            player_release_bid_events.pricing_type,
            player_release_bid_events.completed_at,
            player_release_bid_events.player_id,
            NULL::bigint AS coach_id,
            player_release_bid_events.origin_team_id,
            NULL::bigint AS destination_team_id
           FROM player_release_bid_events) live
  WHERE (NOT (EXISTS ( SELECT 1
           FROM fz_bid_roster_reset_archive archived
          WHERE (archived.feed_id = live.feed_id))));

CREATE OR REPLACE FUNCTION public.accept_internal_negotiation(p_negotiation_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid;
  v_my_team_id bigint;

  v_neg public.negotiations%rowtype;
  v_buyer public.teams%rowtype;
  v_seller public.teams%rowtype;
  v_target_player public.players%rowtype;

  v_window_id bigint;
  v_deferred boolean;
  v_season_number integer;
  v_window_number integer;
  v_window_opened_at timestamptz;

  v_due_season_number integer;
  v_due_transfer_window integer;

  v_immediate_payment numeric := 0;
  v_current_future_debt numeric := 0;
  v_projected_future_debt numeric := 0;

  v_existing_count integer := 0;
  v_new_count integer := 0;

  v_now timestamptz := now();

  v_exchange record;
  v_direction record;
begin
  -- ==========================================================
  -- AUTENTICAÇÃO
  -- ==========================================================
  v_user_id := auth.uid();

  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  select t.id
  into v_my_team_id
  from public.teams t
  where t.manager_id = v_user_id and t.id=public.get_active_president_team_id()
  limit 1;

  if v_my_team_id is null then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  perform pg_advisory_xact_lock(hashtext('friendzone_transfer_window'));

  -- ==========================================================
  -- TRAVA E CARREGA A NEGOCIAÇÃO
  -- ==========================================================
  select *
  into v_neg
  from public.negotiations
  where id = p_negotiation_id
  for update;

  if not found then
    raise exception 'NEGOTIATION_NOT_FOUND';
  end if;

  if v_neg.status not in ('pending', 'countered') then
    raise exception 'NEGOTIATION_NOT_AVAILABLE';
  end if;

  if
    v_my_team_id not in (
      v_neg.buyer_team_id,
      v_neg.seller_team_id
    )
    or v_neg.created_by_team_id = v_my_team_id
  then
    raise exception 'NOT_ALLOWED_TO_ACCEPT';
  end if;

  -- ==========================================================
  -- JANELA ABERTA
  -- ==========================================================
  select not exists (select 1 from public.transfer_windows where status = 'open')
  into v_deferred;

  select
    tw.id,
    tw.season_number,
    tw.window_number,
    tw.opened_at
  into
    v_window_id,
    v_season_number,
    v_window_number,
    v_window_opened_at
  from public.transfer_windows tw
  where tw.status = 'open' or v_deferred
  order by
    tw.season_number desc,
    tw.window_number desc
  limit 1
  for update;

  if v_window_id is null then
    raise exception 'MARKET_CLOSED';
  end if;

  if v_window_opened_at is null then
    raise exception 'WINDOW_WITHOUT_OPEN_DATE';
  end if;

  -- ==========================================================
  -- TRAVA CLUBES
  -- ordem por ID para reduzir risco de deadlock
  -- ==========================================================
  perform 1
  from public.teams t
  where t.id in (
    v_neg.buyer_team_id,
    v_neg.seller_team_id
  )
  order by t.id
  for update;

  select *
  into v_buyer
  from public.teams
  where id = v_neg.buyer_team_id;

  if not found then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  select *
  into v_seller
  from public.teams
  where id = v_neg.seller_team_id;

  if not found then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  -- ==========================================================
  -- PAGAMENTO IMEDIATO
  -- ==========================================================
  if coalesce(v_neg.installments, 1) = 2 then
    v_immediate_payment :=
      coalesce(v_neg.installment_1, 0);
  else
    v_immediate_payment :=
      coalesce(v_neg.amount, 0);
  end if;

  if v_immediate_payment < 0 then
    raise exception 'INVALID_PAYMENT';
  end if;

  if coalesce(v_neg.amount,0)<0 or
     (coalesce(v_neg.installments,1)=2 and coalesce(v_neg.installment_1,0)+coalesce(v_neg.installment_2,0)<>coalesce(v_neg.amount,0)) then
    raise exception 'INVALID_INSTALLMENT_TOTAL';
  end if;
  if exists (select 1 from public.negotiation_installments ni
             where ni.payer_team_id=v_neg.buyer_team_id and ni.status='failed') then
    raise exception 'TRANSFER_BAN_OUTSTANDING_DEBT';
  end if;
  if coalesce(v_buyer.budget, 0) < v_immediate_payment then
    raise exception 'INSUFFICIENT_BUDGET';
  end if;

  -- ==========================================================
  -- FAIR PLAY FINANCEIRO
  -- dívida futura total <= R$ 30M
  -- pending + failed
  -- ==========================================================
  if
    coalesce(v_neg.installments, 1) = 2
    and coalesce(v_neg.installment_2, 0) > 0
  then
    select
      coalesce(
        sum(ni.amount),
        0
      )
    into v_current_future_debt
    from public.negotiation_installments ni
    where
      ni.payer_team_id =
        v_neg.buyer_team_id
      and ni.status in (
        'pending',
        'failed'
      );

    v_projected_future_debt :=
      v_current_future_debt +
      coalesce(
        v_neg.installment_2,
        0
      );

    if v_projected_future_debt > 30000000 then
      raise exception 'FAIR_PLAY_LIMIT';
    end if;
  end if;

  -- ==========================================================
  -- PROPRIEDADE DO JOGADOR PRINCIPAL
  -- ==========================================================
  select *
  into v_target_player
  from public.players
  where id = v_neg.player_id
  for update;

  if not found then
    raise exception 'PLAYER_NOT_FOUND';
  end if;

  if
    v_target_player.team_id is distinct from
    v_neg.seller_team_id
  then
    raise exception 'PLAYER_OWNERSHIP_CHANGED';
  end if;

  -- ==========================================================
  -- TRAVA E VALIDA JOGADORES DE TROCA
  -- ==========================================================
  for v_exchange in
    select
      np.id,
      np.player_id,
      np.from_team_id,
      np.to_team_id
    from public.negotiation_players np
    where np.negotiation_id = v_neg.id
    order by np.player_id
  loop
    if
      v_exchange.from_team_id is null
      or v_exchange.to_team_id is null
    then
      raise exception 'INVALID_EXCHANGE_DIRECTION';
    end if;

    perform 1
    from public.players p
    where
      p.id = v_exchange.player_id
      and p.team_id =
        v_exchange.from_team_id
    for update;

    if not found then
      raise exception 'PLAYER_OWNERSHIP_CHANGED';
    end if;
  end loop;

  -- ==========================================================
  if exists (
    select 1 from public.negotiations n
    where n.status = 'future_transfer'
      and exists (
        select 1 from (
          select n.player_id as id
          union select np.player_id from public.negotiation_players np where np.negotiation_id = n.id
        ) reserved
        where reserved.id = v_neg.player_id or reserved.id in (
          select np.player_id from public.negotiation_players np where np.negotiation_id = v_neg.id
        )
      )
  ) then
    raise exception 'PLAYER_ALREADY_SCHEDULED';
  end if;

  if exists(select 1 from public.auctions a where a.seller_team_id is not null and a.status in ('active','paused')
    and (a.player_id=v_neg.player_id or a.player_id in(select np.player_id from public.negotiation_players np where np.negotiation_id=v_neg.id))) then
    raise exception 'PLAYER_IN_SECONDARY_AUCTION';
  end if;

  -- LIMITE DE 2 JOGADORES
  -- POR DIREÇÃO / POR JANELA
  --
  -- Ex:
  -- A -> B máximo 2
  -- B -> A possui seu próprio limite de 2
  --
  -- Principal + jogadores de troca contam.
  -- ==========================================================
  for v_direction in
    with new_movements as (
      select
        v_neg.seller_team_id::bigint
          as from_team_id,
        v_neg.buyer_team_id::bigint
          as to_team_id,
        1::integer
          as qty

      union all

      select
        np.from_team_id::bigint,
        np.to_team_id::bigint,
        1::integer
      from public.negotiation_players np
      where
        np.negotiation_id = v_neg.id
        and np.from_team_id is not null
        and np.to_team_id is not null
    )
    select
      nm.from_team_id,
      nm.to_team_id,
      sum(nm.qty)::integer as qty
    from new_movements nm
    group by
      nm.from_team_id,
      nm.to_team_id
  loop
    v_new_count :=
      v_direction.qty;

    select
      (
        select count(*)
        from public.transfer_history th
        where
          th.completed_at >=
            v_window_opened_at
          and th.seller_team_id =
            v_direction.from_team_id
          and th.buyer_team_id =
            v_direction.to_team_id
      )
      +
      (
        select count(*)
        from public.negotiation_players np
        join public.transfer_history th
          on th.negotiation_id =
            np.negotiation_id
        where
          th.completed_at >=
            v_window_opened_at
          and np.from_team_id =
            v_direction.from_team_id
          and np.to_team_id =
            v_direction.to_team_id
      )
    into v_existing_count;

    if v_deferred then
      select count(*) into v_existing_count
      from (
        select n.id from public.negotiations n
        where n.status = 'future_transfer' and n.paid_on_accept
          and n.seller_team_id = v_direction.from_team_id and n.buyer_team_id = v_direction.to_team_id
        union all
        select np.negotiation_id from public.negotiation_players np
        join public.negotiations n on n.id = np.negotiation_id
        where n.status = 'future_transfer' and n.paid_on_accept
          and np.from_team_id = v_direction.from_team_id and np.to_team_id = v_direction.to_team_id
      ) scheduled;
    end if;

    if
      v_existing_count +
      v_new_count >
      2
    then
      raise exception
        'TRANSFER_LIMIT';
    end if;
  end loop;

  -- ==========================================================
  -- EVITA SEGUNDA PARCELA DUPLICADA
  -- ==========================================================
  if exists (
    select 1
    from public.negotiation_installments ni
    where
      ni.negotiation_id =
        v_neg.id
      and ni.installment_number = 2
  ) then
    raise exception 'NEGOTIATION_ALREADY_PROCESSED';
  end if;

  if exists (
    select 1
    from public.transfer_history th
    where th.negotiation_id = v_neg.id
  ) then
    raise exception 'NEGOTIATION_ALREADY_PROCESSED';
  end if;

  -- ==========================================================
  -- MOVIMENTAÇÃO FINANCEIRA IMEDIATA
  -- ==========================================================
  update public.teams
  set budget =
    coalesce(
      budget,
      0
    ) -
    v_immediate_payment
  where id =
    v_neg.buyer_team_id;

  -- O vendedor recebe 100% no aceite. Dívida futura pertence ao sistema.
  update public.teams
  set budget=coalesce(budget,0)+coalesce(v_neg.amount,0)
  where id=v_neg.seller_team_id;

  if v_immediate_payment>0 then
    insert into public.financial_transactions
    (team_id,team_name,transaction_type,amount,reason,balance_before,balance_after,admin_user_id)
    values (v_buyer.id,v_buyer.name,'debit',v_immediate_payment,
       format('Mercado interno | Compra jogador #%s | Entrada paga | Dívida ao sistema: %s | Negociação #%s',
          v_neg.player_id,coalesce(v_neg.amount,0)-v_immediate_payment,v_neg.id),
       coalesce(v_buyer.budget,0),coalesce(v_buyer.budget,0)-v_immediate_payment,v_user_id);
  end if;
  if coalesce(v_neg.amount,0)>0 then
    insert into public.financial_transactions
    (team_id,team_name,transaction_type,amount,reason,balance_before,balance_after,admin_user_id)
    values (v_seller.id,v_seller.name,'credit',v_neg.amount,
       format('Mercado interno | Venda integral antecipada jogador #%s | Negociação #%s | Parcelas futuras devidas ao sistema',
           v_neg.player_id,v_neg.id),
       coalesce(v_seller.budget,0),coalesce(v_seller.budget,0)+v_neg.amount,v_user_id);
  end if;

  -- ==========================================================
  if not v_deferred then
  -- TRANSFERE JOGADOR PRINCIPAL
  -- ==========================================================
  update public.players
  set team_id =
    v_neg.buyer_team_id
  where id =
    v_neg.player_id;

  -- ==========================================================
  -- TRANSFERE JOGADORES DE TROCA
  -- ==========================================================
  update public.players p
  set team_id =
    np.to_team_id
  from public.negotiation_players np
  where
    np.negotiation_id =
      v_neg.id
    and p.id =
      np.player_id;
  end if;

  -- ==========================================================
  -- SEGUNDA PARCELA
  -- janela 1 -> mesma temporada, janela 2
  -- janela 2 -> próxima temporada, janela 1
  -- ==========================================================
  if
    coalesce(v_neg.installments, 1) = 2
    and coalesce(v_neg.installment_2, 0) > 0
  then
    if v_deferred then
      -- A segunda parcela vence na janela posterior à transferência.
      v_due_season_number := v_season_number + 1;
      v_due_transfer_window := v_window_number;
    elsif v_window_number = 1 then
      v_due_season_number :=
        v_season_number;
      v_due_transfer_window := 2;
    else
      v_due_season_number :=
        v_season_number + 1;
      v_due_transfer_window := 1;
    end if;

    insert into public.negotiation_installments (
      negotiation_id,
      payer_team_id,
      receiver_team_id,
      seller_paid_upfront,
      installment_number,
      amount,
      status,
      due_season_number,
      due_transfer_window
    )
    values (
      v_neg.id,
      v_neg.buyer_team_id,
      v_neg.seller_team_id,
      true,
      2,
      coalesce(
        v_neg.installment_2,
        0
      ),
      'pending',
      v_due_season_number,
      v_due_transfer_window
    );
  end if;

  -- ==========================================================
  -- NEGOCIAÇÃO ACEITA
  -- ==========================================================
  update public.negotiations
  set
    status = case when v_deferred then 'future_transfer' else 'accepted' end,
    paid_on_accept = v_deferred,
    accepted_at = v_now,
    updated_at = v_now
  where id = v_neg.id;

  -- ==========================================================
  -- HISTÓRICO / BID
  -- ==========================================================
  if not v_deferred then
  insert into public.transfer_history (
    negotiation_id,
    player_id,
    buyer_team_id,
    seller_team_id,
    amount,
    payment_type,
    installments,
    installment_1,
    installment_2,
    completed_at
  )
  values (
    v_neg.id,
    v_neg.player_id,
    v_neg.buyer_team_id,
    v_neg.seller_team_id,
    coalesce(
      v_neg.amount,
      0
    ),
    v_neg.payment_type,
    coalesce(
      v_neg.installments,
      1
    ),
    coalesce(
      v_neg.installment_1,
      0
    ),
    coalesce(
      v_neg.installment_2,
      0
    ),
    v_now
  );
  end if;

  -- ==========================================================
  -- CONTRAPROPOSTA
  -- ==========================================================
  if
    v_neg.parent_negotiation_id
    is not null
  then
    update public.negotiations
    set
      status = 'countered',
      updated_at = v_now
    where
      id =
        v_neg.parent_negotiation_id
      and status not in (
        'accepted',
        'rejected',
        'cancelled'
      );
  end if;

  return jsonb_build_object(
    'success',
    true,

    'message',
    case when v_deferred then 'Pagamento registrado. Transferência agendada para a abertura da janela.'
         else 'Negociação aceita com sucesso!' end,
    'future_transfer', v_deferred,

    'negotiation_id',
    v_neg.id,

    'player_id',
    v_neg.player_id,

    'buyer_team_id',
    v_neg.buyer_team_id,

    'seller_team_id',
    v_neg.seller_team_id,

    'immediate_payment',
    v_immediate_payment,
    'seller_received',coalesce(v_neg.amount,0),
    'debt_to_system',coalesce(v_neg.amount,0)-v_immediate_payment,

    'future_installment',
    case
      when
        coalesce(
          v_neg.installments,
          1
        ) = 2
      then
        coalesce(
          v_neg.installment_2,
          0
        )
      else
        0
    end,

    'season_number',
    v_season_number,

    'window_number',
    v_window_number
  );
end;
$function$
;
CREATE OR REPLACE FUNCTION public.accept_transfer_offer(p_negotiation_id bigint)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE

  v_team public.teams%rowtype;

  v_negotiation public.transfer_negotiations%rowtype;

  v_offer public.transfer_offers%rowtype;

  v_proposer public.teams%rowtype;

  v_receiver public.teams%rowtype;

  v_player_record record;

  v_market_open boolean := false;

BEGIN

  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'NOT_AUTHENTICATED';
  END IF;


  SELECT *
  INTO v_team
  FROM public.teams
  WHERE manager_id = auth.uid() and id=public.get_active_president_team_id();


  IF NOT FOUND THEN
    RAISE EXCEPTION 'TEAM_NOT_FOUND';
  END IF;


  SELECT *
  INTO v_negotiation
  FROM public.transfer_negotiations
  WHERE id = p_negotiation_id
  FOR UPDATE;


  IF NOT FOUND THEN
    RAISE EXCEPTION 'NEGOTIATION_NOT_FOUND';
  END IF;


  IF v_negotiation.current_responder_team_id
     <> v_team.id THEN
    RAISE EXCEPTION 'NOT_YOUR_TURN';
  END IF;


  IF v_negotiation.status NOT IN (
    'pending',
    'countered'
  ) THEN
    RAISE EXCEPTION 'NEGOTIATION_NOT_ACTIVE';
  END IF;


  SELECT *
  INTO v_offer
  FROM public.transfer_offers
  WHERE
    negotiation_id = v_negotiation.id
    AND offer_status = 'pending'
  ORDER BY offer_number DESC
  LIMIT 1
  FOR UPDATE;


  IF NOT FOUND THEN
    RAISE EXCEPTION 'ACTIVE_OFFER_NOT_FOUND';
  END IF;


  SELECT *
  INTO v_proposer
  FROM public.teams
  WHERE id = v_offer.proposed_by_team_id
  FOR UPDATE;


  SELECT *
  INTO v_receiver
  FROM public.teams
  WHERE id = v_offer.receiving_team_id
  FOR UPDATE;


  IF v_offer.cash_from_proposer
     > COALESCE(
       v_proposer.budget,
       0
     ) THEN
    RAISE EXCEPTION 'PROPOSER_INSUFFICIENT_BUDGET';
  END IF;


  IF v_offer.cash_from_receiver
     > COALESCE(
       v_receiver.budget,
       0
     ) THEN
    RAISE EXCEPTION 'RECEIVER_INSUFFICIENT_BUDGET';
  END IF;


  -- =========================================================
  -- VALIDAR PROPRIEDADE ATUAL DOS JOGADORES
  -- =========================================================

  FOR v_player_record IN

    SELECT *
    FROM public.transfer_offer_players
    WHERE offer_id = v_offer.id

  LOOP

    perform 1 from public.players where id=v_player_record.player_id for update;
    if exists(select 1 from public.auctions a where a.player_id=v_player_record.player_id and a.seller_team_id is not null and a.status in ('active','paused')) then
      raise exception 'PLAYER_IN_SECONDARY_AUCTION';
    end if;
    IF NOT EXISTS (
      SELECT 1
      FROM public.players
      WHERE
        id = v_player_record.player_id
        AND team_id =
          v_player_record.from_team_id
    ) THEN
      RAISE EXCEPTION 'PLAYER_CHANGED_TEAM';
    END IF;

  END LOOP;


  SELECT market_open
  INTO v_market_open
  FROM public.transfer_market_settings
  WHERE id = 1;


  -- =========================================================
  -- MERCADO FECHADO = TRANSFERENCIA FUTURA
  -- =========================================================

  IF COALESCE(
    v_market_open,
    false
  ) = false THEN


    INSERT INTO public.transfer_player_locks (
      player_id,
      negotiation_id
    )
    SELECT
      player_id,
      v_negotiation.id
    FROM public.transfer_offer_players
    WHERE offer_id = v_offer.id
    ON CONFLICT (player_id)
    DO NOTHING;


    UPDATE public.transfer_offers
    SET offer_status = 'accepted'
    WHERE id = v_offer.id;


    UPDATE public.transfer_negotiations
    SET
      status = 'future_transfer',
      accepted_at = now(),
      current_responder_team_id = NULL,
      updated_at = now()
    WHERE id = v_negotiation.id;


    INSERT INTO public.transfer_negotiation_events (
      negotiation_id,
      event_type,
      team_id,
      team_name,
      description
    )
    VALUES (
      v_negotiation.id,
      'future_transfer',
      v_team.id,
      v_team.name,
      'Proposta aceita como transferência futura.'
    );


    RETURN 'FUTURE_TRANSFER';

  END IF;


  -- =========================================================
  -- MERCADO ABERTO = EXECUTAR IMEDIATAMENTE
  -- =========================================================


  IF v_offer.cash_from_proposer > 0 THEN

    UPDATE public.teams
    SET budget =
      budget -
      v_offer.cash_from_proposer
    WHERE id = v_proposer.id;


    UPDATE public.teams
    SET budget =
      budget +
      v_offer.cash_from_proposer
    WHERE id = v_receiver.id;

  END IF;


  IF v_offer.cash_from_receiver > 0 THEN

    UPDATE public.teams
    SET budget =
      budget -
      v_offer.cash_from_receiver
    WHERE id = v_receiver.id;


    UPDATE public.teams
    SET budget =
      budget +
      v_offer.cash_from_receiver
    WHERE id = v_proposer.id;

  END IF;


  UPDATE public.players p
  SET team_id = v_receiver.id
  FROM public.transfer_offer_players op
  WHERE
    op.offer_id = v_offer.id
    AND op.player_id = p.id
    AND op.side = 'proposer';


  UPDATE public.players p
  SET team_id = v_proposer.id
  FROM public.transfer_offer_players op
  WHERE
    op.offer_id = v_offer.id
    AND op.player_id = p.id
    AND op.side = 'receiver';


  UPDATE public.transfer_offers
  SET offer_status = 'accepted'
  WHERE id = v_offer.id;


  UPDATE public.transfer_negotiations
  SET
    status = 'completed',
    accepted_at = now(),
    completed_at = now(),
    current_responder_team_id = NULL,
    updated_at = now()
  WHERE id = v_negotiation.id;


  INSERT INTO public.transfer_negotiation_events (
    negotiation_id,
    event_type,
    team_id,
    team_name,
    description
  )
  VALUES (
    v_negotiation.id,
    'completed',
    v_team.id,
    v_team.name,
    'Negociação aceita e concluída.'
  );


  RETURN 'COMPLETED';

END;
$function$
;
CREATE OR REPLACE FUNCTION public.propose_player_loan(p_player_id bigint, p_borrower_team_id bigint, p_amount numeric, p_duration text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_team bigint; v_lender bigint; v_id bigint;
begin
 select id into v_team from public.teams where manager_id=auth.uid() and id=public.get_active_president_team_id() limit 1;
 if v_team is null then raise exception 'NOT_AUTHENTICATED_TEAM'; end if;
 select team_id into v_lender from public.players where id=p_player_id for update;
 if exists(select 1 from public.auctions a where a.player_id=p_player_id and a.seller_team_id is not null and a.status in ('active','paused')) then raise exception 'PLAYER_IN_SECONDARY_AUCTION'; end if;
 if v_lender is null or v_lender=p_borrower_team_id then raise exception 'INVALID_LOAN'; end if;
 if v_team not in (v_lender,p_borrower_team_id) then raise exception 'NOT_PARTICIPANT'; end if;
 if p_amount is null or p_amount<0 or p_duration not in ('next_window','end_season') then raise exception 'INVALID_TERMS'; end if;
 if exists(select 1 from public.player_loans where player_id=p_player_id and status in ('pending','active')) then raise exception 'PLAYER_ALREADY_IN_LOAN'; end if;
 insert into public.player_loans(player_id,lender_team_id,borrower_team_id,amount,duration,created_by_team_id)
 values(p_player_id,v_lender,p_borrower_team_id,p_amount,p_duration,v_team) returning id into v_id;
 return v_id;
end $function$
;
CREATE OR REPLACE FUNCTION public.accept_player_loan(p_loan_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_team bigint; v_loan public.player_loans%rowtype; v_window record; v_sales int; v_loans int; v_budget numeric;
begin
 select id into v_team from public.teams where manager_id=auth.uid() and id=public.get_active_president_team_id() limit 1;
 if v_team is null then raise exception 'NOT_AUTHENTICATED_TEAM'; end if;
 select * into v_loan from public.player_loans where id=p_loan_id for update;
 if not found or v_loan.status<>'pending' then raise exception 'LOAN_NOT_PENDING'; end if;
 if v_team not in (v_loan.lender_team_id,v_loan.borrower_team_id) or v_team=v_loan.created_by_team_id then raise exception 'NOT_AUTHORIZED_TO_ACCEPT'; end if;
 select season_number,window_number,opened_at into v_window from public.transfer_windows where status='open' order by season_number desc,window_number desc,id desc limit 1;
 if not found then raise exception 'TRANSFER_WINDOW_CLOSED'; end if;
 perform 1 from public.players where id=v_loan.player_id and team_id=v_loan.lender_team_id for update;
 if not found then raise exception 'PLAYER_CHANGED_TEAM'; end if;
 if exists(select 1 from public.auctions a where a.player_id=v_loan.player_id and a.seller_team_id is not null and a.status in ('active','paused')) then raise exception 'PLAYER_IN_SECONDARY_AUCTION'; end if;
 select (
   select count(*) from public.transfer_history h
   where h.seller_team_id=v_loan.lender_team_id and h.buyer_team_id=v_loan.borrower_team_id
     and h.completed_at>=v_window.opened_at
 ) + (
   select count(*) from public.negotiation_players np
   join public.transfer_history h on h.negotiation_id=np.negotiation_id
   where np.from_team_id=v_loan.lender_team_id and np.to_team_id=v_loan.borrower_team_id
     and h.completed_at>=v_window.opened_at
 ) into v_sales;
 select count(*) into v_loans from public.player_loans where lender_team_id=v_loan.lender_team_id and borrower_team_id=v_loan.borrower_team_id and status in ('active','returned') and season_number=v_window.season_number and window_number=v_window.window_number;
 if v_sales+v_loans>=2 then raise exception 'TWO_PLAYER_LIMIT_REACHED'; end if;
 select coalesce(budget,0) into v_budget from public.teams where id=v_loan.borrower_team_id for update;
 if v_budget<v_loan.amount then raise exception 'INSUFFICIENT_BUDGET'; end if;
 update public.teams set budget=budget-v_loan.amount where id=v_loan.borrower_team_id;
 update public.teams set budget=budget+v_loan.amount where id=v_loan.lender_team_id;
 update public.players set team_id=v_loan.borrower_team_id where id=v_loan.player_id;
 update public.player_loans set status='active',accepted_at=now(),season_number=v_window.season_number,window_number=v_window.window_number where id=p_loan_id;
 return jsonb_build_object('success',true,'loan_id',p_loan_id,'amount',v_loan.amount);
end $function$
;