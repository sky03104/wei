-- supabase/rls_speedup.sql
-- 2026-12-06：修好「canceling statement due to statement timeout」（逾時 8 秒）。
-- 原因：records／machines 等表的讀取規則是 can_see_machine(machine_id)，每讀一筆就呼叫一次
--       （函式裡再查 profiles、permissions），紀錄一多整批查詢就變很慢（8 千筆讀完要 0.8 秒、
--       首頁 dashboard 1.7 秒、一次十幾台一起查就撞到 8 秒上限）。
-- 修法：先用 (select current_role_name()) 判斷一次是不是管理員／巡邏人員，是就整批放行；
--       只有台主才逐筆呼叫 can_see_machine()。誰能看什麼完全沒變。
-- 實測（管理員）：讀全部紀錄 805→3 毫秒、全部骰台日報表 846→19 毫秒、dashboard 1755→107 毫秒。
-- 已於 2026-12-06 在 Supabase 專案 wei 套用（public 與 wei3 兩個 schema 都已套用）。可重複執行。
-- 注意：之後如果重跑 policies.sql 會把這幾條規則改回舊寫法，請在它後面再跑一次這支。

do $fix$
declare s text;
begin
  foreach s in array array['public','wei3'] loop
    execute format($p$alter policy records_select on %1$I.records using ((select %1$I.current_role_name()) in ('admin','patrol') or %1$I.can_see_machine(machine_id))$p$, s);
    execute format($p$alter policy machines_select on %1$I.machines using ((select %1$I.current_role_name()) in ('admin','patrol') or %1$I.can_see_machine(machine_id))$p$, s);
    execute format($p$alter policy settlements_select on %1$I.settlements using ((select %1$I.current_role_name()) in ('admin','patrol') or %1$I.can_see_machine(machine_id))$p$, s);
    execute format($p$alter policy settlements_write on %1$I.settlements using ((select %1$I.can_record()) and ((select %1$I.current_role_name()) in ('admin','patrol') or %1$I.can_see_machine(machine_id))) with check ((select %1$I.can_record()) and ((select %1$I.current_role_name()) in ('admin','patrol') or %1$I.can_see_machine(machine_id)))$p$, s);
    execute format($p$alter policy meter_rates_select on %1$I.meter_rates using (machine_id = '' or (select %1$I.current_role_name()) in ('admin','patrol') or %1$I.can_see_machine(machine_id))$p$, s);
    execute format($p$alter policy prizes_select on %1$I.prizes using (machine_id = '' or (select %1$I.current_role_name()) in ('admin','patrol') or %1$I.can_see_machine(machine_id))$p$, s);
    execute format($p$alter policy quick_amounts_select on %1$I.quick_amounts using (machine_id = '' or (select %1$I.current_role_name()) in ('admin','patrol') or %1$I.can_see_machine(machine_id))$p$, s);
  end loop;
end $fix$;
