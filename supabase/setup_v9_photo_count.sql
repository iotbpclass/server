-- v247 📷 交基础／挑战时已经附了照片，也算交了成品照片（学生画面不再一直提醒他交照片）
-- 只换 my_photo_today() 这一个函数：多回传 task_photos（这一课的作品里附了几张）。不动资料，可以重复跑。
-- 要先跑过 setup_v9_photo_task.sql、setup_v9_grace.sql、setup_v9_no_auto_absent.sql。
create or replace function public.my_photo_today()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me public.students; c public.classes; p public.photo_subs; e time; n int;
begin
  select * into me from public.students where auth_user_id = auth.uid();
  if me.id is null then return null; end if;
  select * into c from public.classes where id = me.class_id;
  if c.id is null then return null; end if;
  select * into p from public.photo_subs where student_id = me.id and class_id = c.id and week = c.week and date = public.today_myt();
  select coalesce(sum(coalesce(array_length(s.photos, 1), 0)), 0) into n
    from public.submissions s
   where s.student_id = me.id and s.week = c.week and (s.level = c.level or s.level = '') and not s.review;   -- 跟 my_week_submissions 同一个范围
  e := case when c.date = public.today_myt() and not c.archived then public._class_end_today(c) end;
  return jsonb_build_object('photos', coalesce(to_jsonb(p.photos), '[]'::jsonb), 'task_photos', n, 'end', to_char(e, 'HH24:MI'), 'grace', public._grace_min(), 'class_id', c.id, 'date', public.today_myt());
end $$;
revoke all on function public.my_photo_today() from public, anon;
grant execute on function public.my_photo_today() to authenticated;

select case when position('task_photos' in pg_get_functiondef('public.my_photo_today()'::regprocedure)) > 0
            then '✅ 装好了：交作品时附的照片也算' else '❌ 没装到，把这一行截图给 Claude' end as "结果";
