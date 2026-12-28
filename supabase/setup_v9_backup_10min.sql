-- =====================================================================
-- V9：latest.json 最多 10 分钟备份一次（2026-12-28）
-- 在 Supabase → SQL Editor 整份贴进去 → Run。可以重复跑。跑这份不会动到任何资料。
--
-- 以前：资料一有变，每分钟就把整份 latest.json 重做一次。
-- 现在：离上次成功备份不到 10 分钟，就先当作没变；时间到了，这段时间的改动一次备份。
-- 不受影响：
--   · daily_日期.json：每天的完整备份、晚上 10 点那次，照旧
--   · 设定页「马上备份」：照旧马上做
--   · 上次备份失败：照旧每分钟重试，不用等 10 分钟
--   · 照片和文件：照旧每分钟补
-- 想换回每分钟一次：重新跑 setup.sql 里 svc_backup_info 那一段。
-- =====================================================================
create or replace function public.svc_backup_info()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'stamp', case
      when b.last_stamp is not null and b.last_error is null
       and b.last_at > now() - interval '9 minutes 30 seconds'      -- 每分钟检查一次，抓 9 分半，才不会变成 11 分钟
      then b.last_stamp
      else public.svc_data_stamp() end,
    'last_stamp', b.last_stamp,
    'refresh_token', (select refresh_token from private.google where id = 1),
    'folder_id', (select folder_id from private.google where id = 1))
  from (select 1) x left join private.backup_state b on b.id = 1;
$$;
revoke all on function public.svc_backup_info() from public, anon, authenticated;
grant execute on function public.svc_backup_info() to service_role;

-- ---------- 跑完看这里：要是 ✅ ----------
select case when position('9 minutes' in pg_get_functiondef('public.svc_backup_info()'::regprocedure)) > 0
             and has_function_privilege('service_role', 'public.svc_backup_info()', 'execute')
             and not has_function_privilege('authenticated', 'public.svc_backup_info()', 'execute')
             and not has_function_privilege('anon', 'public.svc_backup_info()', 'execute')
             and jsonb_exists(public.svc_backup_info(), 'refresh_token') then '✅' else '❌ 截图给 Claude' end as "10 分钟备份一次";
