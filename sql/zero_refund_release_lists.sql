create table public.zero_refund_release_lists (
  team_id bigint primary key references public.teams(id),
  player_ids bigint[] not null check (cardinality(player_ids) between 1 and 3),
  player_names text[] not null check (cardinality(player_names) = cardinality(player_ids)),
  created_at timestamptz not null default now()
);

alter table public.zero_refund_release_lists enable row level security;
revoke all on public.zero_refund_release_lists from public, anon, authenticated;
grant select on public.zero_refund_release_lists to authenticated;

create policy read_own_zero_refund_release_list
  on public.zero_refund_release_lists for select to authenticated
  using (exists (
    select 1 from public.teams
    where teams.id = team_id and teams.manager_id = (select auth.uid())
  ));

create function private.submit_zero_refund_release_list(p_player_ids bigint[])
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_team_id bigint;
  v_player public.players%rowtype;
  v_player_names text[] := '{}';
  v_receipt public.zero_refund_release_lists%rowtype;
begin
  if v_user is null then raise exception 'NOT_AUTHENTICATED'; end if;
  if coalesce(cardinality(p_player_ids), 0) not between 1 and 3
     or array_ndims(p_player_ids) <> 1
     or (select count(distinct id) from unnest(p_player_ids) as input(id)) <> cardinality(p_player_ids) then
    raise exception 'INVALID_RELEASE_LIST';
  end if;

  select id into v_team_id from public.teams
    where manager_id = v_user order by id limit 1 for update;
  if not found then raise exception 'TEAM_NOT_FOUND'; end if;
  if exists (select 1 from public.zero_refund_release_lists where team_id = v_team_id) then
    raise exception 'RELEASE_LIST_ALREADY_SUBMITTED';
  end if;

  for v_player in
    select * from public.players where id = any(p_player_ids) order by id for update
  loop
    if v_player.team_id is distinct from v_team_id then raise exception 'PLAYER_NOT_OWNED'; end if;
    if coalesce(v_player.drafted, false) then raise exception 'DRAFT_PLAYER_LOCKED'; end if;
    if exists (
      select 1 from public.player_loans where player_id = v_player.id and status in ('pending', 'active')
    ) then raise exception 'PLAYER_ON_LOAN'; end if;
    if exists (
      select 1 from public.negotiations where player_id = v_player.id and status in ('pending', 'countered')
    ) or exists (
      select 1 from public.transfer_player_locks where player_id = v_player.id
    ) or exists (
      select 1 from public.auctions where player_id = v_player.id and status in ('active', 'paused')
    ) then raise exception 'PLAYER_IN_NEGOTIATION'; end if;
    v_player_names := array_append(v_player_names, v_player.name);
  end loop;

  if cardinality(v_player_names) <> cardinality(p_player_ids) then raise exception 'PLAYER_NOT_FOUND'; end if;

  insert into public.zero_refund_release_lists (team_id, player_ids, player_names)
    values (v_team_id, array(select id from unnest(p_player_ids) as input(id) order by id), v_player_names)
    returning * into v_receipt;

  update public.players set team_id = null, team = null, available = true where id = any(p_player_ids);

  return jsonb_build_object('player_names', v_receipt.player_names);
end $$;

revoke all on function private.submit_zero_refund_release_list(bigint[]) from public, anon;
grant execute on function private.submit_zero_refund_release_list(bigint[]) to authenticated;

create function public.submit_zero_refund_release_list(p_player_ids bigint[])
returns jsonb
language sql security invoker set search_path = '' as $$
  select private.submit_zero_refund_release_list(p_player_ids);
$$;

revoke all on function public.submit_zero_refund_release_list(bigint[]) from public, anon;
grant execute on function public.submit_zero_refund_release_list(bigint[]) to authenticated;
