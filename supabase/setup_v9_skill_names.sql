-- V9.1（v243）：技能名 + 开给学生 + 日历的买零件提醒
-- 跑法：Supabase → SQL Editor → 整份贴上 → Run。跑完每一格都要是 ✅。
-- 可以重复跑：你自己改过的技能名不会被盖掉，也不会动到学生资料。
-- 日历的提醒还要更新 Edge Function「iot-ical」才会出现。

begin;

-- 0 先检查：少一样就停，什么都不改
do $chk$
declare miss text := '';
begin
  if to_regclass('public.course_learn') is null then miss := miss || ' setup_v8910_learn.sql'; end if;
  if to_regclass('public.course_links') is null then miss := miss || ' setup_course.sql'; end if;
  if to_regprocedure('public.skill_topic(text,text)') is null then miss := miss || ' setup_v9_skills.sql'; end if;
  if to_regprocedure('public.inv_skill_internal(uuid,text,text)') is null then miss := miss || ' setup_v89_inventions.sql'; end if;
  if to_regprocedure('public._inv_events(integer)') is null or to_regprocedure('public._inv_pool()') is null then miss := miss || ' 零件库存的 SQL'; end if;
  if to_regprocedure('public.svc_ical_feed(text)') is null then miss := miss || ' setup4e.sql'; end if;
  if miss <> '' then raise exception '先跑这些：%。这次什么都没有改。', miss; end if;
end $chk$;

-- 1 技能名：每一课一个，放在「学到什么」同一张表
alter table public.course_learn add column if not exists skill text not null default '';
alter table public.course_learn drop constraint if exists course_learn_skill_len;
alter table public.course_learn add constraint course_learn_skill_len check (char_length(skill) <= 20);

-- 课名（发明认技能用的，照旧）
create or replace function public.skill_title(p_level text, p_week text) returns text
  language sql stable security definer set search_path to 'public' as $$
  select coalesce(nullif((select btrim(topic) from public.course_weeks where level = p_level and week = p_week), ''), p_week);
$$;
revoke all on function public.skill_title(text, text) from public, anon, authenticated;
grant execute on function public.skill_title(text, text) to service_role;

-- 宠物说的、宠物页列的技能：有技能名就用技能名，没有才用课名
create or replace function public.skill_topic(p_level text, p_week text) returns text
  language sql stable security definer set search_path to 'public' as $$
  select coalesce((select nullif(btrim(skill), '') from public.course_learn where level = p_level and week = p_week), public.skill_title(p_level, p_week));
$$;

-- 宠物发明：照旧看课名认技能（条件不变），只是说出来的换成技能名
create or replace function public.inv_skill_internal(p_student uuid, p_kw text, p_nokw text)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce((
    select jsonb_build_object('state', public.skill_state(s.due), 'week', s.week, 'level', s.level, 'topic', public.skill_topic(s.level, s.week))
      from public.pet_skills s
     where s.student_id = p_student
       and public.skill_title(s.level, s.week) ~* p_kw
       and (p_nokw is null or public.skill_title(s.level, s.week) !~* p_nokw)
     order by case public.skill_state(s.due) when 'ok' then 0 when 'soon' then 1 else 2 end, s.due desc
     limit 1), jsonb_build_object('state', 'none'));
$$;

CREATE OR REPLACE FUNCTION public.my_inventions()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p public.pets := public.my_pet_row(); lv text; out jsonb;
begin
  if p.id is null then return jsonb_build_object('ok', false, 'error', '先领养一只宠物。'); end if;
  if p.student_id is null then return jsonb_build_object('ok', false, 'demo', true, 'error', '体验班没有发明。'); end if;
  select level into lv from public.students where id = p.student_id;
  select jsonb_agg(jsonb_build_object(
           'id', c.id, 'nm', c.nm, 'ic', c.ic, 'price', c.price,
           'owned', i.inv is not null, 'x', i.x, 'y', i.y,
           'skill', public.inv_skill_internal(p.student_id, c.kw, c.nokw),
           'hint', (select jsonb_build_object('week', w.week, 'topic', public.skill_topic(w.level, w.week)) from public.course_weeks w
                     where w.level = lv and w.topic ~* c.kw and (c.nokw is null or w.topic !~* c.nokw)
                     order by nullif(regexp_replace(w.week, '\D', '', 'g'), '')::int limit 1)
         ) order by c.sort)
    into out
    from public.inv_catalog() c
    left join public.pet_inventions i on i.student_id = p.student_id and i.inv = c.id;
  return jsonb_build_object('ok', true, 'bones', p.bones, 'items', coalesce(out, '[]'::jsonb));
end $function$;

-- 老师改技能名（上过的课也可以改；留空 = 用课名）
create or replace function public.course_skill_set(p_level text, p_week text, p_skill text) returns jsonb
  language plpgsql security definer set search_path to 'public' as $$
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  insert into public.course_learn(level, week, skill) values (p_level, p_week, left(btrim(coalesce(p_skill, '')), 20))
  on conflict (level, week) do update set skill = excluded.skill, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.course_skill_set(text, text, text) from public, anon;
grant execute on function public.course_skill_set(text, text, text) to authenticated;

-- L1 的 33 个技能名（W18、W28、W36 停用，没有）。已经有技能名的不盖
insert into public.course_learn(level, week, skill) values
  ('L1','W1','点亮 LED'),
  ('L1','W2','让灯一闪一闪'),
  ('L1','W3','用按钮控制灯'),
  ('L1','W4','用变量记住状态'),
  ('L1','W5','如果…否则'),
  ('L1','W6','让蜂鸣器发声'),
  ('L1','W7','重复指定次数'),
  ('L1','W8','控制灯的亮度'),
  ('L1','W9','混出各种颜色'),
  ('L1','W10','读旋钮的数字'),
  ('L1','W11','用计时器'),
  ('L1','W12','看数字换表情'),
  ('L1','W13','用磁铁当开关'),
  ('L1','W14','先画图再接线'),
  ('L1','W15','响了要按才停'),
  ('L1','W16','发现『刚刚变了』'),
  ('L1','W17','留住提醒再清掉'),
  ('L1','W19','两个条件一起看'),
  ('L1','W20','抽随机数'),
  ('L1','W21','用灯排出点数'),
  ('L1','W22','测试公不公平'),
  ('L1','W23','分辨天亮天黑'),
  ('L1','W24','分成三档亮度'),
  ('L1','W25','切换不同模式'),
  ('L1','W26','数一数动作几次'),
  ('L1','W27','比谁先按'),
  ('L1','W29','画作品设计图'),
  ('L1','W30','一部分一部分测试'),
  ('L1','W31','找问题、修问题'),
  ('L1','W32','装壳和实测'),
  ('L1','W33','介绍自己的作品'),
  ('L1','W34','独立做出作品'),
  ('L1','W35','认识新感应器')
on conflict (level, week) do update set skill = excluded.skill where btrim(public.course_learn.skill) = '';

-- 2 开给学生：Apps Script 开好以后，把那几份记成「开了」（只认学生的文件）
create or replace function public.course_links_opened(p_ids text[]) returns jsonb
  language plpgsql security definer set search_path to 'public' as $$
declare n int;
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  update public.course_links set link_ok = true where id = any (p_ids) and audience = 'student' and not link_ok;
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'n', n);
end $$;
revoke all on function public.course_links_opened(text[]) from public, anon;
grant execute on function public.course_links_opened(text[]) to authenticated;

-- 3 日历：接下来 p_days 天，每一堂课「第一次不够」的零件
--   零件会重复用，所以照日期排，只列还没买够的那一部分，同一样不会每一堂都叫你买
--   没点过货的不知道够不够，另外列出来；要送给学生带走的（赠送作品）也算进去
create or replace function public._ical_buy(p_days integer default 90) returns jsonb
  language sql stable security definer set search_path to 'public' as $$
  with ev as (
    select e.*, row_number() over (partition by e.class_id order by e.d, e.t) k
      from public._inv_events(p_days) e join public.classes c on c.id = e.class_id
     where coalesce(c.auto, false) and c.first_day is not null
  ),
  hold as (   -- 跟 inv_need 一样：同一个作品的两堂课中间，零件还装着
    select a.class_id, a.level, a.d d_from, b.d d_to, a.t t_from, b.t t_to, a.week, b.week week_to
      from ev a join ev b on b.class_id = a.class_id and b.k = a.k + 1
     where public._inv_hold_span(a.level, a.week, b.week)
  ),
  own as (    -- 专属零件：已经发到这个班的学生有几个
    select s.class_id, a.item_id, count(*)::int n from public.inv_alloc a join public.students s on s.id = a.student_id
     where a.returned_at is null group by 1, 2
  ),
  per as (
    select e.class_id, e.class_name, e.level, e.d, e.t, e.week, b.item_id,
           (b.qty * greatest(e.n - case when i.share = 'own' then coalesce(o.n, 0) else 0 end, 0))::int q
      from ev e join public.inv_bom b on b.level = e.level and b.week = e.week join public.inv_items i on i.id = b.item_id
      left join own o on o.class_id = e.class_id and o.item_id = b.item_id
     where e.d >= public.today_myt() and i.active and i.cat <> 'cons'
  ),
  heldq as (
    select h.*, b.item_id, (least(b.qty, b2.qty) * greatest(ev.n - case when i.share = 'own' then coalesce(o.n, 0) else 0 end, 0))::int q
      from hold h join ev on ev.class_id = h.class_id and ev.d = h.d_from and ev.week = h.week
      join public.inv_bom b on b.level = h.level and b.week = h.week
      join public.inv_bom b2 on b2.level = h.level and b2.week = h.week_to and b2.item_id = b.item_id
      join public.inv_items i on i.id = b.item_id
      left join own o on o.class_id = h.class_id and o.item_id = b.item_id
     where i.active and i.cat <> 'cons'
  ),
  gift as (   -- 赠送作品：学生带走的，算在那个作品的最后一堂
    select distinct on (e.class_id, p.id) e.class_id, e.class_name, e.level, e.d, e.t, e.week, p.id pid,
           (select count(*) from public.students s where s.class_id = e.class_id and s.left_at is null
              and not exists (select 1 from public.inv_deliv d where d.student_id = s.id and d.proj_id = p.id and d.kind = 'gift' and d.status = 'done'))::int n
      from ev e join public.inv_proj p on p.level = e.level and e.week = any (p.weeks) and p.gift and p.status = 'ok'
     where e.d >= public.today_myt()
     order by e.class_id, p.id, e.d desc
  ),
  giftq as (
    select g.class_id, g.class_name, g.level, g.d, g.t, g.week, pi.item_id, (pi.qty * g.n)::int q
      from gift g join public.inv_proj_items pi on pi.proj_id = g.pid join public.inv_items i on i.id = pi.item_id
     where g.n > 0 and i.active and i.cat <> 'cons'
  ),
  slot as (select class_id, class_name, level, d, t, week, item_id from per where q > 0 union select class_id, class_name, level, d, t, week, item_id from giftq),
  need as (
    select s.*,
           coalesce((select sum(p.q) from per p where p.item_id = s.item_id and p.class_id = s.class_id and p.d = s.d and p.t = s.t), 0)
         + coalesce((select sum(h.q) from heldq h where h.item_id = s.item_id and h.class_id <> s.class_id
                      and (h.d_from, h.t_from) < (s.d, s.t) and (s.d, s.t) < (h.d_to, h.t_to)), 0)
         + coalesce((select sum(g.q) from giftq g where g.item_id = s.item_id and (g.d, g.t) <= (s.d, s.t)), 0) n
      from slot s
  ),
  run as (
    select n.*, coalesce(max(n.n) over w, 0) seen, row_number() over (partition by n.item_id order by n.d, n.t, n.class_id) rk
      from need n window w as (partition by n.item_id order by n.d, n.t, n.class_id rows between unbounded preceding and 1 preceding)
  ),
  miss as (
    select r.*, i.name, i.unit, i.sort, i.counted, (r.n - greatest(p.avail, r.seen))::int q
      from run r join public.inv_items i on i.id = r.item_id join public._inv_pool() p on p.item_id = r.item_id
     where case when i.counted then r.n > greatest(p.avail, r.seen) else r.rk = 1 end
  )
  select coalesce(jsonb_agg(x.j order by x.d, x.t), '[]'::jsonb) from (
    select d, t, jsonb_build_object('cid', class_id, 'cls', class_name, 'level', level, 'week', week, 'd', d,
             'items', coalesce(jsonb_agg(jsonb_build_object('n', name, 'q', q, 'u', coalesce(unit, '')) order by sort, name) filter (where counted), '[]'::jsonb),
             'uncounted', coalesce(jsonb_agg(name order by sort, name) filter (where not counted), '[]'::jsonb)) j
      from miss group by class_id, class_name, level, week, d, t) x;
$$;
revoke all on function public._ical_buy(integer) from public, anon, authenticated;
grant execute on function public._ical_buy(integer) to service_role;

CREATE OR REPLACE FUNCTION public.svc_ical_feed(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'private'
AS $function$
declare
  tk     private.ical_tokens%rowtype;
  tid    uuid;
  today  date := (now() at time zone 'Asia/Kuala_Lumpur')::date;
  v_to   date := today + 400;
  s      jsonb;
  sname  text := '';
  scls   uuid;
  c      record;
  cj     jsonb;
  plan   jsonb;
  out    jsonb := '[]'::jsonb;
  buy    jsonb := '[]'::jsonb;
  errs   jsonb := '[]'::jsonb;
begin
  if p_token is null or p_token !~ '^[0-9a-f]{40}$' then return null; end if;
  select * into tk from private.ical_tokens where token = p_token;
  if not found then return null; end if;
  update private.ical_tokens set last_used = now()
   where token = p_token and (last_used is null or last_used < now() - interval '10 minutes');

  if not tk.is_teacher then
    select to_jsonb(st) into s from public.students st where st.id = tk.student_id;
    if s is null then return null; end if;
    sname := coalesce(s->>'name', '');
    -- 已离开：网址还在但日历是空的（恢复后又会有）
    if coalesce(s->>'left_at', '') = '' then scls := (s->>'class_id')::uuid; end if;
  end if;

  -- class_plan 是给老师用的：在这个交易里暂时当作老师来叫（跟老师在「📅 时间表」看到的一样）
  select user_id into tid from public.teachers order by created_at limit 1;
  if tid is null then return null; end if;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', tid, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', tid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);

  for c in
    select cl.* from public.classes cl
    where cl.level <> '体验班' and not cl.archived and not cl.demo
      and ((tk.is_teacher) or (cl.id = scls))
    order by cl.name
  loop
    cj := to_jsonb(c);
    if not coalesce((cj->>'auto')::boolean, false) or coalesce(cj->>'first_day', '') = '' then continue; end if;
    begin
      execute format('select coalesce(jsonb_agg(to_jsonb(r)), ''[]''::jsonb) from public.class_plan(p_id => %L, p_to => %L) r', c.id, v_to)
        into plan;
    exception when others then
      plan := '[]'::jsonb;
      errs := errs || jsonb_build_array(c.name || '：' || sqlerrm);
    end;
    out := out || jsonb_build_array(jsonb_build_object(
      'id', c.id, 'name', c.name, 'level', c.level,
      't_start', coalesce(cj->>'t_start', ''), 't_end', coalesce(cj->>'t_end', ''),
      'plan', plan));
  end loop;

  -- 老师的日历：上课前要买的零件（学生的没有）。算不出来也不能拖累整个日历
  if tk.is_teacher then
    begin
      buy := public._ical_buy(90);
    exception when others then
      errs := errs || jsonb_build_array('买零件：' || sqlerrm);
    end;
  end if;

  return jsonb_build_object(
    'role', case when tk.is_teacher then 'teacher' else 'student' end,
    'student', sname,
    'today', today,
    'location', coalesce((select value->>'location' from public.app_settings where key = 'ical'), ''),
    'classes', out,
    'buy', buy,
    'topics', coalesce((select jsonb_object_agg(z.level, z.t) from (select w.level, jsonb_object_agg(w.week, w.topic) t from public.course_weeks w
                          where w.level in (select x->>'level' from jsonb_array_elements(out) x) group by w.level) z), '{}'::jsonb),
    'errors', errs);
end $function$;
revoke all on function public.svc_ical_feed(text) from public, anon, authenticated;
grant execute on function public.svc_ical_feed(text) to service_role;

commit;
notify pgrst, 'reload schema';

-- 结果：每一格都要是 ✅
select case when (select count(*) from public.course_learn where level = 'L1' and btrim(skill) <> '') >= 33 then '✅' else '❌' end as "L1 技能名",
       case when to_regprocedure('public.course_skill_set(text,text,text)') is not null then '✅' else '❌' end as "可以改技能名",
       case when public.skill_topic('L1', 'W1') = (select skill from public.course_learn where level = 'L1' and week = 'W1') then '✅' else '❌' end as "宠物用技能名",
       case when to_regprocedure('public.course_links_opened(text[])') is not null then '✅' else '❌' end as "开给学生",
       case when jsonb_typeof(public._ical_buy(90)) = 'array' then '✅' else '❌' end as "买零件提醒";
