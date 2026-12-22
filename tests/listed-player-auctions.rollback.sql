-- Run only in a test transaction after sql/listed_player_auctions.sql. All fixture mutations roll back.
begin;

do $test$
declare l public.internal_player_listings%rowtype; b public.teams%rowtype; c public.teams%rowtype; a uuid; t timestamptz; old_b numeric; old_c numeric; old_s numeric; amount numeric; blocked boolean;
begin
 select * into l from public.internal_player_listings x where not exists(select 1 from public.negotiations n where n.status='future_transfer' and (n.player_id=x.player_id or exists(select 1 from public.negotiation_players np where np.negotiation_id=n.id and np.player_id=x.player_id))) and not exists(select 1 from public.auctions q where q.player_id=x.player_id and q.status='active') limit 1;
 select * into b from public.teams where manager_id is not null and id<>l.team_id and manager_id is distinct from (select manager_id from public.teams where id=l.team_id) and not exists(select 1 from public.negotiation_installments where payer_team_id=teams.id and status='failed') limit 1;
 select * into c from public.teams where manager_id is not null and id not in(l.team_id,b.id) and manager_id is distinct from (select manager_id from public.teams where id=l.team_id) and not exists(select 1 from public.negotiation_installments where payer_team_id=teams.id and status='failed') limit 1;
 amount:=l.asking_price;
 update public.teams set budget=amount+100000000000 where id in(b.id,c.id);
 select budget into old_b from public.teams where id=b.id; select budget into old_c from public.teams where id=c.id; select budget into old_s from public.teams where id=l.team_id;
 perform set_config('request.jwt.claim.sub',b.manager_id::text,true);
 perform set_config('request.headers',jsonb_build_object('x-client-info','friendzone-web fz-team='||b.id)::text,true);
 blocked:=false; begin perform public.place_listed_player_bid(l.id,amount-0.01); exception when others then blocked:=true; end; if not blocked then raise exception 'low bid accepted'; end if;
 execute 'set local role authenticated'; a:=public.place_listed_player_bid(l.id,amount); execute 'reset role';
 select ends_at into t from public.listed_player_auctions where id=a;
 if (select budget from public.teams where id=b.id)<>old_b-amount then raise exception 'reserve mismatch'; end if;
 blocked:=false; begin delete from public.internal_player_listings where id=l.id; exception when others then blocked:=true; end; if not blocked then raise exception 'listing removed'; end if;
 perform set_config('request.jwt.claim.sub',c.manager_id::text,true); perform set_config('request.headers',jsonb_build_object('x-client-info','friendzone-web fz-team='||c.id)::text,true);
 blocked:=false; begin perform public.place_listed_player_bid(l.id,1000000000000); exception when others then blocked:=true; end; if not blocked then raise exception 'unaffordable bid accepted'; end if;
 execute 'set local role authenticated'; perform public.place_listed_player_bid(l.id,amount+1); execute 'reset role';
 if (select budget from public.teams where id=b.id)<>old_b then raise exception 'refund mismatch'; end if;
 if (select ends_at from public.listed_player_auctions where id=a)<>t then raise exception 'timer reset'; end if;
 perform internal_market_private.settle_listed_auction(a);
 if (select status from public.listed_player_auctions where id=a)<>'active' then raise exception 'early settlement'; end if;
 update public.listed_player_auctions set started_at=statement_timestamp()-interval '2 hours',ends_at=statement_timestamp()-interval '1 hour' where id=a;
 perform internal_market_private.settle_listed_auction(a); perform internal_market_private.settle_listed_auction(a);
 if (select team_id from public.players where id=l.player_id)<>c.id then raise exception 'ownership mismatch'; end if;
 if (select budget from public.teams where id=c.id)<>old_c-amount-1 or (select budget from public.teams where id=l.team_id)<>old_s+amount+1 then raise exception 'settlement mismatch'; end if;
 if not exists(select 1 from public.bid_feed where player_id=l.player_id and pricing_type='listed_auction' and destination_team_id=c.id) then raise exception 'missing BID'; end if;
 if exists(select 1 from public.internal_player_listings where id=l.id) then raise exception 'listing remains'; end if;
end $test$;
select 'PASS' as result;

rollback;
