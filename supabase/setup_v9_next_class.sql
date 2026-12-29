-- =====================================================================
-- setup_v9_next_class.sql　学生「今日」的下一堂：上课时也看得到真正的下一堂
-- 原来：今天这堂还没下课时，只回到今天为止，不知道下一堂是哪天。
-- 现在：一直回到今天之后的第一堂（中间的假期、停课、复习、成品化日照样列出来）。
-- 只读课表，不会动到任何资料。可以重复跑。
-- =====================================================================
create or replace function public.my_next_class()
returns table(d date, kind text, week text, t_start text, t_end text, note text)
language plpgsql stable security definer
set search_path to 'public'
as $$
declare
  cid uuid;
  today date := (now() at time zone 'Asia/Kuala_Lumpur')::date;
  nxt date;
begin
  select s.class_id into cid from public.students s
   where s.auth_user_id = auth.uid() and s.left_at is null and s.class_id is not null limit 1;
  if cid is null then return; end if;
  if not exists (select 1 from public.classes c where c.id = cid and c.auto and not c.archived and not c.demo) then return; end if;
  select min(p.d) into nxt from public._class_plan(cid, today + 120) p where p.kind = 'lesson' and p.d > today;
  return query
    select p.d, p.kind, p.week, p.t_start, p.t_end, p.note
      from public._class_plan(cid, coalesce(nxt, today + 120)) p
     where p.d >= today and p.d <= coalesce(nxt, today + 120) and p.kind <> 'over'
     order by p.d, p.t_start
     limit 12;
end $$;
revoke all on function public.my_next_class() from public, anon;
grant execute on function public.my_next_class() to authenticated;

select '下一堂' as "项目",
  case when pg_get_functiondef('public.my_next_class()'::regprocedure) like '%p.d > today;%' then '✅ 好了' else '❌ 没换到' end as "结果";
