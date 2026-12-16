-- Multi-club presidencies. Existing clubs remain primary; new assignments are explicit.
alter table public.teams add column presidency_slot smallint not null default 1 check (presidency_slot in (1,2));
create unique index teams_manager_slot_unique on public.teams(manager_id,presidency_slot) where manager_id is not null;
drop index public.teams_manager_id_unique;

create or replace function public.get_active_president_team_id()
returns bigint language plpgsql stable security invoker set search_path = '' as $$
declare
  v_selected text;
  v_result bigint;
  v_count int;
begin
  if auth.uid() is null then return null; end if;
  v_selected := substring(coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-client-info','') from 'fz-team=([0-9]{1,18})$');
  if v_selected is not null then
    select id into v_result from public.teams where manager_id=auth.uid() and id=v_selected::bigint;
    return v_result;
  end if;
  select count(*), min(id) into v_count,v_result from public.teams where manager_id=auth.uid();
  if v_count=1 then return v_result; end if;
  return null;
end $$;
revoke all on function public.get_active_president_team_id() from public;
grant execute on function public.get_active_president_team_id() to authenticated,service_role;

create or replace function public.admin_assign_president_club(p_user_id uuid,p_team_id bigint,p_manager_name text,p_add_second boolean)
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  v_current_count integer;
  v_slot smallint;
  v_team public.teams%rowtype;
begin
  if current_user <> 'service_role' then raise exception 'ADMIN_REQUIRED'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text,0));
  select * into v_team from public.teams where id=p_team_id for update;
  if not found then raise exception 'Clube não encontrado'; end if;
  if v_team.manager_id is not null and v_team.manager_id <> p_user_id then raise exception 'Clube já possui presidente'; end if;
  if v_team.manager_id=p_user_id then return to_jsonb(v_team); end if;
  select count(*) into v_current_count from public.teams where manager_id=p_user_id;
  if p_add_second then
    if v_current_count<>1 or not exists(select 1 from public.teams where manager_id=p_user_id and presidency_slot=1) then
      raise exception 'É necessário ter exatamente uma equipe principal';
    end if;
    v_slot:=2;
  else
    if v_current_count>1 then raise exception 'Desvincule a segunda equipe primeiro'; end if;
    update public.teams set manager_id=null,manager_name=null,presidency_slot=1 where manager_id=p_user_id;
    v_slot:=1;
  end if;
  update public.teams set manager_id=p_user_id,manager_name=p_manager_name,presidency_slot=v_slot where id=p_team_id returning * into v_team;
  return to_jsonb(v_team);
end $$;
revoke all on function public.admin_assign_president_club(uuid,bigint,text,boolean) from public,anon,authenticated;
grant execute on function public.admin_assign_president_club(uuid,bigint,text,boolean) to service_role;

create or replace function public.admin_unassign_president_club(p_user_id uuid,p_team_id bigint)
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare v_team public.teams%rowtype;
begin
  if current_user<>'service_role' then raise exception 'ADMIN_REQUIRED'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text,0));
  select * into v_team from public.teams where id=p_team_id and manager_id=p_user_id for update;
  if not found then raise exception 'Presidente não vinculado ao clube'; end if;
  if v_team.presidency_slot=1 and exists(select 1 from public.teams where manager_id=p_user_id and presidency_slot=2) then
    raise exception 'Desvincule a segunda equipe primeiro';
  end if;
  update public.teams set manager_id=null,manager_name=null,presidency_slot=1 where id=p_team_id;
  return jsonb_build_array(jsonb_build_object('id',v_team.id,'name',v_team.name));
end $$;
revoke all on function public.admin_unassign_president_club(uuid,bigint) from public,anon,authenticated;
grant execute on function public.admin_unassign_president_club(uuid,bigint) to service_role;

-- Prevent changing the designated club or manager through the president's ordinary team-edit permission.
create or replace function public.protect_presidency_assignment()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('authenticated','anon') and
    (old.manager_id is distinct from new.manager_id or old.presidency_slot is distinct from new.presidency_slot) then
    raise exception 'ADMIN_REQUIRED';
  end if;
  if new.manager_id is null then new.presidency_slot:=1; end if;
  return new;
end $$;
create trigger fz_protect_presidency_assignment before update of manager_id,presidency_slot on public.teams
for each row execute function public.protect_presidency_assignment();

CREATE OR REPLACE FUNCTION public.accept_internal_negotiation(p_negotiation_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid;
  v_my_team_id bigint;

  v_neg public.negotiations%rowtype;
  v_buyer public.teams%rowtype;
  v_seller public.teams%rowtype;
  v_target_player public.players%rowtype;

  v_window_id bigint;
  v_deferred boolean;
  v_season_number integer;
  v_window_number integer;
  v_window_opened_at timestamptz;

  v_due_season_number integer;
  v_due_transfer_window integer;

  v_immediate_payment numeric := 0;
  v_current_future_debt numeric := 0;
  v_projected_future_debt numeric := 0;

  v_existing_count integer := 0;
  v_new_count integer := 0;

  v_now timestamptz := now();

  v_exchange record;
  v_direction record;
begin
  -- ==========================================================
  -- AUTENTICAÇÃO
  -- ==========================================================
  v_user_id := auth.uid();

  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  select t.id
  into v_my_team_id
  from public.teams t
  where t.manager_id = v_user_id and t.id=public.get_active_president_team_id()
  limit 1;

  if v_my_team_id is null then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  perform pg_advisory_xact_lock(hashtext('friendzone_transfer_window'));

  -- ==========================================================
  -- TRAVA E CARREGA A NEGOCIAÇÃO
  -- ==========================================================
  select *
  into v_neg
  from public.negotiations
  where id = p_negotiation_id
  for update;

  if not found then
    raise exception 'NEGOTIATION_NOT_FOUND';
  end if;

  if v_neg.status not in ('pending', 'countered') then
    raise exception 'NEGOTIATION_NOT_AVAILABLE';
  end if;

  if
    v_my_team_id not in (
      v_neg.buyer_team_id,
      v_neg.seller_team_id
    )
    or v_neg.created_by_team_id = v_my_team_id
  then
    raise exception 'NOT_ALLOWED_TO_ACCEPT';
  end if;

  -- ==========================================================
  -- JANELA ABERTA
  -- ==========================================================
  select not exists (select 1 from public.transfer_windows where status = 'open')
  into v_deferred;

  select
    tw.id,
    tw.season_number,
    tw.window_number,
    tw.opened_at
  into
    v_window_id,
    v_season_number,
    v_window_number,
    v_window_opened_at
  from public.transfer_windows tw
  where tw.status = 'open' or v_deferred
  order by
    tw.season_number desc,
    tw.window_number desc
  limit 1
  for update;

  if v_window_id is null then
    raise exception 'MARKET_CLOSED';
  end if;

  if v_window_opened_at is null then
    raise exception 'WINDOW_WITHOUT_OPEN_DATE';
  end if;

  -- ==========================================================
  -- TRAVA CLUBES
  -- ordem por ID para reduzir risco de deadlock
  -- ==========================================================
  perform 1
  from public.teams t
  where t.id in (
    v_neg.buyer_team_id,
    v_neg.seller_team_id
  )
  order by t.id
  for update;

  select *
  into v_buyer
  from public.teams
  where id = v_neg.buyer_team_id;

  if not found then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  select *
  into v_seller
  from public.teams
  where id = v_neg.seller_team_id;

  if not found then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  -- ==========================================================
  -- PAGAMENTO IMEDIATO
  -- ==========================================================
  if coalesce(v_neg.installments, 1) = 2 then
    v_immediate_payment :=
      coalesce(v_neg.installment_1, 0);
  else
    v_immediate_payment :=
      coalesce(v_neg.amount, 0);
  end if;

  if v_immediate_payment < 0 then
    raise exception 'INVALID_PAYMENT';
  end if;

  if coalesce(v_neg.amount,0)<0 or
     (coalesce(v_neg.installments,1)=2 and coalesce(v_neg.installment_1,0)+coalesce(v_neg.installment_2,0)<>coalesce(v_neg.amount,0)) then
    raise exception 'INVALID_INSTALLMENT_TOTAL';
  end if;
  if exists (select 1 from public.negotiation_installments ni
             where ni.payer_team_id=v_neg.buyer_team_id and ni.status='failed') then
    raise exception 'TRANSFER_BAN_OUTSTANDING_DEBT';
  end if;
  if coalesce(v_buyer.budget, 0) < v_immediate_payment then
    raise exception 'INSUFFICIENT_BUDGET';
  end if;

  -- ==========================================================
  -- FAIR PLAY FINANCEIRO
  -- dívida futura total <= R$ 30M
  -- pending + failed
  -- ==========================================================
  if
    coalesce(v_neg.installments, 1) = 2
    and coalesce(v_neg.installment_2, 0) > 0
  then
    select
      coalesce(
        sum(ni.amount),
        0
      )
    into v_current_future_debt
    from public.negotiation_installments ni
    where
      ni.payer_team_id =
        v_neg.buyer_team_id
      and ni.status in (
        'pending',
        'failed'
      );

    v_projected_future_debt :=
      v_current_future_debt +
      coalesce(
        v_neg.installment_2,
        0
      );

    if v_projected_future_debt > 30000000 then
      raise exception 'FAIR_PLAY_LIMIT';
    end if;
  end if;

  -- ==========================================================
  -- PROPRIEDADE DO JOGADOR PRINCIPAL
  -- ==========================================================
  select *
  into v_target_player
  from public.players
  where id = v_neg.player_id
  for update;

  if not found then
    raise exception 'PLAYER_NOT_FOUND';
  end if;

  if
    v_target_player.team_id is distinct from
    v_neg.seller_team_id
  then
    raise exception 'PLAYER_OWNERSHIP_CHANGED';
  end if;

  -- ==========================================================
  -- TRAVA E VALIDA JOGADORES DE TROCA
  -- ==========================================================
  for v_exchange in
    select
      np.id,
      np.player_id,
      np.from_team_id,
      np.to_team_id
    from public.negotiation_players np
    where np.negotiation_id = v_neg.id
    order by np.player_id
  loop
    if
      v_exchange.from_team_id is null
      or v_exchange.to_team_id is null
    then
      raise exception 'INVALID_EXCHANGE_DIRECTION';
    end if;

    perform 1
    from public.players p
    where
      p.id = v_exchange.player_id
      and p.team_id =
        v_exchange.from_team_id
    for update;

    if not found then
      raise exception 'PLAYER_OWNERSHIP_CHANGED';
    end if;
  end loop;

  -- ==========================================================
  if exists (
    select 1 from public.negotiations n
    where n.status = 'future_transfer'
      and exists (
        select 1 from (
          select n.player_id as id
          union select np.player_id from public.negotiation_players np where np.negotiation_id = n.id
        ) reserved
        where reserved.id = v_neg.player_id or reserved.id in (
          select np.player_id from public.negotiation_players np where np.negotiation_id = v_neg.id
        )
      )
  ) then
    raise exception 'PLAYER_ALREADY_SCHEDULED';
  end if;

  -- LIMITE DE 2 JOGADORES
  -- POR DIREÇÃO / POR JANELA
  --
  -- Ex:
  -- A -> B máximo 2
  -- B -> A possui seu próprio limite de 2
  --
  -- Principal + jogadores de troca contam.
  -- ==========================================================
  for v_direction in
    with new_movements as (
      select
        v_neg.seller_team_id::bigint
          as from_team_id,
        v_neg.buyer_team_id::bigint
          as to_team_id,
        1::integer
          as qty

      union all

      select
        np.from_team_id::bigint,
        np.to_team_id::bigint,
        1::integer
      from public.negotiation_players np
      where
        np.negotiation_id = v_neg.id
        and np.from_team_id is not null
        and np.to_team_id is not null
    )
    select
      nm.from_team_id,
      nm.to_team_id,
      sum(nm.qty)::integer as qty
    from new_movements nm
    group by
      nm.from_team_id,
      nm.to_team_id
  loop
    v_new_count :=
      v_direction.qty;

    select
      (
        select count(*)
        from public.transfer_history th
        where
          th.completed_at >=
            v_window_opened_at
          and th.seller_team_id =
            v_direction.from_team_id
          and th.buyer_team_id =
            v_direction.to_team_id
      )
      +
      (
        select count(*)
        from public.negotiation_players np
        join public.transfer_history th
          on th.negotiation_id =
            np.negotiation_id
        where
          th.completed_at >=
            v_window_opened_at
          and np.from_team_id =
            v_direction.from_team_id
          and np.to_team_id =
            v_direction.to_team_id
      )
    into v_existing_count;

    if v_deferred then
      select count(*) into v_existing_count
      from (
        select n.id from public.negotiations n
        where n.status = 'future_transfer' and n.paid_on_accept
          and n.seller_team_id = v_direction.from_team_id and n.buyer_team_id = v_direction.to_team_id
        union all
        select np.negotiation_id from public.negotiation_players np
        join public.negotiations n on n.id = np.negotiation_id
        where n.status = 'future_transfer' and n.paid_on_accept
          and np.from_team_id = v_direction.from_team_id and np.to_team_id = v_direction.to_team_id
      ) scheduled;
    end if;

    if
      v_existing_count +
      v_new_count >
      2
    then
      raise exception
        'TRANSFER_LIMIT';
    end if;
  end loop;

  -- ==========================================================
  -- EVITA SEGUNDA PARCELA DUPLICADA
  -- ==========================================================
  if exists (
    select 1
    from public.negotiation_installments ni
    where
      ni.negotiation_id =
        v_neg.id
      and ni.installment_number = 2
  ) then
    raise exception 'NEGOTIATION_ALREADY_PROCESSED';
  end if;

  if exists (
    select 1
    from public.transfer_history th
    where th.negotiation_id = v_neg.id
  ) then
    raise exception 'NEGOTIATION_ALREADY_PROCESSED';
  end if;

  -- ==========================================================
  -- MOVIMENTAÇÃO FINANCEIRA IMEDIATA
  -- ==========================================================
  update public.teams
  set budget =
    coalesce(
      budget,
      0
    ) -
    v_immediate_payment
  where id =
    v_neg.buyer_team_id;

  -- O vendedor recebe 100% no aceite. Dívida futura pertence ao sistema.
  update public.teams
  set budget=coalesce(budget,0)+coalesce(v_neg.amount,0)
  where id=v_neg.seller_team_id;

  if v_immediate_payment>0 then
    insert into public.financial_transactions
    (team_id,team_name,transaction_type,amount,reason,balance_before,balance_after,admin_user_id)
    values (v_buyer.id,v_buyer.name,'debit',v_immediate_payment,
       format('Mercado interno | Compra jogador #%s | Entrada paga | Dívida ao sistema: %s | Negociação #%s',
          v_neg.player_id,coalesce(v_neg.amount,0)-v_immediate_payment,v_neg.id),
       coalesce(v_buyer.budget,0),coalesce(v_buyer.budget,0)-v_immediate_payment,v_user_id);
  end if;
  if coalesce(v_neg.amount,0)>0 then
    insert into public.financial_transactions
    (team_id,team_name,transaction_type,amount,reason,balance_before,balance_after,admin_user_id)
    values (v_seller.id,v_seller.name,'credit',v_neg.amount,
       format('Mercado interno | Venda integral antecipada jogador #%s | Negociação #%s | Parcelas futuras devidas ao sistema',
           v_neg.player_id,v_neg.id),
       coalesce(v_seller.budget,0),coalesce(v_seller.budget,0)+v_neg.amount,v_user_id);
  end if;

  -- ==========================================================
  if not v_deferred then
  -- TRANSFERE JOGADOR PRINCIPAL
  -- ==========================================================
  update public.players
  set team_id =
    v_neg.buyer_team_id
  where id =
    v_neg.player_id;

  -- ==========================================================
  -- TRANSFERE JOGADORES DE TROCA
  -- ==========================================================
  update public.players p
  set team_id =
    np.to_team_id
  from public.negotiation_players np
  where
    np.negotiation_id =
      v_neg.id
    and p.id =
      np.player_id;
  end if;

  -- ==========================================================
  -- SEGUNDA PARCELA
  -- janela 1 -> mesma temporada, janela 2
  -- janela 2 -> próxima temporada, janela 1
  -- ==========================================================
  if
    coalesce(v_neg.installments, 1) = 2
    and coalesce(v_neg.installment_2, 0) > 0
  then
    if v_deferred then
      -- A segunda parcela vence na janela posterior à transferência.
      v_due_season_number := v_season_number + 1;
      v_due_transfer_window := v_window_number;
    elsif v_window_number = 1 then
      v_due_season_number :=
        v_season_number;
      v_due_transfer_window := 2;
    else
      v_due_season_number :=
        v_season_number + 1;
      v_due_transfer_window := 1;
    end if;

    insert into public.negotiation_installments (
      negotiation_id,
      payer_team_id,
      receiver_team_id,
      seller_paid_upfront,
      installment_number,
      amount,
      status,
      due_season_number,
      due_transfer_window
    )
    values (
      v_neg.id,
      v_neg.buyer_team_id,
      v_neg.seller_team_id,
      true,
      2,
      coalesce(
        v_neg.installment_2,
        0
      ),
      'pending',
      v_due_season_number,
      v_due_transfer_window
    );
  end if;

  -- ==========================================================
  -- NEGOCIAÇÃO ACEITA
  -- ==========================================================
  update public.negotiations
  set
    status = case when v_deferred then 'future_transfer' else 'accepted' end,
    paid_on_accept = v_deferred,
    accepted_at = v_now,
    updated_at = v_now
  where id = v_neg.id;

  -- ==========================================================
  -- HISTÓRICO / BID
  -- ==========================================================
  if not v_deferred then
  insert into public.transfer_history (
    negotiation_id,
    player_id,
    buyer_team_id,
    seller_team_id,
    amount,
    payment_type,
    installments,
    installment_1,
    installment_2,
    completed_at
  )
  values (
    v_neg.id,
    v_neg.player_id,
    v_neg.buyer_team_id,
    v_neg.seller_team_id,
    coalesce(
      v_neg.amount,
      0
    ),
    v_neg.payment_type,
    coalesce(
      v_neg.installments,
      1
    ),
    coalesce(
      v_neg.installment_1,
      0
    ),
    coalesce(
      v_neg.installment_2,
      0
    ),
    v_now
  );
  end if;

  -- ==========================================================
  -- CONTRAPROPOSTA
  -- ==========================================================
  if
    v_neg.parent_negotiation_id
    is not null
  then
    update public.negotiations
    set
      status = 'countered',
      updated_at = v_now
    where
      id =
        v_neg.parent_negotiation_id
      and status not in (
        'accepted',
        'rejected',
        'cancelled'
      );
  end if;

  return jsonb_build_object(
    'success',
    true,

    'message',
    case when v_deferred then 'Pagamento registrado. Transferência agendada para a abertura da janela.'
         else 'Negociação aceita com sucesso!' end,
    'future_transfer', v_deferred,

    'negotiation_id',
    v_neg.id,

    'player_id',
    v_neg.player_id,

    'buyer_team_id',
    v_neg.buyer_team_id,

    'seller_team_id',
    v_neg.seller_team_id,

    'immediate_payment',
    v_immediate_payment,
    'seller_received',coalesce(v_neg.amount,0),
    'debt_to_system',coalesce(v_neg.amount,0)-v_immediate_payment,

    'future_installment',
    case
      when
        coalesce(
          v_neg.installments,
          1
        ) = 2
      then
        coalesce(
          v_neg.installment_2,
          0
        )
      else
        0
    end,

    'season_number',
    v_season_number,

    'window_number',
    v_window_number
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.accept_player_loan(p_loan_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_team bigint; v_loan public.player_loans%rowtype; v_window record; v_sales int; v_loans int; v_budget numeric;
begin
 select id into v_team from public.teams where manager_id=auth.uid() and id=public.get_active_president_team_id() limit 1;
 if v_team is null then raise exception 'NOT_AUTHENTICATED_TEAM'; end if;
 select * into v_loan from public.player_loans where id=p_loan_id for update;
 if not found or v_loan.status<>'pending' then raise exception 'LOAN_NOT_PENDING'; end if;
 if v_team not in (v_loan.lender_team_id,v_loan.borrower_team_id) or v_team=v_loan.created_by_team_id then raise exception 'NOT_AUTHORIZED_TO_ACCEPT'; end if;
 select season_number,window_number,opened_at into v_window from public.transfer_windows where status='open' order by season_number desc,window_number desc,id desc limit 1;
 if not found then raise exception 'TRANSFER_WINDOW_CLOSED'; end if;
 perform 1 from public.players where id=v_loan.player_id and team_id=v_loan.lender_team_id for update;
 if not found then raise exception 'PLAYER_CHANGED_TEAM'; end if;
 select (
   select count(*) from public.transfer_history h
   where h.seller_team_id=v_loan.lender_team_id and h.buyer_team_id=v_loan.borrower_team_id
     and h.completed_at>=v_window.opened_at
 ) + (
   select count(*) from public.negotiation_players np
   join public.transfer_history h on h.negotiation_id=np.negotiation_id
   where np.from_team_id=v_loan.lender_team_id and np.to_team_id=v_loan.borrower_team_id
     and h.completed_at>=v_window.opened_at
 ) into v_sales;
 select count(*) into v_loans from public.player_loans where lender_team_id=v_loan.lender_team_id and borrower_team_id=v_loan.borrower_team_id and status in ('active','returned') and season_number=v_window.season_number and window_number=v_window.window_number;
 if v_sales+v_loans>=2 then raise exception 'TWO_PLAYER_LIMIT_REACHED'; end if;
 select coalesce(budget,0) into v_budget from public.teams where id=v_loan.borrower_team_id for update;
 if v_budget<v_loan.amount then raise exception 'INSUFFICIENT_BUDGET'; end if;
 update public.teams set budget=budget-v_loan.amount where id=v_loan.borrower_team_id;
 update public.teams set budget=budget+v_loan.amount where id=v_loan.lender_team_id;
 update public.players set team_id=v_loan.borrower_team_id where id=v_loan.player_id;
 update public.player_loans set status='active',accepted_at=now(),season_number=v_window.season_number,window_number=v_window.window_number where id=p_loan_id;
 return jsonb_build_object('success',true,'loan_id',p_loan_id,'amount',v_loan.amount);
end $function$
;

CREATE OR REPLACE FUNCTION public.accept_transfer_offer(p_negotiation_id bigint)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE

  v_team public.teams%rowtype;

  v_negotiation public.transfer_negotiations%rowtype;

  v_offer public.transfer_offers%rowtype;

  v_proposer public.teams%rowtype;

  v_receiver public.teams%rowtype;

  v_player_record record;

  v_market_open boolean := false;

BEGIN

  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'NOT_AUTHENTICATED';
  END IF;


  SELECT *
  INTO v_team
  FROM public.teams
  WHERE manager_id = auth.uid() and id=public.get_active_president_team_id();


  IF NOT FOUND THEN
    RAISE EXCEPTION 'TEAM_NOT_FOUND';
  END IF;


  SELECT *
  INTO v_negotiation
  FROM public.transfer_negotiations
  WHERE id = p_negotiation_id
  FOR UPDATE;


  IF NOT FOUND THEN
    RAISE EXCEPTION 'NEGOTIATION_NOT_FOUND';
  END IF;


  IF v_negotiation.current_responder_team_id
     <> v_team.id THEN
    RAISE EXCEPTION 'NOT_YOUR_TURN';
  END IF;


  IF v_negotiation.status NOT IN (
    'pending',
    'countered'
  ) THEN
    RAISE EXCEPTION 'NEGOTIATION_NOT_ACTIVE';
  END IF;


  SELECT *
  INTO v_offer
  FROM public.transfer_offers
  WHERE
    negotiation_id = v_negotiation.id
    AND offer_status = 'pending'
  ORDER BY offer_number DESC
  LIMIT 1
  FOR UPDATE;


  IF NOT FOUND THEN
    RAISE EXCEPTION 'ACTIVE_OFFER_NOT_FOUND';
  END IF;


  SELECT *
  INTO v_proposer
  FROM public.teams
  WHERE id = v_offer.proposed_by_team_id
  FOR UPDATE;


  SELECT *
  INTO v_receiver
  FROM public.teams
  WHERE id = v_offer.receiving_team_id
  FOR UPDATE;


  IF v_offer.cash_from_proposer
     > COALESCE(
       v_proposer.budget,
       0
     ) THEN
    RAISE EXCEPTION 'PROPOSER_INSUFFICIENT_BUDGET';
  END IF;


  IF v_offer.cash_from_receiver
     > COALESCE(
       v_receiver.budget,
       0
     ) THEN
    RAISE EXCEPTION 'RECEIVER_INSUFFICIENT_BUDGET';
  END IF;


  -- =========================================================
  -- VALIDAR PROPRIEDADE ATUAL DOS JOGADORES
  -- =========================================================

  FOR v_player_record IN

    SELECT *
    FROM public.transfer_offer_players
    WHERE offer_id = v_offer.id

  LOOP

    IF NOT EXISTS (
      SELECT 1
      FROM public.players
      WHERE
        id = v_player_record.player_id
        AND team_id =
          v_player_record.from_team_id
    ) THEN
      RAISE EXCEPTION 'PLAYER_CHANGED_TEAM';
    END IF;

  END LOOP;


  SELECT market_open
  INTO v_market_open
  FROM public.transfer_market_settings
  WHERE id = 1;


  -- =========================================================
  -- MERCADO FECHADO = TRANSFERENCIA FUTURA
  -- =========================================================

  IF COALESCE(
    v_market_open,
    false
  ) = false THEN


    INSERT INTO public.transfer_player_locks (
      player_id,
      negotiation_id
    )
    SELECT
      player_id,
      v_negotiation.id
    FROM public.transfer_offer_players
    WHERE offer_id = v_offer.id
    ON CONFLICT (player_id)
    DO NOTHING;


    UPDATE public.transfer_offers
    SET offer_status = 'accepted'
    WHERE id = v_offer.id;


    UPDATE public.transfer_negotiations
    SET
      status = 'future_transfer',
      accepted_at = now(),
      current_responder_team_id = NULL,
      updated_at = now()
    WHERE id = v_negotiation.id;


    INSERT INTO public.transfer_negotiation_events (
      negotiation_id,
      event_type,
      team_id,
      team_name,
      description
    )
    VALUES (
      v_negotiation.id,
      'future_transfer',
      v_team.id,
      v_team.name,
      'Proposta aceita como transferência futura.'
    );


    RETURN 'FUTURE_TRANSFER';

  END IF;


  -- =========================================================
  -- MERCADO ABERTO = EXECUTAR IMEDIATAMENTE
  -- =========================================================


  IF v_offer.cash_from_proposer > 0 THEN

    UPDATE public.teams
    SET budget =
      budget -
      v_offer.cash_from_proposer
    WHERE id = v_proposer.id;


    UPDATE public.teams
    SET budget =
      budget +
      v_offer.cash_from_proposer
    WHERE id = v_receiver.id;

  END IF;


  IF v_offer.cash_from_receiver > 0 THEN

    UPDATE public.teams
    SET budget =
      budget -
      v_offer.cash_from_receiver
    WHERE id = v_receiver.id;


    UPDATE public.teams
    SET budget =
      budget +
      v_offer.cash_from_receiver
    WHERE id = v_proposer.id;

  END IF;


  UPDATE public.players p
  SET team_id = v_receiver.id
  FROM public.transfer_offer_players op
  WHERE
    op.offer_id = v_offer.id
    AND op.player_id = p.id
    AND op.side = 'proposer';


  UPDATE public.players p
  SET team_id = v_proposer.id
  FROM public.transfer_offer_players op
  WHERE
    op.offer_id = v_offer.id
    AND op.player_id = p.id
    AND op.side = 'receiver';


  UPDATE public.transfer_offers
  SET offer_status = 'accepted'
  WHERE id = v_offer.id;


  UPDATE public.transfer_negotiations
  SET
    status = 'completed',
    accepted_at = now(),
    completed_at = now(),
    current_responder_team_id = NULL,
    updated_at = now()
  WHERE id = v_negotiation.id;


  INSERT INTO public.transfer_negotiation_events (
    negotiation_id,
    event_type,
    team_id,
    team_name,
    description
  )
  VALUES (
    v_negotiation.id,
    'completed',
    v_team.id,
    v_team.name,
    'Negociação aceita e concluída.'
  );


  RETURN 'COMPLETED';

END;
$function$
;

CREATE OR REPLACE FUNCTION public.can_insert_internal_negotiation(p_buyer_team_id bigint, p_seller_team_id bigint, p_player_id bigint, p_created_by_team_id bigint, p_parent_id bigint, p_status text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
 IF auth.uid() IS NULL OR p_status <> 'pending'
  OR p_buyer_team_id IS NULL OR p_seller_team_id IS NULL
  OR p_buyer_team_id=p_seller_team_id
  OR p_created_by_team_id NOT IN (p_buyer_team_id,p_seller_team_id)
  OR NOT EXISTS (SELECT 1 FROM public.teams t
   WHERE t.id=p_created_by_team_id AND t.manager_id=auth.uid() and t.id=public.get_active_president_team_id()) THEN
   RETURN FALSE;
 END IF;
 IF p_parent_id IS NULL THEN
   RETURN p_created_by_team_id=p_buyer_team_id;
 END IF;
 RETURN EXISTS (SELECT 1 FROM public.negotiations parent
  WHERE parent.id=p_parent_id AND parent.status IN ('pending','countered')
    AND parent.player_id=p_player_id AND parent.buyer_team_id=p_buyer_team_id
    AND parent.seller_team_id=p_seller_team_id
    AND parent.created_by_team_id<>p_created_by_team_id);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.cancel_future_transfer(p_negotiation_id bigint)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE

  v_team public.teams%rowtype;

  v_other_team public.teams%rowtype;

  v_negotiation public.transfer_negotiations%rowtype;

  v_offer public.transfer_offers%rowtype;

  v_players_value numeric := 0;

  v_total_offer_value numeric := 0;

  v_penalty numeric := 0;

BEGIN

  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'NOT_AUTHENTICATED';
  END IF;


  SELECT *
  INTO v_team
  FROM public.teams
  WHERE manager_id = auth.uid() and id=public.get_active_president_team_id()
  FOR UPDATE;


  IF NOT FOUND THEN
    RAISE EXCEPTION 'TEAM_NOT_FOUND';
  END IF;


  SELECT *
  INTO v_negotiation
  FROM public.transfer_negotiations
  WHERE id = p_negotiation_id
  FOR UPDATE;


  IF NOT FOUND THEN
    RAISE EXCEPTION 'NEGOTIATION_NOT_FOUND';
  END IF;


  IF v_negotiation.status <> 'future_transfer' THEN
    RAISE EXCEPTION 'NOT_FUTURE_TRANSFER';
  END IF;


  IF v_team.id NOT IN (
    v_negotiation.club_a_id,
    v_negotiation.club_b_id
  ) THEN
    RAISE EXCEPTION 'NOT_PARTICIPANT';
  END IF;


  IF v_team.id = v_negotiation.club_a_id THEN

    SELECT *
    INTO v_other_team
    FROM public.teams
    WHERE id = v_negotiation.club_b_id
    FOR UPDATE;

  ELSE

    SELECT *
    INTO v_other_team
    FROM public.teams
    WHERE id = v_negotiation.club_a_id
    FOR UPDATE;

  END IF;


  SELECT *
  INTO v_offer
  FROM public.transfer_offers
  WHERE
    negotiation_id = v_negotiation.id
    AND offer_status = 'accepted'
  ORDER BY offer_number DESC
  LIMIT 1;


  IF NOT FOUND THEN
    RAISE EXCEPTION 'ACCEPTED_OFFER_NOT_FOUND';
  END IF;


  SELECT COALESCE(
    SUM(market_value),
    0
  )
  INTO v_players_value
  FROM public.transfer_offer_players
  WHERE offer_id = v_offer.id;


  v_total_offer_value :=
    COALESCE(v_players_value, 0) +
    COALESCE(
      v_offer.cash_from_proposer,
      0
    ) +
    COALESCE(
      v_offer.cash_from_receiver,
      0
    );


  v_penalty :=
    ROUND(
      v_total_offer_value * 0.15,
      2
    );


  IF COALESCE(
    v_team.budget,
    0
  ) < v_penalty THEN
    RAISE EXCEPTION 'INSUFFICIENT_BUDGET_FOR_PENALTY';
  END IF;


  UPDATE public.teams
  SET budget =
    budget -
    v_penalty
  WHERE id = v_team.id;


  UPDATE public.teams
  SET budget =
    budget +
    v_penalty
  WHERE id = v_other_team.id;


  DELETE FROM public.transfer_player_locks
  WHERE negotiation_id = v_negotiation.id;


  UPDATE public.transfer_negotiations
  SET
    status = 'cancelled',
    cancelled_at = now(),
    cancelled_by_team_id = v_team.id,
    cancellation_penalty = v_penalty,
    updated_at = now()
  WHERE id = v_negotiation.id;


  INSERT INTO public.transfer_negotiation_events (
    negotiation_id,
    event_type,
    team_id,
    team_name,
    description
  )
  VALUES (
    v_negotiation.id,
    'future_transfer_cancelled',
    v_team.id,
    v_team.name,
    'Transferência futura cancelada. Multa de 15% aplicada.'
  );


  RETURN v_penalty;

END;
$function$
;

CREATE OR REPLACE FUNCTION public.counter_transfer_offer(p_negotiation_id bigint, p_proposer_player_ids bigint[] DEFAULT '{}'::bigint[], p_receiver_player_ids bigint[] DEFAULT '{}'::bigint[], p_cash_from_proposer numeric DEFAULT 0, p_cash_from_receiver numeric DEFAULT 0)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE

  v_my_team public.teams%rowtype;

  v_negotiation public.transfer_negotiations%rowtype;

  v_other_team public.teams%rowtype;

  v_next_offer_number integer;

  v_new_offer_id bigint;

  v_player_id bigint;

  v_player public.players%rowtype;

BEGIN

  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'NOT_AUTHENTICATED';
  END IF;


  SELECT *
  INTO v_my_team
  FROM public.teams
  WHERE manager_id = auth.uid() and id=public.get_active_president_team_id();


  IF NOT FOUND THEN
    RAISE EXCEPTION 'TEAM_NOT_FOUND';
  END IF;


  SELECT *
  INTO v_negotiation
  FROM public.transfer_negotiations
  WHERE id = p_negotiation_id
  FOR UPDATE;


  IF NOT FOUND THEN
    RAISE EXCEPTION 'NEGOTIATION_NOT_FOUND';
  END IF;


  IF v_negotiation.status NOT IN (
    'pending',
    'countered'
  ) THEN
    RAISE EXCEPTION 'NEGOTIATION_NOT_ACTIVE';
  END IF;


  IF v_negotiation.current_responder_team_id
     <> v_my_team.id THEN
    RAISE EXCEPTION 'NOT_YOUR_TURN';
  END IF;


  IF v_negotiation.club_a_id = v_my_team.id THEN

    SELECT *
    INTO v_other_team
    FROM public.teams
    WHERE id = v_negotiation.club_b_id;

  ELSE

    SELECT *
    INTO v_other_team
    FROM public.teams
    WHERE id = v_negotiation.club_a_id;

  END IF;


  IF COALESCE(
    array_length(
      p_proposer_player_ids,
      1
    ),
    0
  ) > 3 THEN
    RAISE EXCEPTION 'MAX_3_PROPOSER_PLAYERS';
  END IF;


  IF COALESCE(
    array_length(
      p_receiver_player_ids,
      1
    ),
    0
  ) > 3 THEN
    RAISE EXCEPTION 'MAX_3_RECEIVER_PLAYERS';
  END IF;


  IF p_cash_from_proposer < 0
     OR p_cash_from_receiver < 0 THEN
    RAISE EXCEPTION 'INVALID_CASH';
  END IF;


  IF p_cash_from_proposer > 0
     AND p_cash_from_receiver > 0 THEN
    RAISE EXCEPTION 'CASH_ONLY_ONE_DIRECTION';
  END IF;


  IF
    COALESCE(
      array_length(
        p_proposer_player_ids,
        1
      ),
      0
    ) = 0
    AND
    COALESCE(
      array_length(
        p_receiver_player_ids,
        1
      ),
      0
    ) = 0
    AND p_cash_from_proposer = 0
    AND p_cash_from_receiver = 0
  THEN
    RAISE EXCEPTION 'EMPTY_OFFER';
  END IF;


  UPDATE public.transfer_offers
  SET offer_status = 'superseded'
  WHERE
    negotiation_id = v_negotiation.id
    AND offer_status = 'pending';


  SELECT COALESCE(
    MAX(offer_number),
    0
  ) + 1
  INTO v_next_offer_number
  FROM public.transfer_offers
  WHERE negotiation_id = v_negotiation.id;


  INSERT INTO public.transfer_offers (
    negotiation_id,
    offer_number,
    proposed_by_team_id,
    proposed_by_team_name,
    receiving_team_id,
    cash_from_proposer,
    cash_from_receiver,
    offer_status
  )
  VALUES (
    v_negotiation.id,
    v_next_offer_number,
    v_my_team.id,
    v_my_team.name,
    v_other_team.id,
    p_cash_from_proposer,
    p_cash_from_receiver,
    'pending'
  )
  RETURNING id
  INTO v_new_offer_id;


  FOREACH v_player_id
  IN ARRAY p_proposer_player_ids
  LOOP

    SELECT *
    INTO v_player
    FROM public.players
    WHERE id = v_player_id;


    IF NOT FOUND THEN
      RAISE EXCEPTION 'PLAYER_NOT_FOUND';
    END IF;


    IF v_player.team_id <> v_my_team.id THEN
      RAISE EXCEPTION 'PROPOSER_PLAYER_NOT_OWNED';
    END IF;


    INSERT INTO public.transfer_offer_players (
      offer_id,
      player_id,
      player_name,
      from_team_id,
      side,
      market_value
    )
    VALUES (
      v_new_offer_id,
      v_player.id,
      v_player.name,
      v_my_team.id,
      'proposer',
      COALESCE(
        v_player.value,
        0
      )
    );

  END LOOP;


  FOREACH v_player_id
  IN ARRAY p_receiver_player_ids
  LOOP

    SELECT *
    INTO v_player
    FROM public.players
    WHERE id = v_player_id;


    IF NOT FOUND THEN
      RAISE EXCEPTION 'PLAYER_NOT_FOUND';
    END IF;


    IF v_player.team_id <> v_other_team.id THEN
      RAISE EXCEPTION 'RECEIVER_PLAYER_NOT_OWNED';
    END IF;


    INSERT INTO public.transfer_offer_players (
      offer_id,
      player_id,
      player_name,
      from_team_id,
      side,
      market_value
    )
    VALUES (
      v_new_offer_id,
      v_player.id,
      v_player.name,
      v_other_team.id,
      'receiver',
      COALESCE(
        v_player.value,
        0
      )
    );

  END LOOP;


  UPDATE public.transfer_negotiations
  SET
    status = 'countered',
    current_responder_team_id =
      v_other_team.id,
    updated_at = now()
  WHERE id = v_negotiation.id;


  INSERT INTO public.transfer_negotiation_events (
    negotiation_id,
    event_type,
    team_id,
    team_name,
    description
  )
  VALUES (
    v_negotiation.id,
    'counter_offer',
    v_my_team.id,
    v_my_team.name,
    'Contraproposta enviada.'
  );


  RETURN v_new_offer_id;

END;
$function$
;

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
  where manager_id = v_user_id and id=public.get_active_president_team_id()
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
$function$
;

CREATE OR REPLACE FUNCTION public.create_transfer_offer(p_other_team_id bigint, p_proposer_player_ids bigint[] DEFAULT '{}'::bigint[], p_receiver_player_ids bigint[] DEFAULT '{}'::bigint[], p_cash_from_proposer numeric DEFAULT 0, p_cash_from_receiver numeric DEFAULT 0)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE

  v_my_team public.teams%rowtype;

  v_other_team public.teams%rowtype;

  v_negotiation_id bigint;

  v_offer_id bigint;

  v_player_id bigint;

  v_player public.players%rowtype;

BEGIN

  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'NOT_AUTHENTICATED';
  END IF;


  SELECT *
  INTO v_my_team
  FROM public.teams
  WHERE manager_id = auth.uid() and id=public.get_active_president_team_id();


  IF NOT FOUND THEN
    RAISE EXCEPTION 'TEAM_NOT_FOUND';
  END IF;


  SELECT *
  INTO v_other_team
  FROM public.teams
  WHERE id = p_other_team_id;


  IF NOT FOUND THEN
    RAISE EXCEPTION 'OTHER_TEAM_NOT_FOUND';
  END IF;


  IF v_other_team.id = v_my_team.id THEN
    RAISE EXCEPTION 'SAME_TEAM';
  END IF;


  IF COALESCE(
    array_length(
      p_proposer_player_ids,
      1
    ),
    0
  ) > 3 THEN
    RAISE EXCEPTION 'MAX_3_PROPOSER_PLAYERS';
  END IF;


  IF COALESCE(
    array_length(
      p_receiver_player_ids,
      1
    ),
    0
  ) > 3 THEN
    RAISE EXCEPTION 'MAX_3_RECEIVER_PLAYERS';
  END IF;


  IF p_cash_from_proposer < 0
     OR p_cash_from_receiver < 0 THEN
    RAISE EXCEPTION 'INVALID_CASH';
  END IF;


  IF p_cash_from_proposer > 0
     AND p_cash_from_receiver > 0 THEN
    RAISE EXCEPTION 'CASH_ONLY_ONE_DIRECTION';
  END IF;


  IF
    COALESCE(
      array_length(
        p_proposer_player_ids,
        1
      ),
      0
    ) = 0
    AND
    COALESCE(
      array_length(
        p_receiver_player_ids,
        1
      ),
      0
    ) = 0
    AND p_cash_from_proposer = 0
    AND p_cash_from_receiver = 0
  THEN
    RAISE EXCEPTION 'EMPTY_OFFER';
  END IF;


  -- =========================================================
  -- CRIAR NEGOCIACAO
  -- =========================================================

  INSERT INTO public.transfer_negotiations (
    club_a_id,
    club_a_name,
    club_b_id,
    club_b_name,
    created_by_team_id,
    current_responder_team_id,
    status
  )
  VALUES (
    v_my_team.id,
    v_my_team.name,
    v_other_team.id,
    v_other_team.name,
    v_my_team.id,
    v_other_team.id,
    'pending'
  )
  RETURNING id
  INTO v_negotiation_id;


  -- =========================================================
  -- CRIAR OFERTA 1
  -- =========================================================

  INSERT INTO public.transfer_offers (
    negotiation_id,
    offer_number,
    proposed_by_team_id,
    proposed_by_team_name,
    receiving_team_id,
    cash_from_proposer,
    cash_from_receiver,
    offer_status
  )
  VALUES (
    v_negotiation_id,
    1,
    v_my_team.id,
    v_my_team.name,
    v_other_team.id,
    p_cash_from_proposer,
    p_cash_from_receiver,
    'pending'
  )
  RETURNING id
  INTO v_offer_id;


  -- =========================================================
  -- JOGADORES DO PROPONENTE
  -- =========================================================

  FOREACH v_player_id
  IN ARRAY p_proposer_player_ids
  LOOP

    SELECT *
    INTO v_player
    FROM public.players
    WHERE id = v_player_id;


    IF NOT FOUND THEN
      RAISE EXCEPTION 'PLAYER_NOT_FOUND';
    END IF;


    IF v_player.team_id <> v_my_team.id THEN
      RAISE EXCEPTION 'PROPOSER_PLAYER_NOT_OWNED';
    END IF;


    IF EXISTS (
      SELECT 1
      FROM public.transfer_player_locks
      WHERE player_id = v_player.id
    ) THEN
      RAISE EXCEPTION 'PLAYER_LOCKED';
    END IF;


    INSERT INTO public.transfer_offer_players (
      offer_id,
      player_id,
      player_name,
      from_team_id,
      side,
      market_value
    )
    VALUES (
      v_offer_id,
      v_player.id,
      v_player.name,
      v_my_team.id,
      'proposer',
      COALESCE(
        v_player.value,
        0
      )
    );

  END LOOP;


  -- =========================================================
  -- JOGADORES PEDIDOS AO OUTRO CLUBE
  -- =========================================================

  FOREACH v_player_id
  IN ARRAY p_receiver_player_ids
  LOOP

    SELECT *
    INTO v_player
    FROM public.players
    WHERE id = v_player_id;


    IF NOT FOUND THEN
      RAISE EXCEPTION 'PLAYER_NOT_FOUND';
    END IF;


    IF v_player.team_id <> v_other_team.id THEN
      RAISE EXCEPTION 'RECEIVER_PLAYER_NOT_OWNED';
    END IF;


    IF EXISTS (
      SELECT 1
      FROM public.transfer_player_locks
      WHERE player_id = v_player.id
    ) THEN
      RAISE EXCEPTION 'PLAYER_LOCKED';
    END IF;


    INSERT INTO public.transfer_offer_players (
      offer_id,
      player_id,
      player_name,
      from_team_id,
      side,
      market_value
    )
    VALUES (
      v_offer_id,
      v_player.id,
      v_player.name,
      v_other_team.id,
      'receiver',
      COALESCE(
        v_player.value,
        0
      )
    );

  END LOOP;


  INSERT INTO public.transfer_negotiation_events (
    negotiation_id,
    event_type,
    team_id,
    team_name,
    description
  )
  VALUES (
    v_negotiation_id,
    'offer_created',
    v_my_team.id,
    v_my_team.name,
    'Proposta enviada.'
  );


  RETURN v_negotiation_id;

END;
$function$
;

CREATE OR REPLACE FUNCTION public.fz_draft_claim(p_player bigint, p_team bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_cat text; v_name text; v_manager uuid;
begin
 perform pg_advisory_xact_lock(762028);
 if (select status from public.fz_draft_settings where id=1)<>'open' then raise exception 'Draft fechado'; end if;
 select manager_id,name into v_manager,v_name from public.teams where id=p_team;
 if (v_manager is distinct from auth.uid() or p_team is distinct from public.get_active_president_team_id()) and not exists(select 1 from public.site_admins where user_id=auth.uid() and is_active=true and role in ('owner','master')) then raise exception 'Sem permissão'; end if;
 select category into v_cat from public.fz_draft_pool where player_id=p_player and chosen_team_id is null for update;
 if v_cat is null then raise exception 'Jogador indisponível'; end if;
 if exists(select 1 from public.fz_draft_pool where chosen_team_id=p_team and category=v_cat) then raise exception 'Categoria já escolhida'; end if;
 if (select team_id from public.players where id=p_player) is not null then raise exception 'Jogador pertence a uma equipe'; end if;
 update public.fz_draft_pool set chosen_team_id=p_team,chosen_at=now() where player_id=p_player;
 update public.players set team_id=p_team,team=v_name,available=false,drafted=true where id=p_player;
end $function$
;

CREATE OR REPLACE FUNCTION public.place_auction_bid(auction_id_input bigint, amount_input numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid;
  v_team public.teams%rowtype;
  v_auction public.auctions%rowtype;
  v_current_value numeric;
  v_minimum_bid numeric;
  v_committed_players numeric := 0;
  v_committed_staff numeric := 0;
  v_available_budget numeric := 0;
begin
  v_user_id := auth.uid();
  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  if not exists (
    select 1 from public.auction_settings
    where id = 1 and player_auctions_open = true
  ) then
    raise exception 'TRANSFER_WINDOW_CLOSED';
  end if;

  select * into v_team
  from public.teams
  where manager_id = v_user_id and id=public.get_active_president_team_id()
  limit 1
  for update;

  if not found then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  select * into v_auction
  from public.auctions
  where id = auction_id_input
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

  if amount_input is null or amount_input <= 0 then
    raise exception 'INVALID_BID';
  end if;

  -- Ao participar do leilão, garante que o jogador esteja na lista preferencial.
  insert into public.player_shopping_list (team_id, player_id)
  values (v_team.id, v_auction.player_id)
  on conflict (team_id, player_id) do nothing;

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
    and winner_team_id = v_team.id
    and id <> v_auction.id;

  select coalesce(sum(current_bid), 0)
  into v_committed_staff
  from public.staff_auctions
  where status = 'active'
    and winner_team_id = v_team.id;

  v_available_budget := coalesce(v_team.budget, 0)
    - coalesce(v_committed_players, 0)
    - coalesce(v_committed_staff, 0);

  if amount_input > v_available_budget then
    raise exception 'INSUFFICIENT_AVAILABLE_BUDGET';
  end if;

  insert into public.bids (
    auction_id,
    player_id,
    team_id,
    team_name,
    amount,
    created_at
  ) values (
    v_auction.id,
    v_auction.player_id,
    v_team.id,
    v_team.name,
    amount_input,
    now()
  );

  update public.auctions
  set current_bid = amount_input,
      current_team_id = v_team.id,
      winner_team_id = v_team.id,
      ends_at = now() + interval '1 hour'
  where id = v_auction.id;
end;
$function$
;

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
  where manager_id = v_user_id and id=public.get_active_president_team_id()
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
$function$
;

CREATE OR REPLACE FUNCTION public.propose_player_loan(p_player_id bigint, p_borrower_team_id bigint, p_amount numeric, p_duration text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_team bigint; v_lender bigint; v_id bigint;
begin
 select id into v_team from public.teams where manager_id=auth.uid() and id=public.get_active_president_team_id() limit 1;
 if v_team is null then raise exception 'NOT_AUTHENTICATED_TEAM'; end if;
 select team_id into v_lender from public.players where id=p_player_id;
 if v_lender is null or v_lender=p_borrower_team_id then raise exception 'INVALID_LOAN'; end if;
 if v_team not in (v_lender,p_borrower_team_id) then raise exception 'NOT_PARTICIPANT'; end if;
 if p_amount is null or p_amount<0 or p_duration not in ('next_window','end_season') then raise exception 'INVALID_TERMS'; end if;
 if exists(select 1 from public.player_loans where player_id=p_player_id and status in ('pending','active')) then raise exception 'PLAYER_ALREADY_IN_LOAN'; end if;
 insert into public.player_loans(player_id,lender_team_id,borrower_team_id,amount,duration,created_by_team_id)
 values(p_player_id,v_lender,p_borrower_team_id,p_amount,p_duration,v_team) returning id into v_id;
 return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.reject_transfer_offer(p_negotiation_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE

  v_team public.teams%rowtype;

  v_negotiation public.transfer_negotiations%rowtype;

BEGIN

  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'NOT_AUTHENTICATED';
  END IF;


  SELECT *
  INTO v_team
  FROM public.teams
  WHERE manager_id = auth.uid() and id=public.get_active_president_team_id();


  IF NOT FOUND THEN
    RAISE EXCEPTION 'TEAM_NOT_FOUND';
  END IF;


  SELECT *
  INTO v_negotiation
  FROM public.transfer_negotiations
  WHERE id = p_negotiation_id
  FOR UPDATE;


  IF NOT FOUND THEN
    RAISE EXCEPTION 'NEGOTIATION_NOT_FOUND';
  END IF;


  IF v_negotiation.current_responder_team_id
     <> v_team.id THEN
    RAISE EXCEPTION 'NOT_YOUR_TURN';
  END IF;


  IF v_negotiation.status NOT IN (
    'pending',
    'countered'
  ) THEN
    RAISE EXCEPTION 'NEGOTIATION_NOT_ACTIVE';
  END IF;


  UPDATE public.transfer_negotiations
  SET
    status = 'rejected',
    current_responder_team_id = NULL,
    updated_at = now()
  WHERE id = v_negotiation.id;


  UPDATE public.transfer_offers
  SET offer_status = 'rejected'
  WHERE
    negotiation_id = v_negotiation.id
    AND offer_status = 'pending';


  INSERT INTO public.transfer_negotiation_events (
    negotiation_id,
    event_type,
    team_id,
    team_name,
    description
  )
  VALUES (
    v_negotiation.id,
    'rejected',
    v_team.id,
    v_team.name,
    'Proposta recusada.'
  );

END;
$function$
;

CREATE OR REPLACE FUNCTION public.release_head_coach_full_refund(p_coach_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_team_id bigint;
  v_team_name text;
  v_coach_name text;
  v_coach_role text;
  v_budget_before numeric := 0;
  v_budget_after numeric := 0;
  v_market_value numeric := 0;
  v_refund numeric := 0;
begin
  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  select t.id, t.name, coalesce(t.budget, 0)
  into v_team_id, v_team_name, v_budget_before
  from public.teams t
  where t.manager_id = v_user_id and t.id=public.get_active_president_team_id()
  limit 1
  for update;

  if v_team_id is null then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  if exists (
    select 1 from public.staff_draft_transfers
    where from_team_id = v_team_id and transfer_type = 'release100'
  ) then
    raise exception 'COACH_RELEASE_ALREADY_USED';
  end if;

  select c.name, c.role, coalesce(c.value, 0)
  into v_coach_name, v_coach_role, v_market_value
  from public.coaches c
  where c.id = p_coach_id
  limit 1
  for update;

  if v_coach_name is null then
    raise exception 'STAFF_NOT_FOUND';
  end if;

  if not exists (
    select 1
    from public.coaches c
    where c.id = p_coach_id
      and c.team_id = v_team_id
  ) then
    raise exception 'STAFF_NOT_OWNED';
  end if;

  if v_coach_role is distinct from 'Treinador' then
    raise exception 'HEAD_COACH_REQUIRED';
  end if;

  if exists (
    select 1 from public.staff_auctions
    where coach_id = p_coach_id and status = 'active'
  ) then
    raise exception 'COACH_IN_AUCTION';
  end if;

  v_refund := greatest(v_market_value, 0);
  v_budget_after := v_budget_before + v_refund;

  update public.teams
  set budget = v_budget_after
  where id = v_team_id;

  update public.coaches
  set team_id = null,
      hired_at = null
  where id = p_coach_id
    and team_id = v_team_id;

  if not found then
    raise exception 'STAFF_NOT_OWNED';
  end if;

  insert into public.staff_draft_transfers (
    coach_id, coach_name,
    from_team_id, from_team_name,
    to_team_id, to_team_name,
    amount, transfer_type, admin_user_id
  ) values (
    p_coach_id, v_coach_name,
    v_team_id, v_team_name,
    null, 'Mercado / Livre',
    v_refund, 'release100', v_user_id
  );

  if v_refund > 0 then
    insert into public.financial_transactions (
      team_id, team_name, transaction_type, amount, reason,
      balance_before, balance_after, admin_user_id
    ) values (
      v_team_id, v_team_name, 'credit', v_refund,
      'Dispensa de treinador — ' || v_coach_name || ' — reembolso de 100%',
      v_budget_before, v_budget_after, v_user_id
    );
  end if;

  return jsonb_build_object(
    'success', true,
    'coach_id', p_coach_id,
    'coach_name', v_coach_name,
    'team_id', v_team_id,
    'market_value', v_market_value,
    'refund', v_refund,
    'budget_before', v_budget_before,
    'budget_after', v_budget_after,
    'bid_recorded', true
  );
end;
$function$
;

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
  WHERE manager_id = v_user_id and id=public.get_active_president_team_id()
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
$function$
;

CREATE OR REPLACE FUNCTION public.release_staff(p_coach_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_team_id bigint;
  v_team_name text;
  v_coach_name text;
  v_budget_before numeric := 0;
  v_budget_after numeric := 0;
  v_market_value numeric := 0;
  v_refund numeric := 0;
begin
  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  select t.id, t.name, coalesce(t.budget, 0)
  into v_team_id, v_team_name, v_budget_before
  from public.teams t
  where t.manager_id = v_user_id and t.id=public.get_active_president_team_id()
    and t.id = (select c.team_id from public.coaches c where c.id = p_coach_id)
  limit 1
  for update;

  if v_team_id is null then
    raise exception 'STAFF_NOT_OWNED';
  end if;


  select c.name, coalesce(c.value, 0)
  into v_coach_name, v_market_value
  from public.coaches c
  where c.id = p_coach_id
  limit 1
  for update;

  if v_coach_name is null then
    raise exception 'STAFF_NOT_FOUND';
  end if;

  if not exists (
    select 1
    from public.coaches c
    where c.id = p_coach_id
      and c.team_id = v_team_id
  ) then
    raise exception 'STAFF_NOT_OWNED';
  end if;

  v_refund := round(greatest(v_market_value, 0) * 0.50, 2);
  v_budget_after := v_budget_before + v_refund;

  update public.teams
  set budget = v_budget_after
  where id = v_team_id;

  update public.coaches
  set team_id = null,
      hired_at = null
  where id = p_coach_id
    and team_id = v_team_id;

  if not found then
    raise exception 'STAFF_NOT_OWNED';
  end if;

  insert into public.staff_draft_transfers (
    coach_id, coach_name,
    from_team_id, from_team_name,
    to_team_id, to_team_name,
    amount, transfer_type, admin_user_id
  ) values (
    p_coach_id, v_coach_name,
    v_team_id, v_team_name,
    null, 'Mercado / Livre',
    v_refund, 'release50', v_user_id
  );

  if v_refund > 0 then
    insert into public.financial_transactions (
      team_id, team_name, transaction_type, amount, reason,
      balance_before, balance_after, admin_user_id
    ) values (
      v_team_id, v_team_name, 'credit', v_refund,
      'Dispensa de staff — ' || v_coach_name || ' — reembolso de 50%',
      v_budget_before, v_budget_after, v_user_id
    );
  end if;

  return jsonb_build_object(
    'success', true,
    'coach_id', p_coach_id,
    'coach_name', v_coach_name,
    'team_id', v_team_id,
    'market_value', v_market_value,
    'refund', v_refund,
    'budget_before', v_budget_before,
    'budget_after', v_budget_after,
    'bid_recorded', true
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.start_player_auction(player_id_input bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid;
  v_team public.teams%rowtype;
  v_player public.players%rowtype;
  v_auction_id bigint;
  v_initial_bid numeric;
  v_committed_players numeric := 0;
  v_committed_staff numeric := 0;
  v_available_budget numeric := 0;
begin
  v_user_id := auth.uid();
  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  if not exists (
    select 1 from public.auction_settings
    where id = 1 and player_auctions_open = true
  ) then
    raise exception 'TRANSFER_WINDOW_CLOSED';
  end if;

  select * into v_team
  from public.teams
  where manager_id = v_user_id and id=public.get_active_president_team_id()
  limit 1
  for update;

  if not found then
    raise exception 'TEAM_NOT_FOUND';
  end if;

  select * into v_player
  from public.players
  where id = player_id_input
  for update;

  if not found then
    raise exception 'PLAYER_NOT_FOUND';
  end if;

  if coalesce(v_player.attributes @> '{"fz_retired_market":true}'::jsonb, false) and v_player.team_id is null then
    raise exception 'PLAYER_NOT_AVAILABLE';
  end if;

  if v_player.team_id is not null then
    raise exception 'PLAYER_ALREADY_CONTRACTED';
  end if;

  -- Ao abordar um jogador, ele entra automaticamente na lista preferencial.
  insert into public.player_shopping_list (team_id, player_id)
  values (v_team.id, v_player.id)
  on conflict (team_id, player_id) do nothing;

  select id into v_auction_id
  from public.auctions
  where player_id = v_player.id and status = 'active'
  order by id desc
  limit 1;

  if v_auction_id is not null then
    return v_auction_id;
  end if;

  v_initial_bid := coalesce(v_player.value, 0);
  if v_initial_bid <= 0 then
    raise exception 'PLAYER_HAS_NO_VALUE';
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

  if v_initial_bid > v_available_budget then
    raise exception 'INSUFFICIENT_AVAILABLE_BUDGET';
  end if;

  insert into public.auctions (
    player_id,
    item_type,
    starting_value,
    current_bid,
    current_team_id,
    winner_team_id,
    status,
    ends_at
  ) values (
    v_player.id,
    'player',
    v_initial_bid,
    v_initial_bid,
    v_team.id,
    v_team.id,
    'active',
    now() + interval '1 hour'
  )
  returning id into v_auction_id;

  insert into public.bids (
    auction_id,
    player_id,
    team_id,
    team_name,
    amount,
    created_at
  ) values (
    v_auction_id,
    v_player.id,
    v_team.id,
    v_team.name,
    v_initial_bid,
    now()
  );

  return v_auction_id;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.toggle_player_shopping_list(p_player_id bigint)
 RETURNS TABLE(action text, team_id bigint, player_id bigint)
 LANGUAGE plpgsql
 SET search_path TO 'public', 'auth'
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_team_id bigint;
begin
  if v_user_id is null then
    raise exception 'Usuário não autenticado';
  end if;

  select t.id
    into v_team_id
  from public.teams t
  where t.manager_id = v_user_id and t.id=public.get_active_president_team_id()
  limit 1;

  if v_team_id is null then
    raise exception 'Usuário não está vinculado a nenhum time';
  end if;

  if exists (
    select 1
    from public.player_shopping_list psl
    where psl.team_id = v_team_id
      and psl.player_id = p_player_id
  ) then
    delete from public.player_shopping_list psl
    where psl.team_id = v_team_id
      and psl.player_id = p_player_id;

    return query select 'removed'::text, v_team_id, p_player_id;
  else
    insert into public.player_shopping_list (team_id, player_id)
    values (v_team_id, p_player_id);

    return query select 'added'::text, v_team_id, p_player_id;
  end if;
end;
$function$
;

alter policy "internal_player_listings_update" on public."internal_player_listings" using ((EXISTS ( SELECT 1
   FROM teams t
  WHERE ((t.id = internal_player_listings.team_id) AND ((t.manager_id = ( SELECT auth.uid() AS uid) AND t.id = public.get_active_president_team_id())))))) with check ((EXISTS ( SELECT 1
   FROM teams t
  WHERE ((t.id = internal_player_listings.team_id) AND ((t.manager_id = ( SELECT auth.uid() AS uid) AND t.id = public.get_active_president_team_id()))))));

alter policy "internal_player_listings_insert" on public."internal_player_listings" with check ((EXISTS ( SELECT 1
   FROM teams t
  WHERE ((t.id = internal_player_listings.team_id) AND ((t.manager_id = ( SELECT auth.uid() AS uid) AND t.id = public.get_active_president_team_id()))))));

alter policy "internal_player_listings_delete" on public."internal_player_listings" using ((EXISTS ( SELECT 1
   FROM teams t
  WHERE ((t.id = internal_player_listings.team_id) AND ((t.manager_id = ( SELECT auth.uid() AS uid) AND t.id = public.get_active_president_team_id()))))));

alter policy "negociacao_jogadores_autor_insert" on public."negotiation_players" with check ((EXISTS ( SELECT 1
   FROM ((negotiations n
     JOIN teams t ON ((t.id = n.created_by_team_id)))
     JOIN players p ON ((p.id = negotiation_players.player_id)))
  WHERE ((n.id = negotiation_players.negotiation_id) AND (n.status = 'pending'::text) AND ((t.manager_id = auth.uid() AND t.id = public.get_active_president_team_id())) AND ((negotiation_players.from_team_id = n.buyer_team_id) OR (negotiation_players.from_team_id = n.seller_team_id)) AND ((negotiation_players.to_team_id = n.buyer_team_id) OR (negotiation_players.to_team_id = n.seller_team_id)) AND (negotiation_players.from_team_id <> negotiation_players.to_team_id) AND (p.team_id = negotiation_players.from_team_id) AND (negotiation_players.player_id <> n.player_id)))));

alter policy "negociacao_autor_delete_pending" on public."negotiations" using (((status = 'pending'::text) AND (EXISTS ( SELECT 1
   FROM teams t
  WHERE ((t.id = negotiations.created_by_team_id) AND ((t.manager_id = auth.uid() AND t.id = public.get_active_president_team_id())))))));

alter policy "clubes_atualizam_suas_negociacoes" on public."negotiations" using ((EXISTS ( SELECT 1
   FROM teams
  WHERE (((teams.manager_id = auth.uid() AND teams.id = public.get_active_president_team_id())) AND ((teams.id = negotiations.buyer_team_id) OR (teams.id = negotiations.seller_team_id)))))) with check ((EXISTS ( SELECT 1
   FROM teams
  WHERE (((teams.manager_id = auth.uid() AND teams.id = public.get_active_president_team_id())) AND ((teams.id = negotiations.buyer_team_id) OR (teams.id = negotiations.seller_team_id))))));

alter policy "presidente_adiciona_na_lista_do_proprio_time" on public."player_shopping_list" with check ((EXISTS ( SELECT 1
   FROM teams
  WHERE ((teams.id = player_shopping_list.team_id) AND ((teams.manager_id = auth.uid() AND teams.id = public.get_active_president_team_id()))))));

alter policy "presidente_remove_da_lista_do_proprio_time" on public."player_shopping_list" using ((EXISTS ( SELECT 1
   FROM teams
  WHERE ((teams.id = player_shopping_list.team_id) AND ((teams.manager_id = auth.uid() AND teams.id = public.get_active_president_team_id()))))));

alter policy "Presidentes removem do carrinho de staff" on public."staff_shopping_list" using ((EXISTS ( SELECT 1
   FROM teams
  WHERE ((teams.id = staff_shopping_list.team_id) AND ((teams.manager_id = auth.uid() AND teams.id = public.get_active_president_team_id()))))));

alter policy "Presidentes adicionam ao carrinho de staff" on public."staff_shopping_list" with check ((EXISTS ( SELECT 1
   FROM teams
  WHERE ((teams.id = staff_shopping_list.team_id) AND ((teams.manager_id = auth.uid() AND teams.id = public.get_active_president_team_id()))))));

alter policy "team_plans_insert" on public."team_plans" with check ((EXISTS ( SELECT 1
   FROM teams t
  WHERE ((t.id = team_plans.team_id) AND ((t.manager_id = ( SELECT auth.uid() AS uid) AND t.id = public.get_active_president_team_id()))))));

alter policy "team_plans_delete" on public."team_plans" using ((EXISTS ( SELECT 1
   FROM teams t
  WHERE ((t.id = team_plans.team_id) AND ((t.manager_id = ( SELECT auth.uid() AS uid) AND t.id = public.get_active_president_team_id()))))));

alter policy "team_plans_update" on public."team_plans" using ((EXISTS ( SELECT 1
   FROM teams t
  WHERE ((t.id = team_plans.team_id) AND ((t.manager_id = ( SELECT auth.uid() AS uid) AND t.id = public.get_active_president_team_id())))))) with check ((EXISTS ( SELECT 1
   FROM teams t
  WHERE ((t.id = team_plans.team_id) AND ((t.manager_id = ( SELECT auth.uid() AS uid) AND t.id = public.get_active_president_team_id()))))));

alter policy "Managers can update own team" on public."teams" using ((manager_id=auth.uid() AND id=public.get_active_president_team_id())) with check ((manager_id=auth.uid() AND id=public.get_active_president_team_id()));
