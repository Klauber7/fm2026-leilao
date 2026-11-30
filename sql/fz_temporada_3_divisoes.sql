insert into public.fz_competition_teams (season_id, competition_id, team_id)
select season.id, 'serie_b', team.id
from public.fz_seasons season
cross join public.teams team
where season.year = 2027 and team.id in (32, 33, 35, 39)
on conflict do nothing;

insert into public.fz_competition_teams (season_id, competition_id, team_id)
select next_season.id, 'premier', standings.team_id
from public.fz_seasons next_season
join public.fz_seasons previous_season on previous_season.year = 2026
join public.fz_premier_standings standings on standings.season_id = previous_season.id
where next_season.year = 2027 and standings.games > 0
  and not exists (
    select 1
    from public.fz_competition_teams entry
    where entry.season_id = next_season.id
      and entry.competition_id = 'serie_b'
      and entry.team_id = standings.team_id
  )
on conflict do nothing;

do $$
declare
  premier_count integer;
  serie_b_count integer;
  distinct_clubs integer;
begin
  select count(*) filter (where competition_id = 'premier'),
         count(*) filter (where competition_id = 'serie_b'),
         count(distinct team_id)
  into premier_count, serie_b_count, distinct_clubs
  from public.fz_competition_teams
  where season_id = (select id from public.fz_seasons where year = 2027)
    and competition_id in ('premier', 'serie_b');

  if premier_count <> 16 or serie_b_count <> 14 or distinct_clubs <> 30 then
    raise exception 'A Temporada 3 precisa de 16 clubes na Série A e 14 na Série B, sem sobreposição';
  end if;
end;
$$;
