-- v254：L2 零件分「基本」和「挑战／选用」、电子宠物只带回 OLED 版、停车定位器默认基础版、成品加 400 孔板（可以重复跑）
-- 先跑过 setup_l2_bom.sql、setup_v9_deliver.sql、setup_v9_plan.sql

do $chk$
declare f text; m text;
begin
  foreach f in array array['_inv_deliv_line', '_inv_src', '_inv_year', 'inv_data', 'inv_bom_set', 'inv_delete', 'is_teacher'] loop
    if not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = f) then raise exception '少了函数 %，先不要跑，把这一行截图给 Claude', f; end if;
  end loop;
  select string_agg(x, '、') into m from unnest(array['uno', 'btn', 'ultra', 'ldr', 'buzz', 'led_r', 'r220', 'oled', 'lcd', 'pot', 'soil', 'dht11', 'mb102', 'mic', 'pir', 'servo', 'psu5v', 'bb400']) x where not exists (select 1 from public.inv_items i where i.id = x);
  if m is not null then raise exception '库存找不到这几样：%。先不要跑，把这一行截图给 Claude', m; end if;
end $chk$;

-- ========== 1. 挑战／选用的零件：另外放，看得到，但不算进「要准备几个」 ==========
create table if not exists public.inv_bom_opt (
  level text not null, week text not null, item_id text not null references public.inv_items(id),
  qty integer not null check (qty between 1 and 99), primary key (level, week, item_id));
alter table public.inv_bom_opt enable row level security;
drop policy if exists teacher_all on public.inv_bom_opt;
create policy teacher_all on public.inv_bom_opt to authenticated using (public.is_teacher()) with check (public.is_teacher());
revoke all on public.inv_bom_opt from anon;
grant select, insert, update, delete on public.inv_bom_opt to authenticated;

create or replace function public.inv_bom_set2(p_level text, p_week text, p_items jsonb, p_opt jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r jsonb;
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  if exists (select 1 from jsonb_array_elements(coalesce(p_opt, '[]')) x where coalesce(x->>'qty', '') !~ '^\d{1,2}$' or (x->>'qty')::int < 1) then
    return jsonb_build_object('ok', false, 'error', '数量要 1–99 的整数');
  end if;
  r := public.inv_bom_set(p_level, p_week, p_items);
  if not (r->>'ok')::boolean then return r; end if;
  delete from public.inv_bom_opt where level = p_level and week = p_week;
  insert into public.inv_bom_opt (level, week, item_id, qty)
  select p_level, p_week, x->>'item', sum((x->>'qty')::int) from jsonb_array_elements(coalesce(p_opt, '[]')) x
   where exists (select 1 from public.inv_items i where i.id = x->>'item' and i.active) group by x->>'item';
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.inv_bom_set2(text, text, jsonb, jsonb) from public, anon;
grant execute on function public.inv_bom_set2(text, text, jsonb, jsonb) to authenticated;

do $d$
declare a text; b text;
begin
  select pg_get_functiondef('public.inv_data()'::regprocedure) into a;
  if position('inv_bom_opt' in a) = 0 then
    b := replace(a, '''proj'', coalesce((', '''bom_opt'', coalesce((select jsonb_agg(jsonb_build_object(''level'', level, ''week'', week, ''item'', item_id, ''qty'', qty)) from public.inv_bom_opt), ''[]''),
    ''proj'', coalesce((');
    if b = a then raise exception 'inv_data 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
end $d$;

do $d$
declare a text; b text;
begin
  select pg_get_functiondef('public.inv_delete(text)'::regprocedure) into a;
  if position('inv_bom_opt' in a) = 0 then
    b := replace(a, 'or exists (select 1 from public.inv_bom where item_id = p_id)', 'or exists (select 1 from public.inv_bom where item_id = p_id) or exists (select 1 from public.inv_bom_opt where item_id = p_id)');
    if b = a then raise exception 'inv_delete 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
end $d$;

-- ========== 2. 选的那一课要做到最后一课，才可以交付（例如电子宠物：W7 是 LCD，W8 才是带回家的 OLED） ==========
do $g$
declare a text; b text;
begin
  select pg_get_functiondef('public._inv_deliv_line(jsonb)'::regprocedure) into a;
  if position('才能带回家' in a) = 0 then
    b := replace(a, '  if done then prob := ''已经交付过了''; end if;', '  if th.id is not null and pr.id is not null and cardinality(pr.weeks) > 1 and th.week <> (select w from unnest(pr.weeks) w order by substr(w, 2)::int desc limit 1) then
    prob := coalesce(prob, ''「'' || pr.name || ''」要做完 '' || (select w from unnest(pr.weeks) w order by substr(w, 2)::int desc limit 1) || '' 才能带回家，这条选的是 '' || th.week || ''。请先改选。'');
  end if;
  if done then prob := ''已经交付过了''; end if;');
    if b = a then raise exception '_inv_deliv_line 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
end $g$;

-- ========== 3. L2 清单（只改一次；之后在 App 改的不会被盖掉） ==========
do $l2$
declare x record; q int; skip text := ''; pid text; nm text; w text[]; cw jsonb;
begin
  if exists (select 1 from public.app_settings where key = 'l2_bom_v254') then return; end if;
  insert into public.app_settings (key, value) select 'l2_bom_v254', jsonb_build_object('at', now(),
    'bom', (select coalesce(jsonb_agg(to_jsonb(b)), '[]') from public.inv_bom b where level = 'L2'),
    'proj', (select coalesce(jsonb_agg(to_jsonb(p)), '[]') from public.inv_proj p where level = 'L2'),
    'proj_items', (select coalesce(jsonb_agg(to_jsonb(i)), '[]') from public.inv_proj_items i join public.inv_proj p on p.id = i.proj_id where p.level = 'L2'),
    'works', (select coalesce(jsonb_agg(jsonb_build_object('week', week, 'work', work)), '[]') from public.course_weeks where level = 'L2'));
  -- 挑战才用、按题目领、选用 → 移过去。was = 现在写几个，keep = 基本留几个
  for x in select * from (values
      ('W3', 'ldr', 1, 0), ('W4', 'buzz', 1, 0), ('W8', 'btn', 2, 1), ('W9', 'ultra', 1, 0), ('W10', 'ultra', 2, 1), ('W10', 'led_r', 1, 0), ('W10', 'r220', 1, 0), ('W11', 'buzz', 1, 0),
      ('W14', 'btn', 1, 0), ('W15', 'btn', 1, 0), ('W15', 'oled', 1, 0), ('W17', 'lcd', 1, 0), ('W18', 'pot', 1, 0), ('W25', 'soil', 1, 0), ('W25', 'dht11', 1, 0), ('W29', 'mb102', 1, 0),
      ('W30', 'pir', 1, 0), ('W30', 'ultra', 1, 0), ('W30', 'soil', 1, 0), ('W30', 'dht11', 1, 0), ('W30', 'ldr', 1, 0),
      ('W31', 'pir', 1, 0), ('W31', 'ultra', 1, 0), ('W31', 'soil', 1, 0), ('W31', 'dht11', 1, 0), ('W31', 'ldr', 1, 0),
      ('W32', 'pir', 1, 0), ('W32', 'ultra', 1, 0), ('W32', 'soil', 1, 0), ('W32', 'dht11', 1, 0), ('W32', 'ldr', 1, 0),
      ('W34', 'pir', 1, 0), ('W34', 'ultra', 1, 0), ('W34', 'buzz', 1, 0), ('W34', 'dht11', 1, 0), ('W34', 'lcd', 1, 0), ('W34', 'led_r', 1, 0), ('W34', 'r220', 1, 0), ('W34', 'servo', 1, 0), ('W34', 'psu5v', 1, 0), ('W34', 'mic', 1, 0)
    ) v(wk, it, was, keep) loop
    select b.qty into q from public.inv_bom b where b.level = 'L2' and b.week = x.wk and b.item_id = x.it;
    if q is distinct from x.was then skip := skip || ' ' || x.wk || ' ' || x.it || '（现在 ' || coalesce(q::text, '没有') || '）'; continue; end if;
    if x.keep = 0 then delete from public.inv_bom where level = 'L2' and week = x.wk and item_id = x.it;
    else update public.inv_bom set qty = x.keep where level = 'L2' and week = x.wk and item_id = x.it; end if;
    insert into public.inv_bom_opt values ('L2', x.wk, x.it, x.was - x.keep) on conflict (level, week, item_id) do update set qty = excluded.qty;
  end loop;
  -- 同一件作品的两课：名字去掉括号要一样，学生才会只看到一件，而且要上完后面那一课
  update public.course_weeks set work = '电子宠物（LCD 版）' where level = 'L2' and week = 'W7';
  update public.course_weeks set work = '电子宠物（OLED 版）' where level = 'L2' and week = 'W8';
  update public.course_weeks set work = '自动开盖垃圾桶' where level = 'L2' and week = 'W10';
  update public.course_weeks set work = '自动开盖垃圾桶（模型版）' where level = 'L2' and week = 'W11';
  for nm, w in select * from (values ('电子宠物', array['W7', 'W8']), ('自动开盖垃圾桶', array['W10', 'W11'])) v(n, ws) loop
    select p.id into pid from public.inv_proj p where p.level = 'L2' and p.status <> 'off' and w[2] = any (p.weeks) order by (p.status = 'ok') desc, cardinality(p.weeks) desc limit 1;
    if pid is null then skip := skip || ' 找不到作品 ' || w[2]; continue; end if;
    delete from public.inv_proj p where p.level = 'L2' and p.id <> pid and p.status = 'draft' and p.weeks && w and not exists (select 1 from public.inv_deliv d where d.proj_id = p.id);
    update public.inv_proj set name = nm, weeks = w where id = pid;
    if exists (select 1 from public.inv_proj p where p.level = 'L2' and p.id <> pid and p.status <> 'off' and p.weeks && w) then skip := skip || ' 「' || nm || '」还有另一份已确认的清单，请在作品 BOM 停用多出来的'; end if;
  end loop;
  select value into cw from public.app_settings where key = 'course_works';
  if cw ? 'L2' then
    update public.app_settings set value = jsonb_set(value, '{L2}', '[["W3"],["W5"],["W7","W8"],["W10","W11"],["W14"],["W15"],["W17"],["W19"],["W22"],["W24"],["W27"],["W30","W31","W32"]]'::jsonb) where key = 'course_works';
  end if;
  -- 停车定位器：默认基础版，没有按钮
  delete from public.inv_proj_items i using public.inv_proj p where p.id = i.proj_id and p.level = 'L2' and p.weeks = array['W15'] and i.item_id = 'btn';
  -- 已确认的 11 件都加一块 400 孔板（接线图最多用到第 23 行）
  insert into public.inv_proj_items (proj_id, item_id, qty)
  select p.id, 'bb400', 1 from public.inv_proj p where p.level = 'L2' and p.status = 'ok' and not exists (select 1 from public.inv_proj_items i where i.proj_id = p.id and i.item_id in ('bb', 'bb400'));
  update public.inv_proj set version = version + 1 where level = 'L2' and status = 'ok';
  update public.app_settings set value = value || jsonb_build_object('skip', skip) where key = 'l2_bom_v254';
end $l2$;

-- ========== 结果 ==========
select a as "项目", b as "结果" from (
  select 0 o, 0 n, '没有照预期改到的' a, coalesce(nullif((select value->>'skip' from public.app_settings where key = 'l2_bom_v254'), ''), '✅ 没有') b
  union all select 1, substr(w.week, 2)::int, w.week || ' 挑战／选用', string_agg(i.name || ' ×' || w.qty, '、' order by i.sort) from public.inv_bom_opt w join public.inv_items i on i.id = w.item_id where w.level = 'L2' group by w.week
  union all select 2, substr(p.weeks[1], 2)::int, array_to_string(p.weeks, '、') || ' ' || p.name || case when p.status = 'draft' then '（草稿）' else '' end,
      (select string_agg(i.name || ' ×' || x.qty, '、' order by i.sort) from public.inv_proj_items x join public.inv_items i on i.id = x.item_id where x.proj_id = p.id) from public.inv_proj p where p.level = 'L2' and p.status <> 'off') z order by o, n;
