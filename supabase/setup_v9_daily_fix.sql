-- v248 📝 每日三题、当堂问答：只出「这一班真的上过的课」（C5-3 的 R1、R2、R10，决定 D1）
--   1 只上了 W1 时，每天照样有 3 题（以前第 3～5 天没有题，连续天数会断）
--   2 第一堂课还没开始：不出题，告诉学生「第一堂课开始后」
--   3 跳过的课、还没上的课，不会出现在每日三题、当堂问答的「上一课」、补做
--   4 错题还没到复习日：先出别的题，真的没有别的才用它，而且不算提早复习完
-- 只换函数，不动学生的成绩、宠物、能量。可以重复跑。不是预期的版本就停，什么都不改。

do $chk$
declare f text;
begin
  if exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = '_daily_set_ok') then
    raise exception '已经跑过 setup_v9_promote_fix.sql（里面包含这一份），不用再跑';
  end if;
  foreach f in array array['daily_get', 'daily_submit', 'daily_status', 'daily_view', 'daily_q', 'quiz_build', 'quiz_week_qs', 'quiz_open_internal', 'quiz_me', 'quiz_past', 'quiz_session_view', '_class_off', 'quiz_me_student', 'skill_hit'] loop
    if not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = f) then
      raise exception '少了函数 %，先不要跑这份，把这一行截图给 Claude', f;
    end if;
  end loop;
end $chk$;

-- ---------- 这一班真的上过（或正在上）的课：老师开过课才算，停用、跳过的不算 ----------
create or replace function public._class_taught(p_class uuid)
returns table (week text, d date) language sql stable security definer set search_path = public as $$
  select k.key, k.value::date
    from public.classes c, jsonb_each_text(coalesce(c.sessions, '{}'::jsonb)) k
   where c.id = p_class
     and k.key ~ '^W([1-9]|[12][0-9]|3[0-6])$'
     and case when k.value ~ '^\d{4}-\d{2}-\d{2}$' then k.value::date <= public.today_myt() else false end
     and not (k.key = any (public._class_off(p_class)));
$$;
revoke all on function public._class_taught(uuid) from public, anon, authenticated;

-- 当堂问答：这一课 5 题 + 这一班上一次真的上过的那一课 5 题
create or replace function public.quiz_build_for(p_class uuid, p_week text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare lv text; pw text; d0 date; out jsonb;
begin
  select level into lv from public.classes where id = p_class;
  select t.d into d0 from public._class_taught(p_class) t where t.week = p_week;
  select t.week into pw from public._class_taught(p_class) t
   where t.week <> p_week and (d0 is null or t.d < d0)
   order by t.d desc, public.week_no(t.week) desc limit 1;
  select coalesce(jsonb_agg(x.q || jsonb_build_object('id', lv || '|' || w.wk || '|' || (x.i - 1),
                                                      'src', case when w.ord = 1 and x.i > 5 then '上一级复习' else w.src end, 'week', w.wk)
                            order by w.ord, x.i), '[]'::jsonb)
    into out
    from (values (1, '本周', p_week), (2, '上周', pw)) w(ord, src, wk)
   cross join lateral jsonb_array_elements(public.quiz_week_qs(lv, w.wk)) with ordinality x(q, i)
   where w.wk is not null
     and (x.i <= 5 or (w.ord = 1 and public.week_no(p_week) = 1 and x.i <= 10));
  return out;
end $$;
revoke all on function public.quiz_build_for(uuid, text) from public, anon, authenticated;

-- 开问答、补做、老师预览：改用上面那个（其他地方一个字都不动）
do $sw$
declare a text; b text; t text[];
begin
  foreach t slice 1 in array array[
      ['quiz_open_internal', 'public.quiz_build(c.level, p_week)', 'public.quiz_build_for(c.id, p_week)'],
      ['quiz_me',            'public.quiz_build(c.level, p_mk)',   'public.quiz_build_for(c.id, p_mk)'],
      ['quiz_session_view',  'public.quiz_build(c.level, p_week)', 'public.quiz_build_for(c.id, p_week)']] loop
    select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = t[1];
    if position(t[3] in a) > 0 then continue; end if;   -- 已经换过
    if (length(a) - length(replace(a, t[2], ''))) <> length(t[2]) then raise exception '% 跟预期不一样，先不要跑，把这一行截图给 Claude', t[1]; end if;
    b := replace(a, t[2], t[3]);
    execute b;
  end loop;
end $sw$;

-- 补做列表：只列上过的课（现在这一课不列）
create or replace function public.quiz_past()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  st public.students := public.quiz_me_student();
  c public.classes;
begin
  if st.id is null then return '[]'::jsonb; end if;
  select * into c from public.classes where id = st.class_id;
  if c.id is null then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('week', t.week, 'done', best.score is not null, 'score', best.score, 'total', best.total) order by public.week_no(t.week))
    from public._class_taught(c.id) t
    left join lateral (
      select r.score, r.total from public.quiz_results r join public.quiz_sessions s on s.id = r.session_id
       where r.student_id = st.id and s.class_id = c.id and s.week = t.week and (not s.makeup or s.student_id = st.id)
       order by r.score desc, r.at desc limit 1) best on true
    where t.week <> coalesce(c.week, 'W1')
      and jsonb_array_length(public.quiz_week_qs(c.level, t.week)) > 0), '[]'::jsonb);
end $$;

-- ---------- 每日三题 ----------
create or replace function public.daily_get()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  st public.students := public.quiz_me_student();
  c public.classes;
  d date := public.today_myt();
  picks jsonb := '[]'::jsonb;
  tw text[];
  r record;
  n0 int;
  q1 jsonb;
begin
  if st.id is null then return jsonb_build_object('ok', false, 'error', '要先登入（名字 + PIN）。'); end if;
  if exists (select 1 from public.daily_sets where student_id = st.id and day = d) then return public.daily_view(st.id, d); end if;
  select * into c from public.classes where id = st.class_id;
  if c.id is null then return jsonb_build_object('ok', false, 'error', '找不到你的班。'); end if;
  select coalesce(array_agg(week), '{}') into tw from public._class_taught(c.id);
  if cardinality(tw) = 0 then return jsonb_build_object('ok', false, 'wait', true, 'error', '第一堂课开始后，就可以来复习了。'); end if;

  -- 出题顺序：① 宠物快忘了／忘了的技能 ② 到期要再考的错题 ③ 上过、宠物还没学会的课 ④ 补满：最近 5 天没出过的
  --           ⑤ 还不够（刚开学题目少）：最久没出现的 ⑥ 真的没有别的：还没到复习日的错题
  for r in select k.week from public.pet_skills k
            where k.student_id = st.id and k.level = c.level and k.due <= d and k.week = any (tw)
            order by k.due, public.week_no(k.week) limit 3 loop
    select public.daily_q(c0.qid, '技能') into q1 from (
        select c.level || '|' || r.week || '|' || (y.i - 1) as qid, rv.qid is null as pri, md5(st.id::text || d::text || y.i) as tie
          from jsonb_array_elements(public.quiz_week_qs(c.level, r.week)) with ordinality y(q, i)
          left join public.daily_review rv on rv.student_id = st.id and rv.qid = c.level || '|' || r.week || '|' || (y.i - 1)
         where rv.qid is null or rv.due <= d) c0
     where not exists (select 1 from public.daily_sets s, jsonb_array_elements(s.qs) sq
                        where s.student_id = st.id and s.day > d - 5 and sq->>'id' = c0.qid)
     order by c0.pri, c0.tie limit 1;
    if q1 is not null then picks := picks || jsonb_build_array(q1); end if;
    q1 := null;
  end loop;

  if jsonb_array_length(picks) < 3 then
    for r in select rv.qid from public.daily_review rv
              where rv.student_id = st.id and rv.due <= d and split_part(rv.qid, '|', 1) = c.level and split_part(rv.qid, '|', 2) = any (tw)
                and not exists (select 1 from jsonb_array_elements(picks) p where p->>'id' = rv.qid)
              order by rv.due, rv.qid limit 3 - jsonb_array_length(picks) loop
      if public.daily_q(r.qid, '复习') is not null then picks := picks || jsonb_build_array(public.daily_q(r.qid, '复习')); end if;
    end loop;
  end if;

  if jsonb_array_length(picks) < 3 then
    for r in
      select qid from (
        select distinct on (w) c.level || '|' || w || '|' || (i - 1) as qid, w
          from unnest(tw) w
          cross join lateral jsonb_array_elements(public.quiz_week_qs(c.level, w)) with ordinality x(q, i)
         where not exists (select 1 from public.pet_skills k where k.student_id = st.id and k.level = c.level and k.week = w)
           and not exists (select 1 from jsonb_array_elements(picks) p where split_part(p->>'id', '|', 2) = w)
           and not exists (select 1 from public.daily_review rv where rv.student_id = st.id and rv.qid = c.level || '|' || w || '|' || (i - 1) and rv.due > d)
         order by w, exists (select 1 from public.daily_sets s, jsonb_array_elements(s.qs) sq
                              where s.student_id = st.id and s.day > d - 5 and sq->>'id' = c.level || '|' || w || '|' || (i - 1)),
                  md5(st.id::text || d::text || w || '-' || i)) u
       order by md5(st.id::text || d::text || u.w)
       limit 3 - jsonb_array_length(picks)
    loop
      picks := picks || jsonb_build_array(public.daily_q(r.qid, '新技能'));
    end loop;
  end if;

  while jsonb_array_length(picks) < 3 loop
    n0 := jsonb_array_length(picks);
    for r in
      select a.qid from (
        select c.level || '|' || w || '|' || (i - 1) as qid, w,
               (select max(s.day) from public.daily_sets s, jsonb_array_elements(s.qs) sq
                 where s.student_id = st.id and sq->>'id' = c.level || '|' || w || '|' || (i - 1)) as last,
               exists (select 1 from public.daily_review rv where rv.student_id = st.id and rv.qid = c.level || '|' || w || '|' || (i - 1) and rv.due > d) as early,
               md5(st.id::text || d::text || w || '-' || i) as tie
          from unnest(tw) w
          cross join lateral jsonb_array_elements(public.quiz_week_qs(c.level, w)) with ordinality x(q, i)) a
       where not exists (select 1 from jsonb_array_elements(picks) p where p->>'id' = a.qid)
       order by a.early,                                             -- ⑥ 还没到复习日的错题：最后才用
                coalesce(a.last > d - 5, false),                     -- ④ 先挑最近 5 天没出过的
                case when a.last > d - 5 then a.last end nulls first, -- ⑤ 不够：最久没出现的
                exists (select 1 from jsonb_array_elements(picks) p where split_part(p->>'id', '|', 2) = a.w),   -- 尽量不同课
                a.tie
       limit 1
    loop
      picks := picks || jsonb_build_array(public.daily_q(r.qid, '每日'));
    end loop;
    exit when jsonb_array_length(picks) = n0;   -- 真的只有这么多题
  end loop;
  if jsonb_array_length(picks) = 0 then return jsonb_build_object('ok', false, 'error', '这一课的题目还没准备好，请告诉老师。'); end if;
  insert into public.daily_sets (student_id, day, qs) values (st.id, d, picks) on conflict do nothing;
  return public.daily_view(st.id, d);
end $$;

-- 交卷：还没到复习日就答对的错题，复习日不变；只有 1 题的日子，答对那 1 题宠物也会起床
do $sw$
declare a text; b text;
begin
  select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = 'daily_submit';
  if position('v248' in a) > 0 then return; end if;
  b := replace(a, 'elsif rv.student_id is not null then', 'elsif rv.student_id is not null and rv.due <= d then   -- v248 没到期的不动');
  b := replace(b, 'if ok >= 2 then perform', 'if ok >= least(2, n) then perform');
  if position('v248' in b) = 0 or position('least(2, n)' in b) = 0 then raise exception 'daily_submit 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
  execute b;
end $sw$;

-- 今日页那一行：wait = 第一堂课还没开始；「几题复习」只算现在做得到的
create or replace function public.daily_status()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare st public.students := public.quiz_me_student(); lv text; tw text[];
begin
  if st.id is null then return jsonb_build_object('ok', false); end if;
  select level into lv from public.classes where id = st.class_id;
  select coalesce(array_agg(week), '{}') into tw from public._class_taught(st.class_id);
  return jsonb_build_object('ok', true,
    'wait', cardinality(tw) = 0 and not exists (select 1 from public.daily_sets where student_id = st.id and day = public.today_myt()),
    'done', exists (select 1 from public.daily_sets where student_id = st.id and day = public.today_myt() and done_at is not null),
    'streak', public.daily_streak(st.id),
    'due', (select count(*) from public.daily_review where student_id = st.id and due <= public.today_myt()
              and split_part(qid, '|', 1) = lv and split_part(qid, '|', 2) = any (tw)));
end $$;

select x.n as "项目", case when position(x.k in pg_get_functiondef(('public.' || x.f)::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end as "结果"
  from (values ('每日三题：每天都有题', 'daily_get()', '_class_taught'), ('每日三题：交卷', 'daily_submit(text[])', 'v248'), ('每日三题：今日页', 'daily_status()', 'wait'),
               ('当堂问答：上一课', 'quiz_open_internal(uuid,text)', 'quiz_build_for'), ('补做：只列上过的', 'quiz_past()', '_class_taught'), ('老师预览', 'quiz_session_view(uuid,text)', 'quiz_build_for')) x(n, f, k);
