-- v249 📈 升 Level 之后，旧的归旧的、新的归新的（C5-3 第二批：R3、R4、R5、R7、R8、R11，决定 D2、D6）
--   1 当堂问答：L1 W1 领过奖励，升 L2 或正式重读，W1 可以再领一次；普通换班、补做不能再领
--   2 单独开给他的挑战程序：只在那个 Level 有效
--   3 每日三题：升班当天还没交的旧题换成新的；旧页面交上来会叫他重新打开
--   4 宠物技能：以前 Level 学会的永远留着（已收藏），不再催他复习，发明也不会因为这样坏掉
--   5 复习挑战：升班后不会再打开以前 Level 的题；题目都复习过就不出现
--   6 接线、侦探：两台同时交只发一次奖励
-- 先跑过 setup_v9_daily_fix.sql。可以重复跑。不是预期的版本就停，什么都不改。不会清掉成绩、能量，也不会补发。
-- 跑了这份以后，不要再跑 setup_v9_daily_fix.sql。

do $chk$
declare f text;
begin
  if not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = '_class_taught') then
    raise exception '要先跑 setup_v9_daily_fix.sql，再跑这一份';
  end if;
  if to_regprocedure('public.skill_title(text, text)') is null then
    raise exception '要先跑 setup_v9_skill_names.sql（宠物技能名字），再跑这一份';
  end if;
  foreach f in array array['quiz_record_internal', 'course_release_student_set', 'my_course_links', 'daily_get', 'daily_submit', 'daily_view', 'daily_status', 'pet_skill_summary', 'inv_skill_internal',
                           'rev_list', '_rev_pick', '_rev_cur', '_rev_state', 'rev_wire_check', 'rev_det_line', 'rev_det_fix', 'rev_det_hint', '_rev_wire_view', '_rev_det_view', 'chal_pay', 'chal_run_new', 'chal_run_get', 'wire_check', 'student_promote'] loop
    if not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = f) then
      raise exception '少了函数 %，先不要跑这份，把这一行截图给 Claude', f;
    end if;
  end loop;
end $chk$;

-- ========== 1. 当堂问答的首次奖励：学生 + Level + 第几轮 + W ==========
-- 「第几轮」= 他升级／重读过几次（student_levels 每次多一笔）。换班不会多一笔，所以换班不能再领。
alter table public.quiz_paid add column if not exists level text not null default '';
alter table public.quiz_paid add column if not exists round int not null default 0;

create or replace function public._quiz_round(p_student uuid, s public.quiz_sessions)
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from public.student_levels l
   where l.student_id = p_student
     and (l.created_at <= s.opened_at
          -- 升班那天，新班的问答比他升班早开：照样算新的一轮（自己补做的看几时开）
          or (not s.makeup and exists (select 1 from public.students st where st.id = p_student and st.class_id = s.class_id and st.level = s.level)));
$$;
revoke all on function public._quiz_round(uuid, public.quiz_sessions) from public, anon, authenticated;

-- 旧账：照当时那场问答写上 Level 和轮次；找不到场次、又从来没升过班的，就是现在这个 Level 第一轮
do $bf$
declare q record; s public.quiz_sessions; n int;
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.quiz_paid'::regclass and contype = 'p' and pg_get_constraintdef(oid) = 'PRIMARY KEY (student_id, level, round, week)') then
    alter table public.quiz_paid drop constraint quiz_paid_pkey;
    alter table public.quiz_paid add constraint quiz_paid_pkey primary key (student_id, level, round, week);
  end if;
  for q in select student_id, week from public.quiz_paid where level = '' loop
    select z.* into s from public.quiz_results r join public.quiz_sessions z on z.id = r.session_id
     where r.student_id = q.student_id and z.week = q.week and not r.practice order by r.at limit 1;
    if s.id is not null then
      select count(*) into n from public.student_levels l where l.student_id = q.student_id and l.created_at <= s.opened_at;
      update public.quiz_paid p set level = s.level, round = n where p.student_id = q.student_id and p.week = q.week and p.level = ''
         and not exists (select 1 from public.quiz_paid z where z.student_id = q.student_id and z.week = q.week and z.level = s.level and z.round = n);
    elsif not exists (select 1 from public.student_levels l where l.student_id = q.student_id) then
      update public.quiz_paid p set level = st.level from public.students st where st.id = q.student_id and p.student_id = q.student_id and p.week = q.week and p.level = ''
         and not exists (select 1 from public.quiz_paid z where z.student_id = q.student_id and z.week = q.week and z.level = st.level and z.round = p.round);
    end if;
  end loop;
end $bf$;

create or replace function public.quiz_record_internal(p_sess uuid, p_student uuid, p_answers text[], p_battle boolean)
returns public.quiz_results language plpgsql security definer set search_path = public as $$
declare
  s public.quiz_sessions;
  st public.students;
  r public.quiz_results;
  mk boolean[];
  sc int;
  n int;
  prac boolean;
  b int;
  x int;
  rd int;
begin
  perform pg_advisory_xact_lock(hashtext('quiz_record'), hashtext(p_student::text));   -- 同一个学生排队，两台同时交只算一次
  select * into s from public.quiz_sessions where id = p_sess;
  select * into st from public.students where id = p_student;
  select * into r from public.quiz_results where session_id = p_sess and student_id = p_student;
  if r.id is not null then return r; end if;
  n := jsonb_array_length(s.qs);
  select coalesce(array_agg(public.quiz_is_right(q, p_answers[i]) order by i), '{}') into mk
    from jsonb_array_elements(s.qs) with ordinality t(q, i);
  sc := (select count(*) from unnest(mk) m where m);
  -- 先抢「首次」的资格，抢到才算奖励
  rd := public._quiz_round(p_student, s);
  insert into public.quiz_paid (student_id, week, level, round)
  select p_student, s.week, s.level, rd
   where not exists (select 1 from public.quiz_paid q where q.student_id = p_student and q.week = s.week and q.round = rd and q.level = '')   -- 还原旧备份：没写 Level 的也算领过
  on conflict do nothing;
  prac := not found;
  b := case when prac then 0 else sc * 3 end;
  x := case when not prac and n > 0 and sc = n then 1 else 0 end;
  insert into public.quiz_results (session_id, student_id, name, answers, marks, score, total, bones, xp, practice, battle)
  values (p_sess, p_student, st.name, (select coalesce(array_agg(coalesce(p_answers[i], '') order by i), '{}') from generate_series(1, n) i),
          mk, sc, n, b, x, prac, p_battle)
  returning * into r;
  if not prac and (b > 0 or x > 0) then
    perform public.pet_give_internal(p_student, null,
      '📝 ' || s.week || case when p_battle then ' Boss 战' else ' 当堂问答' end || '答对 ' || sc || '/' || n || '，+' || b || ' ⚡'
      || case when x > 0 then '，全对 +1 经验！' else '' end, b, x, 0, null, false);
  end if;
  -- V9：每一周的题，答对一半以上 = 宠物学会 / 复习那一周的技能
  perform public.skill_hit(p_student, s.level, wk.week, wk.ok)
     from (select qq->>'week' as week, (count(*) filter (where mk[ii::int])) * 2 >= count(*) as ok
             from jsonb_array_elements(s.qs) with ordinality t(qq, ii)
            where qq ? 'week' group by qq->>'week') wk;
  return r;
end $$;

-- ========== 2. 单独开给一个学生的挑战程序：分 Level ==========
alter table public.course_release_student add column if not exists level text not null default '';
do $bf$
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.course_release_student'::regclass and contype = 'p' and pg_get_constraintdef(oid) = 'PRIMARY KEY (student_id, level, week, what)') then
    alter table public.course_release_student drop constraint course_release_student_pkey;
    alter table public.course_release_student add constraint course_release_student_pkey primary key (student_id, level, week, what);
  end if;
  -- 从来没升过班的：就是现在这个 Level。升过班的留空白 = 不生效，老师要再按一次
  update public.course_release_student x set level = s.level from public.students s
   where s.id = x.student_id and x.level = '' and not exists (select 1 from public.student_levels l where l.student_id = x.student_id)
     and not exists (select 1 from public.course_release_student z where z.student_id = x.student_id and z.week = x.week and z.what = x.what and z.level = s.level);
end $bf$;

create or replace function public.course_release_student_set(p_student uuid, p_week text, p_what text, p_on boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare lv text;
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  select level into lv from public.students where id = p_student;
  if lv is null then return jsonb_build_object('ok', false, 'error', '找不到这个学生'); end if;
  delete from public.course_release_student where student_id = p_student and week = p_week and what = p_what and level in (lv, '');
  if p_on then
    insert into public.course_release_student(student_id, level, week, what) values (p_student, lv, p_week, p_what) on conflict do nothing;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ========== 3. 每日三题：卷子有版本，换了 Level／班就换题 ==========
alter table public.daily_sets add column if not exists ver int not null default 0;

create or replace function public._daily_set_ok(ds public.daily_sets, lv text, tw text[])
returns boolean language sql immutable as $$
  select ds.done_at is not null
      or (lv is not null and not exists (select 1 from jsonb_array_elements(ds.qs) q
            where split_part(q->>'id', '|', 1) <> lv or not (split_part(q->>'id', '|', 2) = any (tw))));
$$;
revoke all on function public._daily_set_ok(public.daily_sets, text, text[]) from public, anon, authenticated;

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
  ds public.daily_sets;
begin
  if st.id is null then return jsonb_build_object('ok', false, 'error', '要先登入（名字 + PIN）。'); end if;
  select * into ds from public.daily_sets where student_id = st.id and day = d for update;
  if ds.done_at is not null then return public.daily_view(st.id, d); end if;   -- 今天做完了：保留，不再出第二份
  select * into c from public.classes where id = st.class_id;
  if c.id is null then return jsonb_build_object('ok', false, 'error', '找不到你的班。'); end if;
  select coalesce(array_agg(week), '{}') into tw from public._class_taught(c.id);
  if ds.student_id is not null and public._daily_set_ok(ds, c.level, tw) then return public.daily_view(st.id, d); end if;   -- 还没交，而且还是这一班的题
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
  -- 换了 Level／班，还没交的旧卷换成新的（ver 加 1，旧页面交不上来）
  insert into public.daily_sets (student_id, day, qs, ver) values (st.id, d, picks, coalesce(ds.ver + 1, 0))
  on conflict (student_id, day) do update set qs = excluded.qs, ver = excluded.ver
    where public.daily_sets.done_at is null and public.daily_sets.ver < excluded.ver;
  return public.daily_view(st.id, d);
end $$;

create or replace function public.daily_submit(p_answers text[], p_ver int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  st public.students := public.quiz_me_student();
  d date := public.today_myt();
  ds public.daily_sets;
  lv text; tw text[];
  ans text[];
  n int; ok int := 0; i int; q jsonb; isok boolean; rv public.daily_review;
  v_bones int; v_xp int; sk jsonb;
begin
  if st.id is null then return jsonb_build_object('ok', false, 'error', '要先登入（名字 + PIN）。'); end if;
  select * into ds from public.daily_sets where student_id = st.id and day = d for update;
  if ds.student_id is null then return jsonb_build_object('ok', false, 'stale', true, 'error', '今天的题目还没拿，重新整理一下。'); end if;
  if ds.done_at is not null then return public.daily_view(st.id, d); end if;
  select level into lv from public.classes where id = st.class_id;
  select coalesce(array_agg(week), '{}') into tw from public._class_taught(st.class_id);
  if (p_ver is null and ds.ver > 0) or p_ver <> ds.ver or not public._daily_set_ok(ds, lv, tw) then
    return jsonb_build_object('ok', false, 'stale', true, 'error', '题目换新的了，请看新的题目。');   -- 旧页面的答案不能拿来改新的卷
  end if;
  n := jsonb_array_length(ds.qs);
  select coalesce(array_agg(left(btrim(coalesce(p_answers[k], '')), 120) order by k), '{}') into ans from generate_series(1, n) k;
  for i in 1..n loop
    q := ds.qs -> (i - 1);
    isok := public.quiz_is_right(q, ans[i]);
    if isok then ok := ok + 1; end if;
    select * into rv from public.daily_review where student_id = st.id and qid = q->>'id';
    if not isok then
      insert into public.daily_review (student_id, qid, due, box) values (st.id, q->>'id', d + 2, 0)
      on conflict (student_id, qid) do update set due = d + 2, box = 0;
    elsif rv.student_id is not null and rv.due <= d then   -- v248 没到期的不动
      if rv.box >= 1 then delete from public.daily_review where student_id = st.id and qid = rv.qid;
      else update public.daily_review set box = rv.box + 1, due = d + 7 where student_id = st.id and qid = rv.qid; end if;
    end if;
  end loop;
  v_bones := ok * 3; v_xp := case when ok = n then 1 else 0 end;
  -- V9：同一周的题答对一半以上 = 宠物学会 / 复习那周的技能；结果存起来给画面显示宠物的反应
  select coalesce(jsonb_agg(jsonb_build_object('week', wk.week, 'topic', public.skill_topic(wk.level, wk.week),
                                               'res', public.skill_hit(st.id, wk.level, wk.week, wk.good)) order by wk.week), '[]'::jsonb)
    into sk
    from (select split_part(qq->>'id', '|', 1) as level, split_part(qq->>'id', '|', 2) as week,
                 (count(*) filter (where public.quiz_is_right(qq, ans[ii::int]))) * 2 >= count(*) as good
            from jsonb_array_elements(ds.qs) with ordinality t(qq, ii) group by 1, 2) wk;
  update public.daily_sets set answers = ans, score = ok, bones = v_bones, xp = v_xp, done_at = now(), skills = sk where student_id = st.id and day = d;
  if v_bones > 0 or v_xp > 0 then
    perform public.pet_give_internal(st.id, null, '📝 每日 3 题答对 ' || ok || ' 题', v_bones, v_xp, 0, null, false);
  end if;
  if ok >= least(2, n) then perform public.pet_discharge_internal(st.id, null, '📝 每日 3 题答对 ' || ok || ' 题'); end if;   -- 住院的宠物接回家
  return public.daily_view(st.id, d);
end $$;
revoke all on function public.daily_submit(text[], int) from public, anon;
grant execute on function public.daily_submit(text[], int) to authenticated;

-- 还没更新的旧页面用的是这一个（v248 的写法，least(2, n) 在上面）
create or replace function public.daily_submit(p_answers text[])
returns jsonb language sql security definer set search_path = public as $$ select public.daily_submit(p_answers, null::int); $$;

create or replace function public.daily_status()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare st public.students := public.quiz_me_student(); lv text; tw text[]; ds public.daily_sets;
begin
  if st.id is null then return jsonb_build_object('ok', false); end if;
  select level into lv from public.classes where id = st.class_id;
  select coalesce(array_agg(week), '{}') into tw from public._class_taught(st.class_id);
  select * into ds from public.daily_sets where student_id = st.id and day = public.today_myt();
  return jsonb_build_object('ok', true,
    'wait', cardinality(tw) = 0 and ds.done_at is null,
    'done', ds.done_at is not null,
    'streak', public.daily_streak(st.id),
    'due', (select count(*) from public.daily_review where student_id = st.id and due <= public.today_myt()
              and split_part(qid, '|', 1) = lv and split_part(qid, '|', 2) = any (tw)));
end $$;

-- ========== 4. 宠物技能：以前 Level 学会的 = 已收藏，不催复习 ==========
create or replace function public.pet_skill_summary(p_student uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select case when p_student is null then null else (
    select jsonb_build_object('learned', count(*),
             'ok',   count(*) filter (where not x.kept and x.stt = 'ok'),
             'soon', count(*) filter (where not x.kept and x.stt = 'soon'),
             'gone', count(*) filter (where not x.kept and x.stt = 'gone'),
             'kept', count(*) filter (where x.kept),
             'thresholds', '[0,3,8,16,28]'::jsonb,
             'list', coalesce(jsonb_agg(jsonb_build_object('level', x.level, 'week', x.week, 'topic', public.skill_topic(x.level, x.week),
                                 'state', case when x.kept then 'ok' else x.stt end, 'kept', x.kept, 'box', x.box, 'due', x.due)
                               order by x.kept, x.level, nullif(regexp_replace(x.week, '\D', '', 'g'), '')::int), '[]'::jsonb))
      from (select k.level, k.week, k.box, k.due, public.skill_state(k.due) as stt, k.level is distinct from s.level as kept
              from public.pet_skills k join public.students s on s.id = k.student_id
             where k.student_id = p_student) x) end;
$$;

create or replace function public.inv_skill_internal(p_student uuid, p_kw text, p_nokw text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce((
    select jsonb_build_object('state', x.stt, 'week', x.week, 'level', x.level, 'topic', public.skill_topic(x.level, x.week))
      from (select k.*, case when k.level is distinct from s.level then 'ok' else public.skill_state(k.due) end as stt   -- 以前 Level 的不会忘
              from public.pet_skills k join public.students s on s.id = k.student_id
             where k.student_id = p_student) x
     where public.skill_title(x.level, x.week) ~* p_kw
       and (p_nokw is null or public.skill_title(x.level, x.week) !~* p_nokw)
     order by case x.stt when 'ok' then 0 when 'soon' then 1 else 2 end, x.due desc
     limit 1), jsonb_build_object('state', 'none'));
$$;

-- ========== 5. 复习挑战：列表、取题、交答案用同一套条件 ==========
create or replace function public._rev_taught(me jsonb)
returns text[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(t.week), '{}') from public.students s cross join lateral public._class_taught(s.class_id) t where s.id = (me->>'sid')::uuid;
$$;
revoke all on function public._rev_taught(jsonb) from public, anon, authenticated;

create or replace function public._rev_cand(me jsonb, p_kind text)
returns table (week text, bad boolean, touched timestamptz) language sql stable security definer set search_path = public as $$
  with bank as (
    select b.week from public.det_bank b where p_kind = 'det' and b.level = me->>'level'
    union all
    select b.week from public.wire_bank b where p_kind = 'wire' and b.level = me->>'level'
  )
  select b.week,
         (r.id is not null and ((r.done and r.bones < 20) or (not r.done and (r.misses > 0 or r.hint or r.tries > 0)))),
         greatest(coalesce(r.done_at, r.started_at, '1970-01-01'::timestamptz),
                  coalesce((select max(x.started_at) from public.chal_review x
                             where x.student_id = (me->>'sid')::uuid and x.kind = p_kind and x.level = me->>'level' and x.week = b.week), '1970-01-01'::timestamptz))
    from bank b
    left join public.chal_runs r on r.student_id = (me->>'sid')::uuid and r.kind = p_kind and r.level = me->>'level' and r.week = b.week
   where b.week = any (public._rev_taught(me))   -- 这一班上过的才复习（停用、跳过的不算）
     and not exists (select 1 from public.chal_review x where x.student_id = (me->>'sid')::uuid and x.kind = p_kind
                        and x.level = me->>'level' and x.week = b.week and x.done);
$$;
revoke all on function public._rev_cand(jsonb, text) from public, anon, authenticated;

-- 这个星期已经开的那一题还能不能做：做完了的留着；没做完的要是现在这个 Level、这一班上过的课
create or replace function public._rev_ok(me jsonb, rr public.chal_review)
returns boolean language sql stable security definer set search_path = public as $$
  select rr.done or (rr.level = me->>'level' and rr.week = any (public._rev_taught(me)));
$$;
revoke all on function public._rev_ok(jsonb, public.chal_review) from public, anon, authenticated;

create or replace function public.rev_list()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me jsonb := public.chal_me(); s jsonb; out jsonb := '{}'::jsonb; k text; rr public.chal_review; t text;
begin
  s := public._rev_state(me);
  if not coalesce((s->>'on')::boolean, false) then return jsonb_build_object('on', false); end if;
  foreach k in array array['det', 'wire'] loop
    select * into rr from public.chal_review where student_id = (me->>'sid')::uuid and kind = k and wk = (s->>'wk')::date;
    if rr.id is not null and public._rev_ok(me, rr) then
      if k = 'det' then select data->>'title' into t from public.det_bank where level = rr.level and week = rr.week;
      else select data->>'title' into t from public.wire_bank where level = rr.level and week = rr.week; end if;
      out := out || jsonb_build_object(k, jsonb_build_object('week', rr.week, 'title', t, 'done', rr.done, 'bones', rr.bones, 'bad', rr.bad, 'started', true));
    elsif exists (select 1 from public._rev_cand(me, k)) then
      out := out || jsonb_build_object(k, jsonb_build_object('started', false));
    end if;   -- 没有还没复习过的题：不出现
  end loop;
  return jsonb_build_object('on', true, 'wk', s->'wk') || out;
end $$;

create or replace function public._rev_pick(me jsonb, p_kind text, p_wk date)
returns public.chal_review language plpgsql security definer set search_path = public as $$
declare rr public.chal_review; w text; isbad boolean;
begin
  perform pg_advisory_xact_lock(hashtext('rev_pick'), hashtext(me->>'sid'));
  select * into rr from public.chal_review where student_id = (me->>'sid')::uuid and kind = p_kind and wk = p_wk;
  if rr.id is not null and public._rev_ok(me, rr) then return rr; end if;
  select c.week, c.bad into w, isbad from public._rev_cand(me, p_kind) c
   order by c.bad desc, case when c.bad then c.touched end asc nulls last, random()
   limit 1;
  if rr.id is not null then delete from public.chal_review where id = rr.id and not done; end if;   -- 以前 Level 没做完的那一题
  if w is null then return null; end if;
  insert into public.chal_review (student_id, kind, level, week, wk, bad)
  values ((me->>'sid')::uuid, p_kind, me->>'level', w, p_wk, isbad)
  on conflict (student_id, kind, wk) do nothing
  returning * into rr;
  if rr.id is null then
    select * into rr from public.chal_review where student_id = (me->>'sid')::uuid and kind = p_kind and wk = p_wk;
    if not public._rev_ok(me, rr) then return null; end if;
  end if;
  return rr;
end $$;

-- 旧页面开着的是另一题：不改、不算错，叫他重新打开
create or replace function public._rev_cur(p_kind text, p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare x jsonb := public._rev_cur(p_kind);
begin
  if p_id is not null and coalesce(x->>'id', '') <> p_id::text then return jsonb_build_object('ok', false, 'stale', true, 'error', '题目换新的了，请重新打开。'); end if;
  return x;
end $$;
revoke all on function public._rev_cur(text, uuid) from public, anon, authenticated;

do $sw$
declare t text[]; a text; b text; o oid;
begin
  -- 看题时带上编号
  foreach t slice 1 in array array[['_rev_wire_view', '''review'', true, ''bad''', '''review'', true, ''id'', rr.id, ''bad'''], ['_rev_det_view', '''review'', true, ''bad''', '''review'', true, ''id'', rr.id, ''bad''']] loop
    select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = t[1];
    if position(t[3] in a) > 0 then continue; end if;
    if position(t[2] in a) = 0 then raise exception '% 跟预期不一样，先不要跑，把这一行截图给 Claude', t[1]; end if;
    execute replace(a, t[2], t[3]);
  end loop;
  -- 交答案：多一个「带编号」的版本，原来那个留给还没更新的页面
  foreach t slice 1 in array array[
      ['rev_wire_check', 'rev_wire_check(p_wires jsonb)', 'rev_wire_check(p_wires jsonb, p_id uuid)', '_rev_cur(''wire'')', '_rev_cur(''wire'', p_id)', 'jsonb'],
      ['rev_det_line',   'rev_det_line(p_line integer)',  'rev_det_line(p_line integer, p_id uuid)',  '_rev_cur(''det'')',  '_rev_cur(''det'', p_id)', 'integer'],
      ['rev_det_fix',    'rev_det_fix(p_answer text)',    'rev_det_fix(p_answer text, p_id uuid)',    '_rev_cur(''det'')',  '_rev_cur(''det'', p_id)', 'text'],
      ['rev_det_hint',   'rev_det_hint()',                'rev_det_hint(p_id uuid)',                  '_rev_cur(''det'')',  '_rev_cur(''det'', p_id)', '']] loop
    select oid into o from pg_proc where pronamespace = 'public'::regnamespace and proname = t[1] and pg_get_function_identity_arguments(oid) not like '%uuid%';
    a := pg_get_functiondef(o);
    if position(t[2] in a) = 0 or position(t[4] in a) = 0 then raise exception '% 跟预期不一样，先不要跑，把这一行截图给 Claude', t[1]; end if;
    execute replace(replace(a, t[2], t[3]), t[4], t[5]);
    execute format('revoke all on function public.%s(%s) from public, anon', t[1], concat_ws(', ', nullif(t[6], ''), 'uuid'));
    execute format('grant execute on function public.%s(%s) to authenticated', t[1], concat_ws(', ', nullif(t[6], ''), 'uuid'));
  end loop;
  -- 每日三题：题目带上版本
  select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = 'daily_view';
  if position('''ver'', ds.ver' in a) = 0 then
    b := replace(a, '''done'', false, ''day'', p_day,', '''done'', false, ''ver'', ds.ver, ''day'', p_day,');
    if b = a then raise exception 'daily_view 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
  -- 单独开放的挑战程序：只看现在这个 Level 开的
  select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = 'my_course_links';
  if position('x.level = me.level' in a) = 0 then
    b := replace(a, 'x.student_id = me.sid and x.week = l.week and x.what = l.task',
      'x.student_id = me.sid and x.week = l.week and x.what = l.task and (x.level = me.level or (x.level = '''' and not exists (select 1 from public.student_levels sl where sl.student_id = me.sid)))');
    if b = a then raise exception 'my_course_links 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
  -- 接线：已经有另一台交过关了，就不再算一次
  select pg_get_functiondef(oid) into a from pg_proc where pronamespace = 'public'::regnamespace and proname = 'wire_check';
  if position('and not done returning' in regexp_replace(a, '\s+', ' ', 'g')) = 0 then
    b := regexp_replace(a, 'last = p_wires where id = r\.id\s+returning \* into r;',
      E'last = p_wires where id = r.id and not done\n  returning * into r;\n  if r.id is null then return public.wire_view(me, p_week) || jsonb_build_object(''result'', res, ''all'', allok); end if;   -- 另一台刚交过关');
    if b = a then raise exception 'wire_check 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
end $sw$;

-- ========== 6. 侦探、接线过关：只有第一个改成「完成」的发奖励 ==========
create or replace function public.chal_pay(me jsonb, r public.chal_runs, p_full boolean, p_title text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  b int := case when p_full then 20 else 10 end;
  x int := case when p_full then 1 else 0 end;
  icon text := case when r.kind = 'det' then '🕵️ 破案' else '🔌 接线' end;
  sk text;
begin
  update public.chal_runs set done = true, done_at = now(), bones = b, xp = x where id = r.id and not done;
  if not found then return null; end if;   -- 另一台刚刚交过了
  perform public.pet_give_internal((me->>'sid')::uuid, (me->>'did')::uuid,
          icon || '：' || r.week || ' ' || p_title || (case when p_full then '（一次就过）' else '' end), b, x, 0, null, false);
  perform public.pet_discharge_internal((me->>'sid')::uuid, (me->>'did')::uuid, icon || '过关');   -- 住院的宠物接回家
  -- V9：过关 = 教会 / 帮宠物复习那一周的技能（体验班没有技能，回传 none）
  sk := public.skill_hit((me->>'sid')::uuid, r.level, r.week, true);
  return jsonb_build_object('bones', b, 'xp', x, 'full', p_full,
                            'skill', jsonb_build_object('res', sk, 'topic', public.skill_topic(r.level, r.week)));
end $$;

create or replace function public.chal_run_new(me jsonb, p_kind text, p_week text)
returns public.chal_runs language plpgsql security definer set search_path = public as $$
declare r public.chal_runs;
begin
  r := public.chal_run_get(me, p_kind, p_week);
  if r.id is not null then return r; end if;
  insert into public.chal_runs (student_id, demo_member_id, kind, level, week)
  values ((me->>'sid')::uuid, (me->>'did')::uuid, p_kind, me->>'level', p_week) on conflict do nothing returning * into r;
  if r.id is null then   -- 两台同时第一次交：用另一台刚开的那一笔
    select * into r from public.chal_runs where kind = p_kind and level = me->>'level' and week = p_week
       and ((me ? 'sid' and student_id = (me->>'sid')::uuid) or (me ? 'did' and demo_member_id = (me->>'did')::uuid));
  end if;
  return r;
end $$;

select x.n as "项目", case when x.ok then '✅' else '❌ 截图给 Claude' end as "结果" from (values
  ('问答奖励：分轮次', (select pg_get_constraintdef(oid) = 'PRIMARY KEY (student_id, level, round, week)' from pg_constraint where conrelid = 'public.quiz_paid'::regclass and contype = 'p')),
  ('单独开放：分 Level', position('x.level = me.level' in pg_get_functiondef('public.my_course_links()'::regprocedure)) > 0),
  ('每日三题：换班换题', position('_daily_set_ok' in pg_get_functiondef('public.daily_get()'::regprocedure)) > 0 and position('ds.ver' in pg_get_functiondef('public.daily_view(uuid, date)'::regprocedure)) > 0),
  ('宠物技能：已收藏', position('kept' in pg_get_functiondef('public.pet_skill_summary(uuid)'::regprocedure)) > 0),
  ('复习挑战', to_regprocedure('public.rev_wire_check(jsonb, uuid)') is not null and to_regprocedure('public.rev_det_hint(uuid)') is not null),
  ('同时交只发一次', position('and not done' in pg_get_functiondef('public.chal_pay(jsonb, public.chal_runs, boolean, text)'::regprocedure)) > 0),
  ('旧资料不清楚的：' || (select count(*) from public.quiz_paid where level = '') || ' 笔问答、' || (select count(*) from public.course_release_student where level = '') || ' 笔开放', true)) x(n, ok);
