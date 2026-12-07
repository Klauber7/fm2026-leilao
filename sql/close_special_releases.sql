-- End the temporary release window and restore the individual player release.
REVOKE EXECUTE ON FUNCTION public.submit_zero_refund_release_list(bigint[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION private.submit_zero_refund_release_list(bigint[]) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.release_head_coach_full_refund(bigint) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.release_player(p_player_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_user_id uuid;
  v_team_id bigint;
  v_team_budget numeric;
  v_player_team_id bigint;
  v_player_value numeric;
  v_refund numeric;
  v_new_budget numeric;
BEGIN
  v_user_id := auth.uid();

  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'NOT_AUTHENTICATED';
  END IF;

  SELECT
    id,
    COALESCE(budget, 0)
  INTO
    v_team_id,
    v_team_budget
  FROM public.teams
  WHERE manager_id = v_user_id
  FOR UPDATE;

  IF v_team_id IS NULL THEN
    RAISE EXCEPTION 'TEAM_NOT_FOUND';
  END IF;

  if v_team_id = 35 then
    raise exception 'Dispensas bloqueadas para o Cruzeiro FZ.';
  end if;

  SELECT
    team_id,
    COALESCE(value, 0)
  INTO
    v_player_team_id,
    v_player_value
  FROM public.players
  WHERE id = p_player_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PLAYER_NOT_FOUND';
  END IF;

  IF v_player_team_id IS DISTINCT FROM v_team_id THEN
    RAISE EXCEPTION 'PLAYER_NOT_OWNED';
  END IF;

  IF EXISTS (SELECT 1 FROM public.players WHERE id = p_player_id AND drafted) THEN
    RAISE EXCEPTION 'DRAFT_PLAYER_LOCKED';
  END IF;

  IF EXISTS (SELECT 1 FROM public.player_loans WHERE player_id = p_player_id AND status IN ('pending', 'active')) THEN
    RAISE EXCEPTION 'PLAYER_ON_LOAN';
  END IF;

  IF EXISTS (SELECT 1 FROM public.negotiations WHERE player_id = p_player_id AND status IN ('pending', 'countered'))
     OR EXISTS (SELECT 1 FROM public.transfer_player_locks WHERE player_id = p_player_id)
     OR EXISTS (SELECT 1 FROM public.auctions WHERE player_id = p_player_id AND status IN ('active', 'paused')) THEN
    RAISE EXCEPTION 'PLAYER_IN_NEGOTIATION';
  END IF;

  v_refund := ROUND(v_player_value * 0.25, 2);
  v_new_budget := v_team_budget + v_refund;

  UPDATE public.players
  SET team_id = NULL, team = NULL, available = true
  WHERE id = p_player_id;

  UPDATE public.teams
  SET budget = v_new_budget
  WHERE id = v_team_id;

  INSERT INTO public.player_release_bid_events
    (feed_id,item_name,origin_name,amount,pricing_type,completed_at,player_id,origin_team_id)
  SELECT 'release-standard-' || gen_random_uuid(), p.name, t.name, v_refund,
    'dispensa_25', clock_timestamp(), p.id, t.id
  FROM public.players p CROSS JOIN public.teams t
  WHERE p.id=p_player_id AND t.id=v_team_id;

  INSERT INTO public.financial_transactions
    (team_id, team_name, transaction_type, amount, reason, balance_before, balance_after, created_at)
  SELECT t.id, t.name, 'credit', v_refund,
    'Dispensa padrão: ' || p.name, v_team_budget, v_new_budget, clock_timestamp()
  FROM public.players p CROSS JOIN public.teams t
  WHERE p.id = p_player_id AND t.id = v_team_id AND v_refund > 0;

  RETURN jsonb_build_object(
    'success', true,
    'player_id', p_player_id,
    'player_value', v_player_value,
    'refund', v_refund,
    'new_budget', v_new_budget
  );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.release_player(bigint) TO authenticated;
NOTIFY pgrst, 'reload schema';
