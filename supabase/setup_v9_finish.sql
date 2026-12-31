-- v251 📦 成品化：两堂做同一件、停课会自己顺延、选作品提前 14 天锁定（C6-3，2026-12-31）
-- 在 Supabase → SQL Editor 整份贴进去 → Run。可以重复跑。
--   1 课表：成品化那天停课 / 放假 → 顺延到下一堂。年底那一次排在最后一堂课之前，课往后推它就跟着推（每个班自己算）
--   2 「成品化周」设定可以选「2 堂」：两堂算同一次，学生只选一件
--   3 学生选作品：第一堂前 14 天锁定（以前 21 天）。锁定以后就算顺延也不会再打开
--   4 采购、红点：照第一堂的日期算
-- 不动：上过的课、选好的作品、交付纪录、成品化日期本身（日期在 App 里改）。

do $chk$
declare f text;
begin
  foreach f in array array['_class_plan', '_class_plan_base', '_class_off', '_take_rounds', '_take_options', '_take_round_set', 'take_rule', 'auto_class_tick', 'inv_alerts', 'inv_purchase', 'today_myt', 'week_no'] loop
    if not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = f) then raise exception '少了函数 %，先不要跑，把这一行截图给 Claude', f; end if;
  end loop;
end $chk$;

-- ========== 1. 课表 ==========
create or replace function public._class_plan_base(p_id uuid, p_to date)
returns table(d date, kind text, week text, t_start text, t_end text, note text)
language plpgsql stable security definer set search_path = public as $$
declare
  c public.classes%rowtype;
  cal jsonb; fin jsonb; n int := 0; r record; hn text; owe int := 0;   -- owe：停了几次课，12 月要补几堂
  need int; f5 boolean;
  qa date[]; ql text[]; qt boolean[]; qi int := 1; qn int;             -- 成品化排队：原本哪天、1 / 2 还是 2 / 2、是不是年底那一次
  wk date; aw date; due boolean; hit boolean; want int; cap int;
begin
  select * into c from public.classes x where x.id = p_id;
  if not found or c.first_day is null or c.t_start is null or c.t_end is null or p_to < c.first_day then return; end if;
  need := 36 - coalesce(array_length(public._class_off(p_id), 1), 0);
  select value into cal from public.app_settings where key = 'class_calendar';
  select value into fin from public.app_settings where key = 'finishing_plan';
  cal := coalesce(cal, '{}'::jsonb); fin := coalesce(fin, '{}'::jsonb);
  f5 := coalesce((cal->>'fifth_off')::boolean, true);

  with day as (
    select f::date fd, y.value->'prep'->>f pre, f::date = max(f::date) over (partition by y.key) tail
      from jsonb_each(fin) y, jsonb_array_elements_text(coalesce(y.value->'days', '[]'::jsonb)) f
     where f ~ '^\d{4}-\d{2}-\d{2}$'
       and (not (coalesce(y.value->'levels', '{}'::jsonb) ? f) or coalesce(y.value->'levels'->f, '[]'::jsonb) ? c.level)
  ), ses as (
    select pre::date a, '1 / 2'::text l, tail from day where pre ~ '^\d{4}-\d{2}-\d{2}$' and pre::date < fd
    union all
    select fd, case when pre ~ '^\d{4}-\d{2}-\d{2}$' and pre::date < fd then '2 / 2' end, tail from day
  )
  select array_agg(a order by a, l), array_agg(l order by a, l), array_agg(tail order by a, l) into qa, ql, qt
    from ses where date_trunc('week', a) >= date_trunc('week', c.first_day);
  qn := coalesce(array_length(qa, 1), 0);

  for r in
    select x.dd, x.src, x.ts, x.te from (
      select g::date dd, 'reg'::text src, c.t_start ts, c.t_end te
        from generate_series(c.first_day::timestamp, p_to::timestamp, interval '7 day') g
      union all
      select (e->>'d')::date, 'extra', coalesce(nullif(e->>'s', ''), c.t_start), coalesce(nullif(e->>'e', ''), c.t_end)
        from jsonb_array_elements(c.extra) e
       where (e->>'d') ~ '^\d{4}-\d{2}-\d{2}$' and (e->>'d')::date between c.first_day and p_to
    ) x order by x.dd, x.ts
  loop
    hn := null; note := null; hit := false;
    if r.src = 'extra' then kind := 'lesson'; note := '补课';
    elsif c.cancel ? r.dd::text then kind := 'cancel'; if extract(month from r.dd) <> 12 then owe := owe + 1; end if;
    else
      select h->>'n' into hn from jsonb_array_elements(coalesce(cal->'holidays', '[]'::jsonb)) h
       where h->>'d' = r.dd::text and coalesce((h->>'off')::boolean, true) limit 1;
      if hn is not null then kind := 'holiday'; note := hn;
      else
        -- 轮到成品化了吗？（原本就是这个星期 = 准时；更早的 = 之前停课，顺延下来的）
        wk := date_trunc('week', r.dd)::date; due := false; aw := null;
        if qi <= qn then aw := date_trunc('week', qa[qi])::date; due := aw <= wk; end if;
        if due and qt[qi] and n < need - 1 then
          -- 年底那一次：最后一堂以外的课还没上完 → 先上课，成品化往后推。12 月也排不下的话就照原本的日期做
          want := (need - 1 - n) + (select count(*) from generate_series(qi, qn) g where qt[g] and extract(year from qa[g]) = extract(year from qa[qi])) + 1;
          select count(*) into cap from generate_series(r.dd::timestamp, make_date(extract(year from r.dd)::int, 12, 31)::timestamp, interval '7 day') g
           where not (c.cancel ? g::date::text) and not (f5 and extract(day from g) >= 29)
             and not exists (select 1 from jsonb_array_elements(coalesce(cal->'holidays', '[]'::jsonb)) h where h->>'d' = g::date::text and coalesce((h->>'off')::boolean, true))
             and not exists (select 1 from jsonb_array_elements_text(coalesce(cal->'review', '[]'::jsonb) || coalesce(c.review, '[]'::jsonb)) v
                              where v ~ '^\d{4}-\d{2}-\d{2}$' and date_trunc('week', v::date) = date_trunc('week', g));
          if want <= cap then due := false; end if;
        end if;
        if coalesce((cal->>'dec_off')::boolean, true) and extract(month from r.dd) = 12 then
          if (owe > 0 or n < need or due) and r.dd - c.first_day > 180 and not (f5 and extract(day from r.dd) >= 29) then
            owe := greatest(owe - 1, 0);
            if due then hit := true;
            else note := '12月补课'; kind := case when n < need then 'lesson' else 'over' end; end if;
          else kind := 'dec'; end if;
        elsif due and aw = wk then hit := true;
        elsif exists (select 1 from jsonb_array_elements_text(coalesce(cal->'review', '[]'::jsonb) || coalesce(c.review, '[]'::jsonb)) v
                       where v ~ '^\d{4}-\d{2}-\d{2}$' and date_trunc('week', v::date) = date_trunc('week', r.dd)) then kind := 'review';
        elsif f5 and extract(day from r.dd) >= 29 then
          -- 第五周补课（setup_fifth_makeup.sql）：这个月有一堂碰到公假放假 → 第五个星期拿来上课
          if coalesce((cal->>'fifth_makeup')::boolean, false) and exists (
               select 1 from jsonb_array_elements(coalesce(cal->'holidays', '[]'::jsonb)) h
                where coalesce((h->>'off')::boolean, true)
                  and (h->>'d') ~ '^\d{4}-\d{2}-\d{2}$'
                  and date_trunc('month', (h->>'d')::date) = date_trunc('month', r.dd)
                  and extract(dow from (h->>'d')::date) = extract(dow from r.dd)
                  and (h->>'d')::date >= c.first_day
                  and (h->>'d')::date <> r.dd) then
            if due then hit := true; else kind := 'lesson'; note := '第五周补课'; end if;
          else
            kind := 'fifth';
          end if;
        elsif due then hit := true;
        else kind := 'lesson';
        end if;
      end if;
    end if;
    if hit then kind := 'fin'; note := ql[qi]; qi := qi + 1; end if;
    if kind = 'lesson' then
      n := n + 1;
      if n > need then kind := 'over'; week := null; else week := 'W' || n; end if;
    else
      week := case when n between 1 and need then 'W' || n else null end;
    end if;
    d := r.dd; t_start := r.ts; t_end := r.te;
    return next;
  end loop;
end $$;

-- ========== 2. 每个班每一次成品化真正是哪天 ==========
create or replace function public._fin_rounds(p_class uuid, p_level text)
returns table(yr text, k int, anchor date, start date, day date)
language plpgsql stable security definer set search_path = public as $$
declare c public.classes; fin jsonb; fd date[]; i int := 1; m int := 0; x record; s date; lastd date; pre text;
begin
  select value into fin from public.app_settings where key = 'finishing_plan';
  if fin is null then return; end if;
  select * into c from public.classes z where z.id = p_class;
  select max(f::date) into lastd from jsonb_each(fin) y, jsonb_array_elements_text(coalesce(y.value->'days', '[]'::jsonb)) f where f ~ '^\d{4}-\d{2}-\d{2}$';
  if c.id is not null and coalesce(c.auto, false) and c.first_day is not null and lastd is not null then
    select array_agg(p.d order by p.d) into fd from public._class_plan(c.id, make_date(extract(year from lastd)::int, 12, 31)) p where p.kind = 'fin';
    m := coalesce(array_length(fd, 1), 0);
  end if;
  for x in
    select y.key yy, f::date f0, y.value->'prep'->>f p0, row_number() over (partition by y.key order by f::date) rn
      from jsonb_each(fin) y, jsonb_array_elements_text(coalesce(y.value->'days', '[]'::jsonb)) f
     where f ~ '^\d{4}-\d{2}-\d{2}$'
       and (not (coalesce(y.value->'levels', '{}'::jsonb) ? f) or coalesce(y.value->'levels'->f, '[]'::jsonb) ? coalesce(c.level, p_level))
     order by 2
  loop
    yr := x.yy; k := x.rn; anchor := x.f0; start := null;
    pre := case when x.p0 ~ '^\d{4}-\d{2}-\d{2}$' and x.p0::date < x.f0 then x.p0 end;
    foreach s in array (case when pre is null then array[x.f0] else array[pre::date, x.f0] end) loop
      day := s;
      if c.first_day is null or date_trunc('week', s) >= date_trunc('week', c.first_day) then   -- 这个班开课以前的，不用对
        while i <= m and fd[i] < date_trunc('week', s)::date loop i := i + 1; end loop;
        if i <= m then day := fd[i]; i := i + 1; end if;
      end if;
      start := coalesce(start, day);
    end loop;
    return next;
  end loop;
end $$;
revoke all on function public._fin_rounds(uuid, text) from public, anon, authenticated;

-- ========== 3. 锁定：第一堂前 14 天；锁定了就记下来，之后顺延也不再打开 ==========
create table if not exists public.take_lock (
  class_id uuid not null references public.classes(id) on delete cascade,
  day date not null,                                   -- 成品化周设定的那个日期
  locked_on date not null,
  at timestamptz not null default now(),
  primary key (class_id, day)
);
alter table public.take_lock enable row level security;
revoke all on public.take_lock from anon, authenticated;
drop policy if exists teacher_read on public.take_lock;
create policy teacher_read on public.take_lock for select to authenticated using (public.is_teacher());
grant select on public.take_lock to authenticated;

create or replace function public._fin_lock_mark()
returns int language plpgsql security definer set search_path = public as $$
declare c record; k int; n int := 0; today date := public.today_myt();
begin
  for c in select x.id, x.level from public.classes x where x.auto and not x.archived and not x.demo and x.first_day is not null loop
    -- 没有快到锁定日的就不用算
    if not exists (select 1 from public.app_settings s, jsonb_each(s.value) y, jsonb_array_elements_text(coalesce(y.value->'days', '[]'::jsonb)) f
                    where s.key = 'finishing_plan' and f ~ '^\d{4}-\d{2}-\d{2}$' and f::date - 60 <= today and f::date + 60 >= today
                      and not exists (select 1 from public.take_lock l where l.class_id = c.id and l.day = f::date)) then continue; end if;
    insert into public.take_lock (class_id, day, locked_on)
    select c.id, r.anchor, r.start - 14 from public._fin_rounds(c.id, c.level) r where r.start - 14 <= today and r.day >= today
    on conflict do nothing;
    get diagnostics k = row_count; n := n + k;
  end loop;
  return n;
end $$;
revoke all on function public._fin_lock_mark() from public, anon, authenticated;

create or replace function public._take_rounds(p_student uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  st public.students; c public.classes; yy text; today date := public.today_myt(); q record;
  out jsonb := '[]'; n int := 0; lk date; prevlk date := null; mx int; rec public.takehome; dv boolean; state text; skip boolean; opts jsonb;
begin
  select * into st from public.students where id = p_student;
  select * into c from public.classes where id = st.class_id;
  select z.yr into yy from (select r.yr, max(r.day) last_d from public._fin_rounds(c.id, st.level) r group by r.yr) z where z.last_d >= today order by z.yr limit 1;
  if yy is null then return jsonb_build_object('year', null, 'rounds', '[]'::jsonb); end if;
  for q in select r.k, r.anchor, r.start, r.day from public._fin_rounds(c.id, st.level) r where r.yr = yy order by r.k loop
    lk := least(q.start - 14, (select l.locked_on from public.take_lock l where l.class_id = c.id and l.day = q.anchor));
    mx := null;
    if c.id is not null and coalesce(c.auto, false) and c.first_day is not null then
      select max(public.week_no(p.week)) into mx from public._class_plan(c.id, q.start - 1) p where p.kind = 'lesson' and p.week is not null;
    end if;
    if c.id is not null and c.week is not null and (mx is null or q.start > today) then mx := greatest(coalesce(mx, 0), public.week_no(c.week)); end if;
    opts := public._take_options(st.id, q.start);
    select * into rec from public.takehome t where t.student_id = st.id and t.year = yy and t.round = q.k and not t.extra and t.choice in ('now', 'picked') limit 1;
    dv := rec.id is not null and exists (select 1 from public.inv_deliv d where d.takehome_id = rec.id and d.status = 'done');
    skip := rec.id is null and jsonb_array_length(opts) = 0;   -- 这一次之前没有可以选的（只有赠送作品）
    if skip then
      state := 'gift';
    else
      n := n + 1;
      state := case when dv then 'done'
                    when today >= lk then 'locked'
                    when prevlk is null or today >= prevlk then 'open'
                    else 'wait' end;
    end if;
    out := out || jsonb_build_object('k', q.k, 'n', case when skip then null else n end, 'skip', skip, 'day', q.day, 'start', q.start, 'lock', lk,
             'opens', case when skip then null else prevlk end, 'state', state, 'max_week', coalesce(mx, 0), 'options', opts,
             'extras', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'level', t.level, 'week', t.week, 'project', t.project, 'fee', t.fee, 'paid', t.paid,
                         'delivered', exists (select 1 from public.inv_deliv d where d.takehome_id = t.id and d.status = 'done')) order by t.created_at)
                         from public.takehome t where t.student_id = st.id and t.year = yy and t.round = q.k and t.extra and t.choice in ('now', 'picked')), '[]'::jsonb),
             'pick', case when rec.id is null then null else jsonb_build_object('id', rec.id, 'level', rec.level, 'week', rec.week, 'project', rec.project, 'delivered', dv, 'fee', rec.fee) end);
    if not skip then prevlk := lk; end if;
  end loop;
  return jsonb_build_object('year', yy, 'rounds', out);
end $$;
revoke all on function public._take_rounds(uuid) from public, anon, authenticated;

create or replace function public.take_rule(p_level text)
returns jsonb language sql stable as $$
  select '{"mode":"year","free":3,"rule":"一年三件免费：3、7、11 月的成品化日，从之前的作品挑带回家，第四件起自费。作品做完先拍照、存程序、拆掉，不当场带回家。","rule_en":"3 free take-home projects a year: on the finishing days in March, July and November, pick from your earlier projects. The 4th one onwards costs extra. Projects are not taken home right after they are made."}'::jsonb;
$$;

do $sw$
declare a text; b text; f text;
begin
  -- 锁定后要改的提示
  foreach f in array array['_take_round_set', '_take_round_extra'] loop
    select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = f;
    if position('前 3 个星期' in coalesce(a, '')) > 0 then execute replace(replace(a, '成品化前 3 个星期', '成品化前 14 天'), '前 3 个星期', '前 14 天'); end if;
  end loop;
  -- 自动开课那支每分钟会跑：顺便记下锁定（出错也不影响开课）
  select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = 'auto_class_tick';
  if position('_fin_lock_mark' in a) = 0 then
    b := replace(a, 'perform public._plan_freeze();', E'perform public._plan_freeze();\n  begin perform public._fin_lock_mark(); exception when others then null; end;');
    if b = a then raise exception 'auto_class_tick 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
  -- 采购、红点：两堂的看第一堂
  select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = 'inv_alerts';
  if position('''prep''' in a) = 0 then
    b := regexp_replace(a, 'select \(jsonb_array_elements_text\(v->''days''\)\)::date d\s+from public\.app_settings s, jsonb_each\(s\.value\) j\(k, v\) where s\.key = ''finishing_plan''',
      'select coalesce((j.v->''prep''->>e.x)::date, e.x::date) d from public.app_settings s, jsonb_each(s.value) j(k, v), jsonb_array_elements_text(j.v->''days'') e(x) where s.key = ''finishing_plan''');
    if b = a then raise exception 'inv_alerts 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
  select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = 'inv_purchase';
  if position('''prep''' in a) = 0 then
    b := replace(a, 'select (jsonb_array_elements_text(v->''days''))::date d from jsonb_each(coalesce(fp, ''{}'')) j(k, v)',
      'select coalesce((j.v->''prep''->>e.x)::date, e.x::date) d from jsonb_each(coalesce(fp, ''{}'')) j(k, v), jsonb_array_elements_text(j.v->''days'') e(x)');
    if b = a then raise exception 'inv_purchase 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
end $sw$;

-- ========== 结果 ==========
select x.n as "项目", x.r as "结果" from (
  select 1 o, '停课会顺延、两堂同一次' n, case when position('qa[qi]' in pg_get_functiondef('public._class_plan_base(uuid, date)'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end r
  union all select 2, '提前 14 天锁定', case when position('q.start - 14' in pg_get_functiondef('public._take_rounds(uuid)'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end
  union all select 3, '锁定了不会再打开', case when position('_fin_lock_mark' in pg_get_functiondef('public.auto_class_tick()'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end
  union all select 4, '采购看第一堂', case when position('''prep''' in pg_get_functiondef('public.inv_purchase(integer)'::regprocedure)) > 0 and position('''prep''' in pg_get_functiondef('public.inv_alerts()'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end
  union all select 10 + row_number() over (order by c.name, r.anchor), c.name || ' 第 ' || r.k || ' 次',
         case when r.start <> r.day then to_char(r.start, 'MM/DD') || ' ＋ ' else '' end || to_char(r.day, 'MM/DD') || '，' || to_char(r.start - 14, 'MM/DD') || ' 起锁定'
    from public.classes c, public._fin_rounds(c.id, c.level) r where not c.archived and not c.demo and c.first_day is not null and r.day >= public.today_myt()) x
 order by o;
