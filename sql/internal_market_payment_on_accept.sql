alter table public.negotiations add column paid_on_accept boolean not null default false;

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
  where t.manager_id = v_user_id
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
$function$;

CREATE OR REPLACE FUNCTION public.accept_transfer_negotiation(p_negotiation_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  return public.accept_internal_negotiation(p_negotiation_id);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_execute_legacy_future_transfers()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_neg public.negotiations%rowtype;
  v_window public.transfer_windows%rowtype;
  v_immediate_payment numeric;
  v_buyer_budget numeric;
  v_seller_budget numeric;
  v_current_debt numeric;
  v_due_season integer;
  v_due_window integer;
  v_exchange record;
  v_count integer := 0;
begin
  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  if not exists (
    select 1 from public.site_admins
    where user_id = v_user_id and is_active = true
      and role in ('owner','master','admin')
  ) and not exists (
    select 1 from public.admin_users where user_id = v_user_id
  ) then
    raise exception 'NOT_ADMIN';
  end if;

  if not exists (
    select 1 from public.transfer_market_settings
    where id = 1 and market_open = true
  ) then
    raise exception 'TRANSFER_MARKET_CLOSED';
  end if;

  select * into v_window
  from public.transfer_windows
  where status='open'
  order by season_number desc, window_number desc
  limit 1;

  for v_neg in
    select *
    from public.negotiations
    where status = 'future_transfer' and not paid_on_accept
    order by accepted_at asc, id asc
    for update
  loop
    if not exists (
      select 1 from public.players
      where id = v_neg.player_id
        and team_id = v_neg.seller_team_id
    ) then
      continue;
    end if;

    if exists (
      select 1
      from public.negotiation_players np
      join public.players p on p.id=np.player_id
      where np.negotiation_id=v_neg.id
        and p.team_id is distinct from np.from_team_id
    ) then
      continue;
    end if;

    if coalesce(v_neg.installments,1)=2 then
      v_immediate_payment := coalesce(v_neg.installment_1,0);
    else
      v_immediate_payment := coalesce(v_neg.amount,0);
    end if;

    select coalesce(budget,0) into v_buyer_budget
    from public.teams
    where id=v_neg.buyer_team_id
    for update;

    if v_immediate_payment > v_buyer_budget then
      continue;
    end if;

    select coalesce(budget,0) into v_seller_budget from public.teams
    where id=v_neg.seller_team_id for update;

    if coalesce(v_neg.amount,0)<0 or (coalesce(v_neg.installments,1)=2
       and coalesce(v_neg.installment_1,0)+coalesce(v_neg.installment_2,0)<>coalesce(v_neg.amount,0)) then
      continue;
    end if;
    if exists (select 1 from public.negotiation_installments
               where payer_team_id=v_neg.buyer_team_id and status='failed') then
      continue;
    end if;
    select coalesce(sum(amount),0) into v_current_debt from public.negotiation_installments
    where payer_team_id=v_neg.buyer_team_id and status in ('pending','failed');
    if v_current_debt + coalesce(v_neg.installment_2,0) > 30000000
       and coalesce(v_neg.installments,1)=2 then
      continue;
    end if;

    if v_immediate_payment > 0 then
      update public.teams set budget=coalesce(budget,0)-v_immediate_payment
      where id=v_neg.buyer_team_id;
      insert into public.financial_transactions
        (team_id,team_name,transaction_type,amount,reason,balance_before,balance_after,admin_user_id)
      select t.id,t.name,'debit',v_immediate_payment,
        format('Mercado interno | Transferência futura de jogador #%s | Entrada paga | Negociação #%s',
               v_neg.player_id,v_neg.id),
        v_buyer_budget,v_buyer_budget-v_immediate_payment,v_user_id
      from public.teams t where t.id=v_neg.buyer_team_id;
    end if;

    if coalesce(v_neg.amount,0)>0 then
      update public.teams set budget=coalesce(budget,0)+v_neg.amount
      where id=v_neg.seller_team_id;
      insert into public.financial_transactions
        (team_id,team_name,transaction_type,amount,reason,balance_before,balance_after,admin_user_id)
      select t.id,t.name,'credit',v_neg.amount,
        format('Mercado interno | Transferência futura jogador #%s | Vendedor recebe valor integral | Negociação #%s | Parcela ao sistema',
               v_neg.player_id,v_neg.id),
        v_seller_budget,v_seller_budget+v_neg.amount,v_user_id
      from public.teams t where t.id=v_neg.seller_team_id;
    end if;

    update public.players
    set team_id=v_neg.buyer_team_id
    where id=v_neg.player_id
      and team_id=v_neg.seller_team_id;

    update public.players p
    set team_id=np.to_team_id
    from public.negotiation_players np
    where np.negotiation_id=v_neg.id
      and p.id=np.player_id
      and p.team_id=np.from_team_id;

    if coalesce(v_neg.installments,1)=2
       and coalesce(v_neg.installment_2,0)>0 then
      if v_window.window_number=1 then
        v_due_season := v_window.season_number;
        v_due_window := 2;
      else
        v_due_season := v_window.season_number + 1;
        v_due_window := 1;
      end if;

      insert into public.negotiation_installments(
        negotiation_id,payer_team_id,receiver_team_id,seller_paid_upfront,
        installment_number,amount,status,
        due_season_number,due_transfer_window,created_at
      )
      values(
        v_neg.id,v_neg.buyer_team_id,v_neg.seller_team_id,true,
        2,coalesce(v_neg.installment_2,0),'pending',
        v_due_season,v_due_window,now()
      )
      on conflict (negotiation_id, installment_number) do nothing;
    end if;

    insert into public.transfer_history(
      negotiation_id,player_id,buyer_team_id,seller_team_id,
      amount,payment_type,installments,installment_1,installment_2,
      completed_at,created_at
    )
    values(
      v_neg.id,v_neg.player_id,v_neg.buyer_team_id,v_neg.seller_team_id,
      coalesce(v_neg.amount,0),coalesce(v_neg.payment_type,'cash'),
      coalesce(v_neg.installments,1),coalesce(v_neg.installment_1,0),
      coalesce(v_neg.installment_2,0),now(),now()
    )
    on conflict (negotiation_id) do nothing;

    update public.negotiations
    set status='accepted',
        updated_at=now()
    where id=v_neg.id;

    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$function$;


create function internal_market_private.complete_paid_transfers()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  deal public.negotiations%rowtype;
begin
  if new.status <> 'open' then
    return new;
  end if;

  for deal in
    select * from public.negotiations where status = 'future_transfer' and paid_on_accept
    order by accepted_at, id for update
  loop
    update public.negotiations set status = 'accepted', updated_at = now() where id = deal.id;

    update public.players set team_id = deal.buyer_team_id
    where id = deal.player_id and team_id = deal.seller_team_id;
    if not found then
      raise exception 'SCHEDULED_PLAYER_OWNERSHIP_CHANGED: %', deal.id;
    end if;

    update public.players p set team_id = np.to_team_id
    from public.negotiation_players np
    where np.negotiation_id = deal.id and p.id = np.player_id and p.team_id = np.from_team_id;

    update public.negotiation_installments
    set due_season_number = new.season_number + case when new.window_number = 2 then 1 else 0 end,
        due_transfer_window = case when new.window_number = 1 then 2 else 1 end
    where negotiation_id = deal.id and status = 'pending';

    insert into public.transfer_history (
      negotiation_id, player_id, buyer_team_id, seller_team_id, amount,
      payment_type, installments, installment_1, installment_2, completed_at
    ) values (
      deal.id, deal.player_id, deal.buyer_team_id, deal.seller_team_id,
      coalesce(deal.amount, 0), deal.payment_type, coalesce(deal.installments, 1),
      coalesce(deal.installment_1, 0), coalesce(deal.installment_2, 0), now()
    );
  end loop;

  return new;
end;
$$;

create trigger complete_paid_transfers
after insert or update of status on public.transfer_windows
for each row execute function internal_market_private.complete_paid_transfers();

create function internal_market_private.protect_scheduled_player()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (
    select 1 from public.negotiations n where n.status = 'future_transfer' and n.paid_on_accept
    and (n.player_id = old.id or exists (
      select 1 from public.negotiation_players np where np.negotiation_id = n.id and np.player_id = old.id
    ))
  ) then
    raise exception 'PLAYER_ALREADY_SCHEDULED';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

create trigger protect_scheduled_player_move
before update of team_id on public.players
for each row when (old.team_id is distinct from new.team_id)
execute function internal_market_private.protect_scheduled_player();

create trigger protect_scheduled_player_delete
before delete on public.players
for each row execute function internal_market_private.protect_scheduled_player();

revoke all on function internal_market_private.complete_paid_transfers() from public, anon, authenticated;
revoke all on function internal_market_private.protect_scheduled_player() from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_set_all_auctions_open(p_open boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_window_id bigint;
  v_last public.transfer_windows%rowtype;
  v_next_season integer;
  v_next_window integer;
begin
  if v_user_id is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  if not exists (
    select 1 from public.site_admins
    where user_id=v_user_id and is_active=true
      and role in ('owner','master','admin')
  ) and not exists (
    select 1 from public.admin_users where user_id=v_user_id
  ) then
    raise exception 'NOT_ADMIN';
  end if;

  perform pg_advisory_xact_lock(hashtext('friendzone_all_auctions'));

  perform pg_advisory_xact_lock(hashtext('friendzone_transfer_window'));

  if p_open then
    select id into v_window_id
    from public.transfer_windows
    where status='open'
    order by season_number desc, window_number desc
    limit 1;

    if v_window_id is null then
      select * into v_last
      from public.transfer_windows
      order by season_number desc, window_number desc, id desc
      limit 1;

      if v_last.id is null then
        v_next_season := 1;
        v_next_window := 1;
      elsif v_last.window_number = 1 then
        v_next_season := v_last.season_number;
        v_next_window := 2;
      else
        v_next_season := v_last.season_number + 1;
        v_next_window := 1;
      end if;

      insert into public.transfer_windows(
        season_number,window_number,name,status,opened_at,closed_at
      ) values (
        v_next_season,v_next_window,
        format('Temporada %s - Janela %s',v_next_season,v_next_window),
        'open',now(),null
      )
      returning id into v_window_id;
    end if;
  else
    update public.transfer_windows
    set status='closed',
        closed_at=coalesce(closed_at,now())
    where status='open';
  end if;

  update public.auction_settings
  set player_auctions_open=p_open,
      updated_at=now(),
      updated_by=v_user_id
  where id=1;

  update public.transfer_market_settings
  set market_open=p_open,
      updated_at=now(),
      updated_by=v_user_id
  where id=1;

  if p_open then
    perform public.admin_execute_future_transfers();
    perform public.admin_execute_legacy_future_transfers();
  end if;

  return p_open;
end;
$function$;


create function internal_market_private.guard_paid_negotiation()
returns trigger language plpgsql set search_path = '' as $$
begin
  if current_user in ('anon', 'authenticated') then
    if new.paid_on_accept or (tg_op = 'UPDATE' and old.paid_on_accept)
      or new.status in ('accepted', 'future_transfer') then
      raise exception 'USE_NEGOTIATION_ACCEPT_RPC';
    end if;
  end if;
  return new;
end;
$$;

create trigger guard_paid_negotiation
before insert or update on public.negotiations
for each row execute function internal_market_private.guard_paid_negotiation();

revoke all on function internal_market_private.guard_paid_negotiation() from public, anon, authenticated;

create function internal_market_private.guard_paid_exchange()
returns trigger language plpgsql set search_path = '' as $$
begin
  if exists (
    select 1 from public.negotiations n
    where n.status = 'future_transfer' and n.paid_on_accept
      and n.id in (
        case when tg_op <> 'INSERT' then old.negotiation_id end,
        case when tg_op <> 'DELETE' then new.negotiation_id end
      )
  ) then
    raise exception 'PLAYER_ALREADY_SCHEDULED';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

create trigger guard_paid_exchange
before insert or update or delete on public.negotiation_players
for each row execute function internal_market_private.guard_paid_exchange();

revoke all on function internal_market_private.guard_paid_exchange() from public, anon, authenticated;
