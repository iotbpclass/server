-- v250 📦 L1 零件清单照最新简报改好 + 400 孔面包板 + 专属零件两班加起来算（2026-12-31）
-- 在 Supabase → SQL Editor 整份贴进去 → Run。可以重复跑。
--   1 新增「400 孔面包板」：带回家用。上课照旧用 830 孔
--   2 每课清单：W4 按钮 3→1；W9 拿掉 220Ω（RGB 模块里面有）；W11 拿掉 RGB、蜂鸣器；W12 补五颗灯；W16 沿用 W15 整块板；W26 灯是挑战才用
--   3 带回家清单：8 个作品换 400 孔。电子宠物、电子骰子照接线图要 32、34 行，400 孔只有 30 行 → 留 830 孔
--   4 跨课保留：W11–12、W14–16、W21–22、W23–25、W30–33
--   5 采购：个人专属的零件两班加起来（以前只算人多的那一班）；备品只加在上课用的，送学生的不加
-- 第 2、3 段只会改一次（旧的清单存在 app_settings.l1_bom_v250），以后重跑不会盖掉你自己改的。
-- 不动：现在的数量、点货、专属、交付纪录、计划采购、其他 Level 的清单。

do $chk$
declare x text;
begin
  foreach x in array array['uno', 'bb', 'btn', 'buzz', 'rgb', 'r220', 'led_r', 'led_y', 'led_g'] loop
    if not exists (select 1 from public.inv_items where id = x) then raise exception '库存里没有「%」这样零件，先不要跑，把这一行截图给 Claude', x; end if;
  end loop;
  foreach x in array array['inv_need', 'inv_purchase', '_ical_buy', '_inv_events', '_inv_hold_span', '_inv_pool'] loop
    if not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = x) then raise exception '少了函数 %，先不要跑，把这一行截图给 Claude', x; end if;
  end loop;
end $chk$;

-- ========== 1. 400 孔面包板 ==========
insert into public.inv_items (id, name, en, cat, unit, spec, price, share, note, sort)
select 'bb400', '400 孔面包板', 'Breadboard 400', 'part', '块', '30 行', 2.90, 'na', '带回家的作品用；上课用 830 孔。单价照旧采购表，买之前再看一次', b.sort
  from public.inv_items b where b.id = 'bb'
on conflict (id) do nothing;

-- ========== 2、3. 清单（只改一次） ==========
do $bom$
declare pj record;
begin
  if exists (select 1 from public.app_settings where key = 'l1_bom_v250') then raise notice '清单之前改过了，这次不动'; return; end if;
  insert into public.app_settings (key, value)
  select 'l1_bom_v250', jsonb_build_object('at', now(),
    'bom', (select coalesce(jsonb_agg(to_jsonb(b)), '[]') from public.inv_bom b where b.level = 'L1'),
    'proj', (select coalesce(jsonb_agg(to_jsonb(i)), '[]') from public.inv_proj_items i join public.inv_proj p on p.id = i.proj_id where p.level = 'L1'));

  -- 每课清单（基础要用的；挑战另外拿的不算）
  update public.inv_bom set qty = 1 where level = 'L1' and week = 'W4' and item_id = 'btn';
  delete from public.inv_bom where level = 'L1' and week = 'W9' and item_id = 'r220';
  delete from public.inv_bom where level = 'L1' and week = 'W11' and item_id in ('rgb', 'buzz');
  insert into public.inv_bom (level, week, item_id, qty) values
    ('L1', 'W11', 'led_r', 2), ('L1', 'W11', 'led_y', 2), ('L1', 'W11', 'led_g', 1), ('L1', 'W11', 'r220', 5), ('L1', 'W11', 'btn', 1),
    ('L1', 'W12', 'led_r', 2), ('L1', 'W12', 'led_y', 2), ('L1', 'W12', 'led_g', 1), ('L1', 'W12', 'r220', 5), ('L1', 'W12', 'btn', 1), ('L1', 'W12', 'rgb', 1), ('L1', 'W12', 'buzz', 1)
  on conflict (level, week, item_id) do update set qty = excluded.qty;
  insert into public.inv_bom (level, week, item_id, qty)
  select 'L1', 'W16', item_id, qty from public.inv_bom where level = 'L1' and week = 'W15'
  on conflict (level, week, item_id) do update set qty = greatest(public.inv_bom.qty, excluded.qty);
  delete from public.inv_bom where level = 'L1' and week = 'W26' and item_id in ('led_r', 'led_y', 'led_g', 'led_b', 'ledw', 'r220');

  -- 带回家清单
  for pj in select id, weeks from public.inv_proj where level = 'L1' loop
    if pj.weeks && array['W4', 'W7', 'W9', 'W14', 'W15', 'W17', 'W23', 'W24', 'W25', 'W26', 'W27'] and exists (select 1 from public.inv_proj_items where proj_id = pj.id and item_id = 'bb') then
      delete from public.inv_proj_items where proj_id = pj.id and item_id = 'bb';
      insert into public.inv_proj_items (proj_id, item_id, qty) values (pj.id, 'bb400', 1) on conflict do nothing;
    end if;
    if pj.weeks && array['W4'] then update public.inv_proj_items set qty = 1 where proj_id = pj.id and item_id = 'btn'; end if;
    if pj.weeks && array['W9'] then delete from public.inv_proj_items where proj_id = pj.id and item_id = 'r220'; end if;
    if pj.weeks && array['W11', 'W12'] then update public.inv_proj_items set qty = 5 where proj_id = pj.id and item_id = 'r220'; end if;
    if pj.weeks && array['W26'] then delete from public.inv_proj_items where proj_id = pj.id and item_id in ('led_r', 'led_y', 'led_g', 'led_b', 'ledw', 'r220'); end if;
    if pj.weeks && array['W4', 'W7', 'W9', 'W11', 'W12', 'W14', 'W15', 'W17', 'W23', 'W24', 'W25', 'W26', 'W27'] then
      update public.inv_proj set version = version + 1, updated_at = now() where id = pj.id;
    end if;
  end loop;
end $bom$;

-- ========== 4. 跨课保留（没设过才放） ==========
insert into public.app_settings (key, value) values ('inv_hold', '{}'::jsonb) on conflict (key) do nothing;
update public.app_settings
   set value = value || '{"L1": [["W11", "W12"], ["W14", "W15", "W16"], ["W21", "W22"], ["W23", "W24", "W25"], ["W30", "W31", "W32", "W33"]]}'::jsonb
 where key = 'inv_hold' and jsonb_typeof(value -> 'L1') is distinct from 'array';

-- ========== 5. 要几个 ==========
create or replace function public.inv_need(p_days integer default 14)
returns table(item_id text, need integer, cls text, week text, d date, held integer)
language sql stable security definer set search_path = public as $$
  with ev as (select e.*, row_number() over (partition by e.class_id order by e.d, e.t) k from public._inv_events(p_days) e),
  -- 跨周作品：这一堂跟下一堂是同一个作品 → 两堂中间零件还装着
  hold as (
    select a.class_id, a.level, a.d d_from, b.d d_to, a.t t_from, b.t t_to, a.week, b.week week_to
      from ev a join ev b on b.class_id = a.class_id and b.k = a.k + 1
     where public._inv_hold_span(a.level, a.week, b.week)
  ),
  -- 共用的：两班轮流用，看哪一堂要最多
  per as (
    select e.class_id, e.class_name, e.d, e.t, e.week, b.item_id, (b.qty * e.n)::int q
      from ev e join public.inv_bom b on b.level = e.level and b.week = e.week join public.inv_items i on i.id = b.item_id
     where e.d >= (now() at time zone 'Asia/Kuala_Lumpur')::date and i.active and i.cat <> 'cons' and i.share is distinct from 'own'
  ),
  heldq as (   -- 还装着的：前一堂和下一堂都用的零件，数量取小的
    select h.*, b.item_id, (least(b.qty, b2.qty) * ev.n)::int q
      from hold h join ev on ev.class_id = h.class_id and ev.d = h.d_from and ev.week = h.week
      join public.inv_bom b on b.level = h.level and b.week = h.week
      join public.inv_bom b2 on b2.level = h.level and b2.week = h.week_to and b2.item_id = b.item_id
      join public.inv_items i on i.id = b.item_id where i.active and i.cat <> 'cons' and i.share is distinct from 'own'
  ),
  tot as (
    select p.item_id, p.class_name, p.week, p.d, p.q,
           coalesce((select sum(hq.q) from heldq hq where hq.item_id = p.item_id and hq.class_id <> p.class_id
                      and (hq.d_from, hq.t_from) < (p.d, p.t) and (p.d, p.t) < (hq.d_to, hq.t_to)), 0)::int h
      from per p where p.q > 0
  ),
  x as (select tot.*, row_number() over (partition by tot.item_id order by q + h desc, d) rn from tot),
  -- 个人专属的：每人一份，每个班都要。一个一个学生算还差几个（扣掉已经发给他的），再把每班加起来
  own as (
    select e.class_id, e.class_name, e.d, e.t, e.week, b.item_id,
           (select coalesce(sum(greatest(b.qty - coalesce((select sum(a.qty) from public.inv_alloc a where a.student_id = s.id and a.item_id = b.item_id and a.returned_at is null), 0), 0)), 0)
              from public.students s where s.class_id = e.class_id and s.left_at is null)::int q
      from ev e join public.inv_bom b on b.level = e.level and b.week = e.week join public.inv_items i on i.id = b.item_id
     where e.d >= (now() at time zone 'Asia/Kuala_Lumpur')::date and i.active and i.cat <> 'cons' and i.share = 'own'
  ),
  ownc as (select distinct on (o.class_id, o.item_id) o.* from own o where o.q > 0 order by o.class_id, o.item_id, o.q desc, o.d, o.t)
  select x.item_id, (x.q + x.h)::int, x.class_name, x.week, x.d, x.h from x where rn = 1
  union all
  select o.item_id, sum(o.q)::int, string_agg(o.class_name, '＋' order by o.d, o.t), (array_agg(o.week order by o.d, o.t))[1], min(o.d), 0 from ownc o group by o.item_id;
$$;

do $sw$
declare a text; b text;
begin
  -- 采购：备品只加在上课用的
  select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = 'inv_purchase';
  if position('(ceil(coalesce((teach->i.id->>''need'')::int, 0) * (1 + i.spare_pct / 100.0))::int + coalesce((deliv->>i.id)::int, 0))' in a) = 0 then
    b := replace(a, 'ceil((coalesce((teach->i.id->>''need'')::int, 0) + coalesce((deliv->>i.id)::int, 0)) * (1 + i.spare_pct / 100.0))::int',
                    '(ceil(coalesce((teach->i.id->>''need'')::int, 0) * (1 + i.spare_pct / 100.0))::int + coalesce((deliv->>i.id)::int, 0))');
    if b = a then raise exception 'inv_purchase 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
  -- 日历的买零件提醒：专属零件一样两班加起来
  select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = '_ical_buy';
  if position('ownmax' in a) = 0 then
    b := replace(a, '(b.qty * greatest(e.n - case when i.share = ''own'' then coalesce(o.n, 0) else 0 end, 0))::int q',
      'case when i.share = ''own'' then (select coalesce(sum(greatest(b.qty - coalesce((select sum(al.qty) from public.inv_alloc al where al.student_id = st.id and al.item_id = b.item_id and al.returned_at is null), 0), 0)), 0) from public.students st where st.class_id = e.class_id and st.left_at is null)::int else (b.qty * e.n)::int end q');
    if b = a then raise exception '_ical_buy（1）跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    a := b;
    b := replace(a, 'where i.active and i.cat <> ''cons''
  ),
  gift as', 'where i.active and i.cat <> ''cons'' and i.share is distinct from ''own''
  ),
  gift as');
    if b = a then raise exception '_ical_buy（2）跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    a := b;
    b := replace(a, 'coalesce((select sum(p.q) from per p where p.item_id = s.item_id and p.class_id = s.class_id and p.d = s.d and p.t = s.t), 0)',
      'case when exists (select 1 from public.inv_items oi where oi.id = s.item_id and oi.share = ''own'')
                then coalesce((select sum(ownmax.q) from (select p.class_id, max(p.q) q from per p where p.item_id = s.item_id and (p.d, p.t) <= (s.d, s.t) group by p.class_id) ownmax), 0)
                else coalesce((select sum(p.q) from per p where p.item_id = s.item_id and p.class_id = s.class_id and p.d = s.d and p.t = s.t), 0) end');
    if b = a then raise exception '_ical_buy（3）跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
end $sw$;

-- ========== 结果 ==========
with nm as (select id, name, sort from public.inv_items),
wk as (
  select b.week, string_agg(nm.name || '×' || b.qty, '、' order by nm.sort, nm.id) t
    from public.inv_bom b join nm on nm.id = b.item_id where b.level = 'L1' and b.week in ('W4', 'W9', 'W11', 'W12', 'W16', 'W26') group by b.week
),
pj as (
  select p.name, p.weeks, max(case when i.item_id = 'bb400' then '400 孔' when i.item_id = 'bb' then '830 孔' end) bd,
         string_agg(nm.name || '×' || i.qty, '、' order by nm.sort, nm.id) t
    from public.inv_proj p left join public.inv_proj_items i on i.proj_id = p.id left join nm on nm.id = i.item_id where p.level = 'L1' group by p.id
)
select o as "次序", a as "项目", b as "结果", c as "清单" from (
  select 1 o, 0 n, '400 孔面包板' a, case when exists (select 1 from public.inv_items where id = 'bb400') then '✅' else '❌ 截图给 Claude' end b, '' c
  union all select 2, 0, '专属零件两班加起来', case when position('ownc' in pg_get_functiondef('public.inv_need(integer)'::regprocedure)) > 0 and position('ownmax' in (select pg_get_functiondef(oid) from pg_proc where pronamespace = 'public'::regnamespace and proname = '_ical_buy')) > 0 then '✅' else '❌ 截图给 Claude' end, ''
  union all select 3, 0, '备品只加上课用的', case when position('/ 100.0))::int + coalesce((deliv' in pg_get_functiondef('public.inv_purchase(integer)'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end, ''
  union all select 4, substr(week, 2)::int, '上课 ' || week, '✅', t from wk
  union all select 5, coalesce((select min(substr(w, 2)::int) from unnest(weeks) w), 99), '带回家 ' || name || '（' || array_to_string(weeks, '、') || '）', coalesce(bd, '还没定'), coalesce(t, '') from pj) z
 order by o, n;
