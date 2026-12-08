create or replace function internal_market_private.player_future_transfer_destination(p_player_id bigint)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select t.name
  from (
    select n.buyer_team_id as team_id, n.accepted_at, n.id
    from public.negotiations n
    where n.player_id = p_player_id and n.status = 'future_transfer' and n.paid_on_accept
    union all
    select np.to_team_id, n.accepted_at, n.id
    from public.negotiation_players np
    join public.negotiations n on n.id = np.negotiation_id
    where np.player_id = p_player_id and n.status = 'future_transfer' and n.paid_on_accept
  ) deal
  join public.teams t on t.id = deal.team_id
  order by deal.accepted_at desc nulls last, deal.id desc
  limit 1;
$$;

revoke all on function internal_market_private.player_future_transfer_destination(bigint)
  from public, anon, authenticated;
grant execute on function internal_market_private.player_future_transfer_destination(bigint)
  to anon, authenticated;

create or replace function public.player_future_transfer_destination(p_player_id bigint)
returns text
language sql
stable
security invoker
set search_path = ''
return internal_market_private.player_future_transfer_destination(p_player_id);

revoke all on function public.player_future_transfer_destination(bigint)
  from public, anon, authenticated;
grant execute on function public.player_future_transfer_destination(bigint)
  to anon, authenticated;
