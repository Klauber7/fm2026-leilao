alter table public.auction_settings
  add column staff_auctions_open_at timestamptz;

create function public.staff_auctions_are_open()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select exists (
    select 1
    from public.auction_settings
    where id = 1
      and (player_auctions_open or staff_auctions_open_at <= statement_timestamp())
  );
$$;

revoke execute on function public.staff_auctions_are_open() from public, anon;
grant execute on function public.staff_auctions_are_open() to authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_staff_auction(coach_id_input bigint, starting_value_input numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid;
  v_team public.teams%rowtype;
  v_coach public.coaches%rowtype;
  v_existing public.staff_auctions%rowtype;
  v_new public.staff_auctions%rowtype;
  v_committed_players numeric := 0;
  v_committed_staff numeric := 0;
  v_available_budget numeric := 0;
begin
  v_user_id := auth.uid();
  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  if not public.staff_auctions_are_open() then
    raise exception 'TRANSFER_WINDOW_CLOSED';
  end if;

  if starting_value_input is null or starting_value_input <= 0 then
    raise exception 'INVALID_STARTING_VALUE';
  end if;

  select * into v_team
  from public.teams
  where manager_id = v_user_id
  limit 1
  for update;

  if not found then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  select * into v_coach
  from public.coaches
  where id = coach_id_input
  for update;

  if not found then
    raise exception 'STAFF_NOT_FOUND';
  end if;

  if v_coach.team_id is not null then
    raise exception 'STAFF_ALREADY_CONTRACTED';
  end if;

  select * into v_existing
  from public.staff_auctions
  where coach_id = v_coach.id and status = 'active'
  order by id desc
  limit 1;

  if found then
    return jsonb_build_object(
      'success', true,
      'auction_id', v_existing.id,
      'coach_id', v_coach.id,
      'coach_name', v_coach.name,
      'ends_at', v_existing.ends_at,
      'existing', true
    );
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

  if starting_value_input > v_available_budget then
    raise exception 'INSUFFICIENT_AVAILABLE_BUDGET';
  end if;

  insert into public.staff_auctions (
    coach_id,
    starting_value,
    current_bid,
    winner_team_id,
    status,
    ends_at
  ) values (
    v_coach.id,
    starting_value_input,
    starting_value_input,
    v_team.id,
    'active',
    now() + interval '1 hour'
  )
  returning * into v_new;

  insert into public.staff_bids (
    staff_auction_id,
    coach_id,
    team_id,
    team_name,
    amount,
    created_at
  ) values (
    v_new.id,
    v_coach.id,
    v_team.id,
    v_team.name,
    starting_value_input,
    now()
  );

  return jsonb_build_object(
    'success', true,
    'auction_id', v_new.id,
    'coach_id', v_coach.id,
    'coach_name', v_coach.name,
    'ends_at', v_new.ends_at,
    'existing', false
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.place_staff_bid(staff_auction_id_input bigint, amount_input numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid;
  v_team public.teams%rowtype;
  v_auction public.staff_auctions%rowtype;
  v_current_value numeric := 0;
  v_minimum_bid numeric;
  v_committed_players numeric := 0;
  v_committed_staff numeric := 0;
  v_available_budget numeric := 0;
begin
  v_user_id := auth.uid();
  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  if not public.staff_auctions_are_open() then
    raise exception 'TRANSFER_WINDOW_CLOSED';
  end if;

  if staff_auction_id_input is null or staff_auction_id_input <= 0 then
    raise exception 'AUCTION_NOT_FOUND';
  end if;

  if amount_input is null or amount_input <= 0 then
    raise exception 'INVALID_BID';
  end if;

  select * into v_team
  from public.teams
  where manager_id = v_user_id
  limit 1
  for update;

  if not found then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  select * into v_auction
  from public.staff_auctions
  where id = staff_auction_id_input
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

  if exists (
    select 1 from public.coaches
    where id = v_auction.coach_id
      and team_id is not null
  ) then
    raise exception 'STAFF_ALREADY_CONTRACTED';
  end if;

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
    and winner_team_id = v_team.id;

  select coalesce(sum(current_bid), 0)
  into v_committed_staff
  from public.staff_auctions
  where status = 'active'
    and winner_team_id = v_team.id
    and id <> v_auction.id;

  v_available_budget := coalesce(v_team.budget, 0)
    - coalesce(v_committed_players, 0)
    - coalesce(v_committed_staff, 0);

  if amount_input > v_available_budget then
    raise exception 'INSUFFICIENT_AVAILABLE_BUDGET';
  end if;

  insert into public.staff_bids (
    staff_auction_id,
    coach_id,
    team_id,
    team_name,
    amount,
    created_at
  ) values (
    v_auction.id,
    v_auction.coach_id,
    v_team.id,
    v_team.name,
    amount_input,
    now()
  );

  update public.staff_auctions
  set current_bid = amount_input,
      winner_team_id = v_team.id,
      ends_at = now() + interval '1 hour'
  where id = v_auction.id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.require_open_transfer_window_for_staff_auction()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if not public.staff_auctions_are_open() then
    raise exception 'TRANSFER_WINDOW_CLOSED';
  end if;
  return new;
end;
$function$;
