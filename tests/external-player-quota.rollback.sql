DO $test$
DECLARE full_team bigint; two_team bigint; empty_team bigint; p1 bigint; p2 bigint; pi bigint; ps bigint; test_id bigint:=-920000018;
BEGIN
 SELECT id INTO full_team FROM public.teams WHERE name='Grêmio FZ';
 SELECT id INTO two_team FROM public.teams WHERE name='Bayern de Munique FZ';
 SELECT id INTO empty_team FROM public.teams WHERE name='Ajax FZ';
 SELECT id INTO p1 FROM public.players WHERE team_id IS NULL AND value>0 AND NOT EXISTS(SELECT 1 FROM public.auctions a WHERE a.player_id=players.id) LIMIT 1;
 SELECT id INTO p2 FROM public.players WHERE team_id IS NULL AND value>0 AND id<>p1 AND NOT EXISTS(SELECT 1 FROM public.auctions a WHERE a.player_id=players.id) LIMIT 1;
 SELECT id,team_id INTO pi,ps FROM public.players WHERE team_id IS NOT NULL AND team_id<>full_team AND NOT EXISTS(SELECT 1 FROM public.internal_player_listings l WHERE l.player_id=players.id) LIMIT 1;
 BEGIN
   BEGIN
     INSERT INTO public.auctions(id,player_id,item_type,starting_value,current_bid,winner_team_id,current_team_id,status,ends_at) OVERRIDING SYSTEM VALUE VALUES(test_id,p1,'player',1,1,full_team,full_team,'active',now()+interval '1 hour');
     RAISE EXCEPTION 'TEST_FAILED fourth external allowed';
   EXCEPTION WHEN raise_exception THEN
     IF SQLERRM NOT LIKE 'Você atingiu o limite%' THEN RAISE; END IF;
   END;
   INSERT INTO public.auctions(id,player_id,item_type,starting_value,current_bid,winner_team_id,current_team_id,status,ends_at) OVERRIDING SYSTEM VALUE VALUES(test_id,p1,'player',1,1,two_team,two_team,'active',now()+interval '1 hour');
   IF (internal_market_private.external_player_quota(two_team)->>'used')::int<>3 THEN RAISE EXCEPTION 'TEST_FAILED reservation'; END IF;
   UPDATE public.auctions SET current_bid=2 WHERE id=test_id;
   BEGIN
     INSERT INTO public.auctions(id,player_id,item_type,starting_value,current_bid,winner_team_id,current_team_id,status,ends_at) OVERRIDING SYSTEM VALUE VALUES(test_id-1,p2,'player',1,1,two_team,two_team,'active',now()+interval '1 hour');
     RAISE EXCEPTION 'TEST_FAILED reservation not blocked';
   EXCEPTION WHEN raise_exception THEN
     IF SQLERRM NOT LIKE 'Você atingiu o limite%' THEN RAISE; END IF;
   END;
   BEGIN
     UPDATE public.auctions SET winner_team_id=full_team,current_team_id=full_team WHERE id=test_id;
     RAISE EXCEPTION 'TEST_FAILED overbid allowed';
   EXCEPTION WHEN raise_exception THEN
     IF SQLERRM NOT LIKE 'Você atingiu o limite%' THEN RAISE; END IF;
   END;
   UPDATE public.auctions SET winner_team_id=empty_team,current_team_id=empty_team WHERE id=test_id;
   IF (internal_market_private.external_player_quota(two_team)->>'used')::int<>2 THEN RAISE EXCEPTION 'TEST_FAILED lost auction did not release slot'; END IF;
   INSERT INTO public.auctions(id,player_id,seller_team_id,item_type,starting_value,current_bid,winner_team_id,current_team_id,status,ends_at) OVERRIDING SYSTEM VALUE VALUES(test_id-2,pi,ps,'player',1,1,full_team,full_team,'active',now()+interval '1 hour');
   IF (internal_market_private.external_player_quota(full_team)->>'used')::int<>3 THEN RAISE EXCEPTION 'TEST_FAILED internal counted'; END IF;
   UPDATE public.auctions SET status='closed',closed_at=now() WHERE id=test_id;
   IF (internal_market_private.external_player_quota(empty_team)->>'used')::int<>1 THEN RAISE EXCEPTION 'TEST_FAILED settlement counted incorrectly'; END IF;
   RAISE EXCEPTION 'ROLLBACK_TEST_SUCCESS';
 EXCEPTION WHEN raise_exception THEN
   IF SQLERRM <> 'ROLLBACK_TEST_SUCCESS' THEN RAISE; END IF;
 END;
END $test$;