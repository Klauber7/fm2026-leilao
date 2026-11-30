alter table public.fz_competitions drop constraint fz_competitions_id_check;
alter table public.fz_competitions add constraint fz_competitions_id_check
  check (id in ('premier', 'friendzone_cup', 'champions_cup', 'super_cup', 'serie_b'));

create table public.fz_competition_teams (
  season_id bigint not null references public.fz_seasons(id),
  competition_id text not null references public.fz_competitions(id),
  team_id bigint not null references public.teams(id),
  primary key (season_id, competition_id, team_id)
);

alter table public.fz_competition_teams enable row level security;
grant select on public.fz_competition_teams to authenticated;
create policy "Competition entries are visible to signed-in users"
  on public.fz_competition_teams for select to authenticated using (true);

insert into public.fz_competitions (id, name, format)
values ('serie_b', 'FriendZone Série B', 'league');

insert into public.fz_seasons (year, status)
values (2027, 'draft')
on conflict (year) do nothing;

-- Reuse the existing Cruzeiro record and preserve each club's identity.
create temporary table serie_b_clubs (name text primary key) on commit drop;
insert into serie_b_clubs (name) values
  ('Manchester United FZ'), ('Bayer Munich FZ'), ('AS Roma FZ'),
  ('Borussia Dortmund FZ'), ('River Plate FZ'), ('Sporting FZ'),
  ('PSG FZ'), ('Boca Jrs FZ'), ('Barcelona FZ'), ('São Paulo FZ'),
  ('Cruzeiro FZ');

lock table public.teams in share row exclusive mode;
insert into public.teams (name, budget)
select c.name, 0
from serie_b_clubs c
where not exists (select 1 from public.teams t where lower(t.name) = lower(c.name))
order by c.name;

insert into public.fz_competition_teams (season_id, competition_id, team_id)
select s.id, 'serie_b', t.id
from public.fz_seasons s
cross join serie_b_clubs c
join public.teams t on lower(t.name) = lower(c.name)
where s.year = 2027;
