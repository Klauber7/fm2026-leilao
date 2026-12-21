CREATE TABLE public.fz_competition_scorers (
  season_id bigint NOT NULL REFERENCES public.fz_seasons(id),
  competition_id text NOT NULL REFERENCES public.fz_competitions(id),
  player_id bigint NOT NULL,
  player_name text NOT NULL,
  team_id bigint NOT NULL REFERENCES public.teams(id),
  goals integer NOT NULL CHECK (goals > 0),
  appearances integer NOT NULL CHECK (appearances > 0),
  assists integer NOT NULL CHECK (assists >= 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (season_id,competition_id,player_id)
);
ALTER TABLE public.fz_competition_scorers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.fz_competition_scorers FROM anon,authenticated;
GRANT SELECT ON public.fz_competition_scorers TO anon,authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.fz_competition_scorers TO service_role;
CREATE POLICY "Competition scorers are public" ON public.fz_competition_scorers FOR SELECT TO anon, authenticated USING (true);
