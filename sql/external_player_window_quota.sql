CREATE OR REPLACE FUNCTION internal_market_private.external_player_quota(p_team_id bigint)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE w public.transfer_windows%rowtype; completed integer; v_leading integer;
BEGIN
 SELECT * INTO w FROM public.transfer_windows WHERE opened_at IS NOT NULL ORDER BY opened_at DESC,id DESC LIMIT 1;
 IF NOT FOUND OR NOT (w.season_number > 3 OR (w.season_number = 3 AND w.window_number >= 2)) THEN
   RETURN jsonb_build_object('enabled',false,'completed',0,'leading',0,'used',0,'limit',3);
 END IF;
 SELECT count(*) INTO completed FROM public.bid_feed b WHERE b.item_type='player' AND b.origin_team_id IS NULL AND b.destination_team_id=p_team_id AND b.completed_at>=w.opened_at;
 SELECT count(*) INTO v_leading FROM public.auctions a WHERE a.player_id IS NOT NULL AND a.seller_team_id IS NULL AND a.status IN ('active','paused') AND coalesce(a.winner_team_id,a.current_team_id)=p_team_id;
 RETURN jsonb_build_object('enabled',true,'window_id',w.id,'completed',completed,'leading',v_leading,'used',completed+v_leading,'limit',3);
END $$;
REVOKE ALL ON FUNCTION internal_market_private.external_player_quota(bigint) FROM PUBLIC, anon, authenticated;
CREATE OR REPLACE FUNCTION public.get_external_market_quota()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE team_id bigint;
BEGIN
 IF auth.uid() IS NULL THEN RETURN NULL; END IF;
 team_id := public.get_active_president_team_id();
 IF team_id IS NULL OR NOT EXISTS(SELECT 1 FROM public.teams t WHERE t.id=team_id AND t.manager_id=auth.uid()) THEN RETURN NULL; END IF;
 RETURN internal_market_private.external_player_quota(team_id);
END $$;
REVOKE ALL ON FUNCTION public.get_external_market_quota() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_external_market_quota() TO authenticated;
CREATE OR REPLACE FUNCTION internal_market_private.guard_external_player_quota()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE buyer bigint; quota jsonb;
BEGIN
 IF NEW.player_id IS NULL OR NEW.seller_team_id IS NOT NULL OR NEW.status NOT IN ('active','paused','closed') THEN RETURN NEW; END IF;
 buyer := coalesce(NEW.winner_team_id,NEW.current_team_id);
 IF buyer IS NULL THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' THEN
   IF OLD.player_id=NEW.player_id AND OLD.seller_team_id IS NULL AND coalesce(OLD.winner_team_id,OLD.current_team_id)=buyer
      AND (OLD.status IN ('active','paused') OR (OLD.status='closed' AND NEW.status='closed')) THEN RETURN NEW; END IF;
 END IF;
 -- Serialize competing reservations for the same team; the RPCs already lock this row.
 PERFORM 1 FROM public.teams WHERE id=buyer FOR UPDATE;
 quota := internal_market_private.external_player_quota(buyer);
 IF (quota->>'enabled')::boolean AND (quota->>'used')::integer >= 3 THEN
   RAISE EXCEPTION 'Você atingiu o limite de 3 contratações no mercado externo nesta janela (incluindo leilões que está liderando).' USING ERRCODE='P0001', DETAIL='EXTERNAL_PLAYER_LIMIT_REACHED';
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION internal_market_private.guard_external_player_quota() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER guard_external_player_quota BEFORE INSERT OR UPDATE OF player_id,seller_team_id,status,winner_team_id,current_team_id ON public.auctions FOR EACH ROW EXECUTE FUNCTION internal_market_private.guard_external_player_quota();
