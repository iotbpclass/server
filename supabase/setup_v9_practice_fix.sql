-- 自动工程实作课 · 语法练习判分和开放规则（2026-12-31）。可以重跑，不动题库、学生纪录和 ⚡

-- 先看需要的东西在不在，少了就停
do $chk$ begin
  if to_regprocedure('public._class_off(uuid)') is null or to_regprocedure('public.practice_submit(text,integer,text[])') is null
    then raise exception '少了 _class_off 或 practice_submit，什么都没有改'; end if;
end $chk$;

-- ---------- 批改：多打的空格不算错。引号里面的空格照旧要对；= = 、digital Read、unsignedlong 还是错 ----------
create or replace function public.practice_norm(t text)
returns text language plpgsql immutable as $$
declare s text; o text := ''; c text; p text := ''; q text := ''; gap boolean := false; n int;
begin
  s := btrim(translate(normalize(coalesce(t, ''), NFKC), '“”‘’−', '""''''-'), E' \t\r\n');
  s := replace(s, '—', '--');   -- iPhone 会把 -- 自动变成长横线
  n := char_length(s);
  for i in 1..n loop
    c := substr(s, i, 1);
    if q <> '' then
      o := o || c; if c = q then q := ''; end if; p := c; continue;
    end if;
    if c ~ '\s' then gap := true; continue; end if;
    if gap and p <> '' and not (
         p in ('(', ')', '[', ']', '{', '}', ';', ',') or c in ('(', ')', '[', ']', '{', '}', ';', ',')
         or (p <> '.' and c <> '.' and (p ~ '[[:alnum:]_"'']') <> (c ~ '[[:alnum:]_"'']'))) then
      o := o || ' ';
    end if;
    gap := false; o := o || c; p := c;
    if c in ('"', '''') then q := c; end if;
  end loop;
  return o;
end $$;

-- ---------- 学生现在看得到哪些课：这一班跳过的课，不会因为日期过了就自动开放（老师自己按开放的照旧看得到） ----------
create or replace function public.practice_weeks_for(p_class uuid, p_level text)
returns table (week text, opened boolean, d date)
language sql stable security definer set search_path = public as $$
  with c as (select * from public.classes where id = p_class and not demo),
  today as (select (now() at time zone 'Asia/Kuala_Lumpur')::date t),
  off as (select unnest(public._class_off(p_class)) w)   -- 停用的课 + 这一班跳过的课
  select b.week,
         exists (select 1 from public.practice_open o where o.class_id = p_class and o.week = b.week) as opened,
         case when (c.sessions ->> b.week) ~ '^\d{4}-\d{2}-\d{2}$' then (c.sessions ->> b.week)::date end as d
    from public.practice_bank b cross join c cross join today
   where b.level = p_level
     and (
       exists (select 1 from public.practice_open o where o.class_id = p_class and o.week = b.week)
       or ((c.sessions ->> b.week) ~ '^\d{4}-\d{2}-\d{2}$'
           and (c.sessions ->> b.week)::date < today.t
           and b.week not in (select w from off))
     );
$$;

-- ---------- 学生：交一题（多了：同一格可以接受另一种正确写法） ----------
create or replace function public.practice_submit(p_week text, p_no int, p_answers text[])
returns jsonb language plpgsql security definer set search_path = public as $$
declare me record; it jsonb; ans jsonb; n int; k int; m boolean[] := '{}'; allok boolean := true; isfirst boolean; v_bones int := 0; a text;
begin
  select * into me from public.me_player();
  if me.o_kind is distinct from 'student' then return jsonb_build_object('ok', false, 'error', '只有正式学生可以做语法练习'); end if;
  if exists (select 1 from public.students where id = me.o_student and left_at is not null) then return jsonb_build_object('ok', false, 'error', '账号已经停用'); end if;
  if not exists (select 1 from public.practice_weeks_for(me.o_class, me.o_level) w where w.week = p_week) then
    return jsonb_build_object('ok', false, 'error', '这一周的语法练习还没开放');
  end if;
  select b.items -> (p_no - 1) into it from public.practice_bank b where b.level = me.o_level and b.week = p_week;
  if it is null or jsonb_typeof(it) <> 'object' then return jsonb_build_object('ok', false, 'error', '找不到这一题'); end if;
  ans := it -> 'answers'; n := jsonb_array_length(ans);
  if coalesce(array_length(p_answers, 1), 0) <> n then return jsonb_build_object('ok', false, 'error', '空格数量不对，重新整理再试'); end if;
  for k in 1..n loop
    a := p_answers[k];
    if a is null or char_length(a) > 200 then return jsonb_build_object('ok', false, 'error', '答案太长'); end if;
    -- 正确写法，或这一格允许的另一种写法（alts）
    m := m || (public.practice_norm(a) = public.practice_norm(ans ->> (k - 1))
               or exists (select 1 from jsonb_array_elements_text(coalesce(it -> 'alts' -> (k - 1), '[]'::jsonb)) x(v)
                           where public.practice_norm(a) = public.practice_norm(x.v)));
    if not m[k] then allok := false; end if;
  end loop;
  -- 一个人同一题同时交两次：锁住，只让一个当“第一次”
  perform pg_advisory_xact_lock(hashtext(me.o_student::text || '|' || me.o_level || '|' || p_week || '|' || p_no));
  isfirst := not exists (select 1 from public.practice_runs where student_id = me.o_student and level = me.o_level and week = p_week and no = p_no);
  if isfirst and allok then v_bones := 10; end if;
  insert into public.practice_runs (student_id, class_id, level, week, no, answers, marks, ok, first, bones)
  values (me.o_student, me.o_class, me.o_level, p_week, p_no, p_answers, m, allok, isfirst, v_bones);
  if v_bones > 0 then
    perform public.pet_give_internal(me.o_student, null, '📝 语法练习 ' || p_week || ' 第 ' || p_no || ' 题一次就对', v_bones, 0, 0, null, false);
  end if;
  return jsonb_build_object('ok', true, 'correct', allok, 'marks', to_jsonb(m), 'first', isfirst, 'bones', v_bones,
                            'code', it ->> 'code', 'answers', ans, 'why', it ->> 'why');
end $$;
