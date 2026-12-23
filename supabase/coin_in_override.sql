-- supabase/coin_in_override.sql
-- 2026-12-23：入幣手動修正（只有 username = 'admin' 的 Wei 帳號可改）。
-- 在 Supabase SQL Editor 整段貼上執行，可重複執行。

alter table daily_ledger add column if not exists coin_in_override numeric;

create or replace function public_daily_ledger(p_row daily_ledger)
returns jsonb
language sql
stable
as $$
  select jsonb_build_object(
    'turnover', coalesce(p_row.turnover, 0),
    'transport', coalesce(p_row.transport, 0),
    'givenToOwnerItems', ledger_items_or_legacy(p_row.given_to_owner_items, p_row.given_to_owner, '台主給'),
    'givenToOwner', sum_ledger_items(ledger_items_or_legacy(p_row.given_to_owner_items, p_row.given_to_owner, '台主給')),
    'takenByOwnerItems', ledger_items_or_legacy(p_row.taken_by_owner_items, p_row.taken_by_owner, '台主領'),
    'takenByOwner', sum_ledger_items(ledger_items_or_legacy(p_row.taken_by_owner_items, p_row.taken_by_owner, '台主領')),
    'returnedToHouse', coalesce(p_row.returned_to_house, 0),
    'manual432', coalesce(p_row.manual_432, 0),
    'manual441', coalesce(p_row.manual_441, 0),
    'manualExpense', coalesce(p_row.manual_expense, 0),
    'manualExpenseItems', ledger_items_or_legacy(p_row.manual_expense_items, p_row.manual_expense, '開銷'),
    'coinInOverride', p_row.coin_in_override,
    'updatedAt', coalesce(p_row.updated_at::text, '')
  );
$$;

create or replace function dashboard()
returns jsonb
language sql
stable
as $$
  with ctx as (
    select
      today_key() as calendar_today,
      coalesce((select business_date from relevant_biz_day_for_today()), today_key()) as today_ref,
      (select opened_at from relevant_biz_day_for_today()) as biz_opened_at,
      (select business_date from relevant_biz_day_for_today()) as biz_business_date
  ),
  rec as (
    select
      r.*,
      is_today_record(
        r.business_date, r.created_at,
        (select today_ref from ctx),
        (select calendar_today from ctx),
        (select biz_business_date from ctx),
        (select biz_opened_at from ctx)
      ) as is_today,
      date_trunc('month', r.business_date) = date_trunc('month', (select today_ref from ctx)) as is_this_month
    from records r
    where r.voided = false
      -- RLS 已經把看不到的機台的紀錄濾掉；這裡不用再另外 join machines
      -- 限一次範圍，records 表自己的 policy 就是 can_see_machine()。
  ),
  per_machine_today as (
    select
      machine_id,
      coalesce(sum(amount) filter (where type = 'in'), 0) as in_amt,
      coalesce(sum(amount) filter (where type = 'out'), 0) as out_amt,
      coalesce(sum(amount) filter (where type = 'prize'), 0) as prize_amt,
      coalesce(sum(amount) filter (where type = 'chip_in'), 0) as chip_in_amt,
      coalesce(sum(amount) filter (where type = 'chip_out'), 0) as chip_out_amt
    from rec
    where is_today
    group by machine_id
  ),
  per_machine_total as (
    select
      machine_id,
      coalesce(sum(amount) filter (where type = 'in'), 0) as in_amt,
      coalesce(sum(amount) filter (where type = 'out'), 0) as out_amt,
      coalesce(sum(amount) filter (where type = 'prize'), 0) as prize_amt,
      coalesce(sum(amount) filter (where type = 'chip_in'), 0) as chip_in_amt,
      coalesce(sum(amount) filter (where type = 'chip_out'), 0) as chip_out_amt
    from rec
    group by machine_id
  ),
  machine_list as (
    select
      m.machine_id, m.name, m.location, m.status, m.color, m.sort_order, m.category, m.icon,
      coalesce(t.in_amt, 0) as today_in, coalesce(t.out_amt, 0) as today_out, coalesce(t.prize_amt, 0) as today_prize,
      coalesce(t.chip_in_amt, 0) as today_chip_in, coalesce(t.chip_out_amt, 0) as today_chip_out,
      jsonb_build_object(
        'in', coalesce(t.in_amt, 0), 'out', coalesce(t.out_amt, 0), 'prize', coalesce(t.prize_amt, 0),
        'net', coalesce(t.in_amt, 0) - coalesce(t.out_amt, 0) - coalesce(t.prize_amt, 0),
        'chipIn', coalesce(t.chip_in_amt, 0), 'chipOut', coalesce(t.chip_out_amt, 0),
        'chipNet', coalesce(t.chip_in_amt, 0) - coalesce(t.chip_out_amt, 0)
      ) as today_json,
      jsonb_build_object(
        'in', m.carry_in + coalesce(a.in_amt, 0), 'out', m.carry_out + coalesce(a.out_amt, 0),
        'prize', m.carry_prize + coalesce(a.prize_amt, 0),
        'net', (m.carry_in + coalesce(a.in_amt, 0)) - (m.carry_out + coalesce(a.out_amt, 0)) - (m.carry_prize + coalesce(a.prize_amt, 0)),
        'chipIn', m.carry_chip_in + coalesce(a.chip_in_amt, 0), 'chipOut', m.carry_chip_out + coalesce(a.chip_out_amt, 0),
        'chipNet', (m.carry_chip_in + coalesce(a.chip_in_amt, 0)) - (m.carry_chip_out + coalesce(a.chip_out_amt, 0))
      ) as total_json
    from machines m
    left join per_machine_today t on t.machine_id = m.machine_id
    left join per_machine_total a on a.machine_id = m.machine_id
  ),
  machines_json as (
    select coalesce(jsonb_agg(
      jsonb_build_object(
        'machineId', machine_id, 'name', name, 'location', location, 'status', status,
        'color', color, 'sortOrder', sort_order, 'category', category, 'icon', icon,
        'today', today_json, 'total', total_json
      ) order by sort_order, name
    ), '[]'::jsonb) as val
    from machine_list
  ),
  dice_total as (
    select
      coalesce(sum(today_in) filter (where category <> 'electronic'), 0) as in_amt,
      coalesce(sum(today_out) filter (where category <> 'electronic'), 0) as out_amt,
      coalesce(sum(today_prize) filter (where category <> 'electronic'), 0) as prize_amt
    from machine_list
  ),
  electronic_total as (
    select
      coalesce(sum(today_chip_in) filter (where category = 'electronic'), 0) as chip_in_amt,
      coalesce(sum(today_chip_out) filter (where category = 'electronic'), 0) as chip_out_amt
    from machine_list
  ),
  today_prize_stats as (
    select
      coalesce(sum(count) filter (where type = 'prize' and is_today and prize_name = '432'), 0) as count432,
      coalesce(sum(amount) filter (where type = 'prize' and is_today and prize_name = '432'), 0) as amount432,
      coalesce(sum(count) filter (where type = 'prize' and is_today and prize_name = '441'), 0) as count441,
      coalesce(count(*) filter (where type = 'out' and is_today), 0) as out_count
    from rec
  ),
  month_prize_stats as (
    select
      coalesce(sum(count) filter (where type = 'prize' and is_this_month and prize_name = '432'), 0) as count432,
      coalesce(sum(count) filter (where type = 'prize' and is_this_month and prize_name = '441'), 0) as count441
    from rec
  ),
  ledger_json as (
    select public_daily_ledger((select l from daily_ledger_row_for_today() l limit 1)) as val
  ),
  -- 對照 GAS 版 _previousClosedBizDayLedgerTotal()：上一次已結單的營業日
  -- 算出來的「總結餘」，給「設定今日數字」的週轉金輸入框當預設值——現金
  -- 週轉金本來就是上次結完帳留在收銀機裡的錢。找不到任何已結單的營業日
  -- 就整段是 NULL，前端退回空白。
  prev_biz as (
    select business_date, biz_id, opened_at, closed_at from biz_days where closed_at is not null order by seq desc limit 1
  ),
  -- 用「開始～結束」的時間範圍框住這筆營業日的紀錄，不是只比對
  -- business_date——同一個日期可能有好幾個營業日場次（例如當天開始/
  -- 結單好幾次），只比日期會把別場次的紀錄也算進來。
  prev_rec_total as (
    select
      coalesce(sum(r.amount) filter (where r.type = 'in' and m.category <> 'electronic'), 0) as in_amt,
      coalesce(sum(r.amount) filter (where r.type = 'out' and m.category <> 'electronic'), 0) as out_amt,
      coalesce(sum(r.amount) filter (where r.type = 'chip_in' and m.category = 'electronic'), 0) as chip_in_amt,
      coalesce(sum(r.amount) filter (where r.type = 'chip_out' and m.category = 'electronic'), 0) as chip_out_amt
    from prev_biz b
    join records r on r.created_at >= b.opened_at and r.created_at < b.closed_at
    join machines m on m.machine_id = r.machine_id
    where r.voided = false
  ),
  -- 特意選 `l` 整列（不是 l.*）：`l.*` 展開成個別欄位會讓這裡變成通用的
  -- record 型別，傳給 public_daily_ledger(daily_ledger) 時轉型會失敗
  -- （42846 cannot cast type record to daily_ledger）；選整列 `l` 才會
  -- 保留 daily_ledger 這個 composite type，跟 daily_ledger_row_for_today()
  -- 那支（宣告 returns setof daily_ledger）效果一致。
  prev_ledger_json as (
    select public_daily_ledger((
      select l from daily_ledger l, prev_biz b
      where l.business_date = b.business_date and l.biz_id = b.biz_id
      order by l.seq desc limit 1
    )) as val
  ),
  -- 對照 getDashboard() 的 todayOpenedByName：加總分頁日期前面顯示的
  -- 「今日開始營業的人」暱稱，跟 public_biz_day() 的 openedByName 同一套
  -- 查法（優先顯示 display_name，沒填就用 username）。
  today_opener as (
    select coalesce(nullif(p.display_name, ''), p.username) as name
    from relevant_biz_day_for_today() b
    join profiles p on p.id = b.opened_by
  )
  select jsonb_build_object(
    'machines', (select val from machines_json),
    'todayTotal', jsonb_build_object(
      'in', (select in_amt from dice_total), 'out', (select out_amt from dice_total),
      'prize', (select prize_amt from dice_total),
      'net', (select in_amt from dice_total) - (select out_amt from dice_total) - (select prize_amt from dice_total),
      'chipIn', (select chip_in_amt from electronic_total), 'chipOut', (select chip_out_amt from electronic_total),
      'chipNet', (select chip_in_amt from electronic_total) - (select chip_out_amt from electronic_total)
    ),
    'diceTotal', jsonb_build_object(
      'in', (select in_amt from dice_total), 'out', (select out_amt from dice_total),
      'prize', (select prize_amt from dice_total),
      'net', (select in_amt from dice_total) - (select out_amt from dice_total) - (select prize_amt from dice_total),
      'chipIn', 0, 'chipOut', 0, 'chipNet', 0
    ),
    'electronicTotal', jsonb_build_object(
      'in', 0, 'out', 0, 'prize', 0, 'net', 0,
      'chipIn', (select chip_in_amt from electronic_total), 'chipOut', (select chip_out_amt from electronic_total),
      'chipNet', (select chip_in_amt from electronic_total) - (select chip_out_amt from electronic_total)
    ),
    'today432Count', (select count432 from today_prize_stats),
    'today432Amount', (select amount432 from today_prize_stats),
    'today441Count', (select count441 from today_prize_stats),
    'todayOutCount', (select out_count from today_prize_stats),
    'month432Count', (select count432 from month_prize_stats),
    'month441Count', (select count441 from month_prize_stats),
    'ledger', (select val from ledger_json),
    'ledgerTotal', round((
      coalesce(((select val from ledger_json) ->> 'coinInOverride')::numeric, (select in_amt from dice_total)) - (select out_amt from dice_total)
      - coalesce(((select val from ledger_json) ->> 'manual432')::numeric, 0)
      - coalesce(((select val from ledger_json) ->> 'manual441')::numeric, 0)
      - coalesce(((select val from ledger_json) ->> 'manualExpense')::numeric, 0)
      + coalesce(((select val from ledger_json) ->> 'turnover')::numeric, 0)
      + coalesce(((select val from ledger_json) ->> 'givenToOwner')::numeric, 0)
      + ((select chip_in_amt from electronic_total) - (select chip_out_amt from electronic_total))
      - coalesce(((select val from ledger_json) ->> 'takenByOwner')::numeric, 0)
      + coalesce(((select val from ledger_json) ->> 'returnedToHouse')::numeric, 0)
    )::numeric, 2),
    'previousLedgerTotal', case when exists (select 1 from prev_biz) then round((
      coalesce(((select val from prev_ledger_json) ->> 'coinInOverride')::numeric, (select in_amt from prev_rec_total)) - (select out_amt from prev_rec_total)
      - coalesce(((select val from prev_ledger_json) ->> 'manual432')::numeric, 0)
      - coalesce(((select val from prev_ledger_json) ->> 'manual441')::numeric, 0)
      - coalesce(((select val from prev_ledger_json) ->> 'manualExpense')::numeric, 0)
      + coalesce(((select val from prev_ledger_json) ->> 'turnover')::numeric, 0)
      + coalesce(((select val from prev_ledger_json) ->> 'givenToOwner')::numeric, 0)
      + ((select chip_in_amt from prev_rec_total) - (select chip_out_amt from prev_rec_total))
      - coalesce(((select val from prev_ledger_json) ->> 'takenByOwner')::numeric, 0)
      + coalesce(((select val from prev_ledger_json) ->> 'returnedToHouse')::numeric, 0)
    )::numeric, 2) else null end,
    'today', (select today_ref from ctx)::text,
    'todayOpenedByName', coalesce((select name from today_opener), ''),
    'businessDay', business_day_status()
  );
$$;

create or replace function set_coin_in_override(p_value numeric)
returns jsonb
language plpgsql
as $$
declare
  v_relevant biz_days;
  v_business_date date;
  v_src daily_ledger;
begin
  if not exists (select 1 from profiles where id = auth.uid() and status = 'active' and username = 'admin') then
    raise exception '只有 Wei 的帳號可以修改入幣' using errcode = '42501';
  end if;
  if p_value is not null and (p_value < 0 or p_value > 100000000) then
    raise exception '入幣金額不正確';
  end if;

  select * into v_relevant from relevant_biz_day_for_today();
  v_business_date := coalesce(v_relevant.business_date, today_key());

  -- 這個場次還沒有自己的帳目列時，畫面顯示的是前一場（同營業日）的帳；
  -- 新建的列要把那些數字整份複製過來，不能只存入幣，否則其他項目會變 0。
  select * into v_src from daily_ledger_row_for_today() limit 1;

  insert into daily_ledger (
    ledger_id, business_date, biz_id, turnover, transport, given_to_owner, taken_by_owner,
    given_to_owner_items, taken_by_owner_items, returned_to_house, manual_432, manual_441,
    manual_expense, manual_expense_items, coin_in_override, updated_by, updated_at
  ) values (
    new_id('ldg'), v_business_date, v_relevant.biz_id,
    coalesce(v_src.turnover, 0), coalesce(v_src.transport, 0), coalesce(v_src.given_to_owner, 0), coalesce(v_src.taken_by_owner, 0),
    coalesce(v_src.given_to_owner_items, '[]'::jsonb), coalesce(v_src.taken_by_owner_items, '[]'::jsonb),
    coalesce(v_src.returned_to_house, 0), coalesce(v_src.manual_432, 0), coalesce(v_src.manual_441, 0),
    coalesce(v_src.manual_expense, 0), coalesce(v_src.manual_expense_items, '[]'::jsonb),
    p_value, auth.uid(), coalesce(v_src.updated_at, now())
  )
  on conflict (business_date, (coalesce(biz_id, '')))
  do update set coin_in_override = excluded.coin_in_override;

  return public_daily_ledger((select l from daily_ledger_row_for_today() l limit 1));
end;
$$;
