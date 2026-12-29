-- =====================================================================
-- V9：复审修正 · 第 2 版（2026-12-29）—— 一份搞定
-- 跑过第 1 版的要再跑一次这份，会直接盖上去。
-- 在 Supabase → SQL Editor 整份贴进去 → Run。可以重复跑。跑这份不会动到任何资料。
-- 要先有 setup_backup_v7.sql（备份格式 2）。
--
-- 已经包括 setup_v9_restore.sql 和 setup_v9_backup_10min.sql：没跑过的不用再跑，跑过的也没关系。
-- 旧的那两份不要再跑（会把下面第 3 段变回旧的）。
--
--   1. 家长模式：没确认的评语草稿、撤回的，学生看不到
--   2. 小游戏星星：同时送两次，能量只发一次
--   3. 还原工具：先用 latest 补、再用 daily 补，Code 补得回来；有班在上课时，资料库也挡「整份换回去」和「反悔」
--   4. latest.json 最多 10 分钟备份一次
-- 第 2 版多了：上课中「整份换回去」的预览也挡；断线后重做一次还原，「反悔」还是回得到最初；
--             同一时间只能有一个还原；开头先检查该有的东西在不在
-- =====================================================================

-- =====================  0. 先检查：少一样就停，什么都不改  =====================
do $chk$
declare miss text;
begin
  select string_agg(x.need || '（' || x.src || '）', '、') into miss from (values
    ('public.is_teacher()', 'setup.sql'), ('public.today_myt()', 'setup_v7_security.sql'),
    ('public.my_parent_view()', 'setup_v8910_learn.sql'), ('public.game_star(text, integer, integer)', '小游戏的 SQL，截图给 Claude'),
    ('public.svc_backup_export_with(boolean)', 'setup_backup_v7.sql'), ('public.svc_data_stamp()', 'setup_backup_v7.sql')
  ) x(need, src) where to_regprocedure(x.need) is null;
  if miss is not null then raise exception '资料库里少了：%。先跑括号里那一份，再跑这份。这次什么都没改。', miss; end if;
  if position('_counts' in pg_get_functiondef('public.svc_backup_export_with(boolean)'::regprocedure)) = 0 then
    raise exception '备份是旧格式，先跑 setup_backup_v7.sql，再跑这份。这次什么都没改。'; end if;
  if to_regclass('private.google') is null or to_regclass('private.backup_state') is null then
    raise exception '少了 Google Drive 备份的表，先跑 setup_backup_v7.sql，再跑这份。这次什么都没改。'; end if;
end $chk$;

-- =====================  1. 家长模式只给看确认过的评语  =====================
do $patch$
declare def text; old_t text := $a$btrim(r.words) <> ''$a$; new_t text := $a$btrim(r.words) <> '' and r.status in ('ok', 'sent') and not r.revoked$a$;
begin
  def := pg_get_functiondef('public.my_parent_view()'::regprocedure);
  if position(new_t in def) > 0 then raise notice '家长模式已经改过了'; return; end if;
  if (length(def) - length(replace(def, old_t, ''))) / length(old_t) <> 1 then
    raise exception '找不到 my_parent_view 里要改的那一行，没有改任何东西。请把这个错误截图给 Claude。'; end if;
  execute replace(def, old_t, new_t);
end $patch$;

-- =====================  2. 小游戏星星：同一个学生排队处理  =====================
-- 以前两次一起到，两次都读到「旧的星星」，差额就发了两次。现在后到的要等前一次做完才读
do $patch$
declare def text; fn regprocedure := to_regprocedure('public.game_star(text, integer, integer)');
  old_t text := '  select stars, total into old_s, old_t from public.game_stars';
  new_t text := $a$  perform pg_advisory_xact_lock(hashtext('game_star'), hashtext(coalesce(me.o_student, me.o_demo)::text));$a$;
begin
  if fn is null then raise exception '找不到 game_star，请把这个错误截图给 Claude。'; end if;
  def := pg_get_functiondef(fn);
  if position(new_t in def) > 0 then raise notice '小游戏已经改过了'; return; end if;
  if (length(def) - length(replace(def, old_t, ''))) / length(old_t) <> 1 then
    raise exception '找不到 game_star 里要改的那一行，没有改任何东西。请把这个错误截图给 Claude。'; end if;
  execute replace(def, old_t, new_t || E'\n' || old_t);
end $patch$;

-- =====================  3. 从备份还原 + 空间用量  =====================
-- 还原有两种，都只有老师账号能用，都在 App「设定 → Google Drive 备份 → 从备份还原」里按：
--   add      补回不见的：只加回现在没有的，现有的资料一笔都不动（误删学生 / 班级用这个）
--   replace  整份换回去：全部变回备份那时候的样子
-- 安全设计：
--   · 整个还原在一个交易里，中间出错就整段不算
--   · 还原前自动把「现在的样子」留一份，24 小时内可以按「反悔」换回来
--   · 还原时先关掉触发器（自动出席、发能量、换 PIN、改年龄……），做完再打开
--   · 老师账号永远不动；照片和文件不在备份的 json 里，这里不处理
create table if not exists private.restore_undo (
  id int primary key default 1 check (id = 1),
  doc jsonb not null,
  made_at timestamptz not null default now(),
  note text
);
alter table private.restore_undo add column if not exists src text;   -- 上一次还原用的是哪一份、哪一种（断线重做时认得出来）

-- ---------- 真正做还原的（内部用） ----------
create or replace function public._restore_apply(p_doc jsonb, p_mode text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  keep constant text[] := array['teachers', 'backup_files', 'push_subs', 'presence'];
  tabs oid[] := '{}'; extra oid[] := '{}'; todo oid[]; done oid[] := '{}'; r oid; ready boolean;
  rows_of jsonb := '{}'::jsonb;      -- oid → 要放进去的资料
  trg record; trgs jsonb := '[]'::jsonb; k text; v jsonb; fk record; col record;
  cols text; exprs text; filt text; keys text[]; e text; n bigint; total bigint;
  res jsonb := '{}'::jsonb; old_auth jsonb := '{}'::jsonb; moved boolean;
  had jsonb := '{}'::jsonb;                            -- 还原前每张表有几笔（给预览看）
  fresh jsonb := '{}'::jsonb; relink bigint := 0;      -- 这次才补回来的班级 / 作品……（要把断掉的关联接回去）
begin
  -- 1. 备份里有、资料库也有的表
  for k, v in select key, value from jsonb_each(p_doc) loop
    continue when left(k, 1) = '_' or k = any(keep);
    r := to_regclass(format('public.%I', k));
    continue when r is null or not exists (select 1 from pg_class where oid = r and relkind = 'r');
    if k = 'app_settings' and jsonb_typeof(v) = 'object' then
      select coalesce(jsonb_agg(jsonb_build_object('key', s.key, 'value', s.value)), '[]'::jsonb) into v from jsonb_each(v) s;
    end if;
    continue when jsonb_typeof(v) <> 'array';
    tabs := tabs || r; rows_of := rows_of || jsonb_build_object(r::text, v);
    execute format('select count(*) from %s', r::regclass) into n; had := had || jsonb_build_object(r::text, n);
  end loop;
  if coalesce(array_length(tabs, 1), 0) < 10 then raise exception '这份备份里的表太少，不像完整的备份'; end if;

  -- 2. 整份换回去：接在这些表上、但备份里没有的表（例如日历网址），先把现在的内容留着，等下放回去
  if p_mode = 'replace' then
    with recursive d(o) as (
      select unnest(tabs) union select c.conrelid from pg_constraint c join d on c.confrelid = d.o where c.contype = 'f'
    ) select coalesce(array_agg(o), '{}') into extra from d where not (o = any(tabs));
    if to_regclass('public.teachers') = any(extra) then raise exception '老师账号不能动，取消'; end if;
    foreach r in array extra loop
      execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from %s x', r::regclass) into v;
      rows_of := rows_of || jsonb_build_object(r::text, v);
    end loop;
    -- 学生的登入账号对应（备份里没有）：留着，还原后不用重新登入
    select old_auth || coalesce(jsonb_object_agg(id, auth_user_id), '{}'::jsonb) into old_auth from public.students where auth_user_id is not null;
    select old_auth || coalesce(jsonb_object_agg(id, auth_user_id), '{}'::jsonb) into old_auth from public.demo_members where auth_user_id is not null;
    select string_agg(o::regclass::text, ', ') into e from unnest(tabs || extra) o;
    execute 'truncate table ' || e;
  end if;

  -- 3. 关掉触发器（只关本来开着的，等下照样打开）
  for trg in select t.tgrelid::regclass::text as rel, t.tgname from pg_trigger t
              where not t.tgisinternal and t.tgenabled = 'O' and t.tgrelid = any(tabs || extra) loop
    execute format('alter table %s disable trigger %I', trg.rel, trg.tgname);
    trgs := trgs || jsonb_build_object('rel', trg.rel, 'name', trg.tgname);
  end loop;

  -- 4. 先放「被别人用到的」表（班级、学生），再放接在后面的
  todo := tabs || extra;
  while coalesce(array_length(todo, 1), 0) > 0 loop
    moved := false;
    foreach r in array todo loop
      select not exists (select 1 from pg_constraint c where c.contype = 'f' and c.conrelid = r and c.confrelid <> r and c.confrelid = any(todo)) into ready;
      continue when not ready;
      v := rows_of -> r::text; total := jsonb_array_length(v); n := 0;
      if total > 0 then
        select array_agg(x) into keys from jsonb_object_keys(v -> 0) x;
        cols := null; exprs := null; filt := '';
        for col in select a.attname::text as name from pg_attribute a
                    where a.attrelid = r and a.attnum > 0 and not a.attisdropped and a.attgenerated = '' and a.attname = any(keys) order by a.attnum loop
          e := format('x.%I', col.name);
          -- 指到的资料已经不在、规则是「清空就好」的栏位（例如进度的班级）→ 清空，不丢掉整笔
          for fk in select c.confrelid, ra.attname as ref from pg_constraint c
                      join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
                      join pg_attribute ra on ra.attrelid = c.confrelid and ra.attnum = c.confkey[1]
                     where c.contype = 'f' and c.conrelid = r and c.confdeltype = 'n' and array_length(c.conkey, 1) = 1 and a.attname = col.name loop
            e := format('case when exists (select 1 from %s p where p.%I = x.%I) then x.%I end', fk.confrelid::regclass, fk.ref, col.name, col.name);
          end loop;
          cols := concat_ws(', ', cols, quote_ident(col.name)); exprs := concat_ws(', ', exprs, e);
        end loop;
        -- 备份里没有这一栏、又一定要有字（latest.json 没带 Code）→ 放空白
        for col in select a.attname::text as name from pg_attribute a
                    where a.attrelid = r and a.attnum > 0 and not a.attisdropped and a.attgenerated = '' and a.attidentity = '' and a.attnotnull and not a.atthasdef
                      and a.atttypid in ('text'::regtype, 'varchar'::regtype) and not (a.attname = any(keys)) loop
          cols := cols || ', ' || quote_ident(col.name); exprs := exprs || ', ' || quote_literal('');
        end loop;
        -- 补回模式：先记下哪些是现在没有的（误删班级时，学生的「班」会被清空，等下要接回去）
        if p_mode = 'add' then
          for fk in select distinct ra.attname as ref from pg_constraint c join pg_attribute ra on ra.attrelid = c.confrelid and ra.attnum = c.confkey[1]
                     where c.contype = 'f' and c.confrelid = r and c.confdeltype = 'n' and array_length(c.confkey, 1) = 1 loop
            execute format('select coalesce(jsonb_agg(x.%1$I), ''[]''::jsonb)::text from jsonb_populate_recordset(null::%2$s, $1) x where not exists (select 1 from %2$s p where p.%1$I = x.%1$I)', fk.ref, r::regclass) into e using v;
            fresh := fresh || jsonb_build_object(r::text, e::jsonb);
          end loop;
        end if;
        -- 其他关联：指到的资料不在 → 这笔放不回去，跳过
        for fk in select c.confrelid, (select array_agg(a.attname order by o) from unnest(c.conkey) with ordinality u(n, o) join pg_attribute a on a.attrelid = c.conrelid and a.attnum = u.n) as mine,
                         (select array_agg(a.attname order by o) from unnest(c.confkey) with ordinality u(n, o) join pg_attribute a on a.attrelid = c.confrelid and a.attnum = u.n) as theirs
                    from pg_constraint c where c.contype = 'f' and c.conrelid = r and c.confrelid <> r and c.confdeltype <> 'n' loop
          continue when not (fk.mine::text[] <@ keys);
          filt := filt || ' and (' || (select string_agg(format('x.%I is null', m), ' or ') from unnest(fk.mine) m)
               || format(' or exists (select 1 from %s p where ', fk.confrelid::regclass)
               || (select string_agg(format('p.%I = x.%I', fk.theirs[i], fk.mine[i]), ' and ') from generate_subscripts(fk.mine, 1) i) || '))';
        end loop;
        execute format('insert into %s (%s) overriding system value select %s from jsonb_populate_recordset(null::%s, $1) x where true%s on conflict do nothing',
                       r::regclass, cols, exprs, r::regclass, filt) using v;
        get diagnostics n = row_count;
        -- 自动编号接下去，不然下一笔会撞号
        for col in select a.attname::text as name, pg_get_serial_sequence(r::regclass::text, a.attname) as seq from pg_attribute a
                    where a.attrelid = r and a.attnum > 0 and not a.attisdropped and pg_get_serial_sequence(r::regclass::text, a.attname) is not null loop
          execute format('select setval(%L, greatest((select coalesce(max(%I), 0) from %s), (select last_value from %s)))', col.seq, col.name, r::regclass, col.seq);
        end loop;
      end if;
      if r = any(tabs) then res := res || jsonb_build_object((select relname from pg_class where oid = r), jsonb_build_object('backup', total, 'added', n, 'had', had -> r::text)); end if;
      todo := array_remove(todo, r); done := done || r; moved := true;
    end loop;
    if not moved then raise exception '表的先后次序排不出来，取消'; end if;
  end loop;

  -- 补回模式：原本接在「刚补回来的」班级 / 作品上、被清空的栏位，照备份接回去（现在已经改成别的就不动）
  if p_mode = 'add' then
    for fk in select c.conrelid, c.confrelid, a.attname as mine, ra.attname as ref,
                     (select array_agg(pa.attname::text) from pg_index i join pg_attribute pa on pa.attrelid = i.indrelid and pa.attnum = any(i.indkey) where i.indrelid = c.conrelid and i.indisprimary) as pk
                from pg_constraint c
                join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
                join pg_attribute ra on ra.attrelid = c.confrelid and ra.attnum = c.confkey[1]
               where c.contype = 'f' and c.confdeltype = 'n' and array_length(c.conkey, 1) = 1 and c.conrelid = any(tabs) and c.confrelid = any(tabs) loop
      continue when fk.pk is null or jsonb_array_length(coalesce(fresh -> fk.confrelid::text, '[]'::jsonb)) = 0;
      execute format('update %1$s t set %2$I = x.%2$I from jsonb_populate_recordset(null::%1$s, $1) x where %3$s and t.%2$I is null and x.%2$I is not null and to_jsonb(x.%2$I) <@ $2 and exists (select 1 from %4$s p where p.%5$I = x.%2$I)',
                     fk.conrelid::regclass, fk.mine, (select string_agg(format('t.%1$I = x.%1$I', u.c), ' and ') from unnest(fk.pk) u(c)), fk.confrelid::regclass, fk.ref)
        using rows_of -> fk.conrelid::text, fresh -> fk.confrelid::text;
      get diagnostics n = row_count; relink := relink + n;
      if fk.conrelid = 'public.students'::regclass then res := res || jsonb_build_object('_students_relinked', n); end if;
    end loop;
    res := res || jsonb_build_object('_relinked', relink);
    -- 作品还在、但 Code 是空的（之前用 latest.json 补回来的）→ 用 daily 的 Code 填回去。
    -- 只填「同一次提交」（交的时间、种类都一样）；学生之后重交过的不动
    if jsonb_typeof(p_doc -> 'submissions') = 'array' then
      update public.submissions t
         set code = case when t.code = '' then coalesce(x.code, '') else t.code end,
             log = case when t.log = '' then coalesce(x.log, '') else t.log end, updated_at = now()
        from jsonb_populate_recordset(null::public.submissions, p_doc -> 'submissions') x
       where x.id = t.id and x.created_at = t.created_at and x.kind = t.kind
         and ((t.code = '' and coalesce(x.code, '') <> '') or (t.log = '' and coalesce(x.log, '') <> ''));
      get diagnostics n = row_count; res := res || jsonb_build_object('_code_filled', n);
      select count(*) into n from public.submissions t where t.kind = 'ino' and t.code = '';
      res := res || jsonb_build_object('_code_blank', n);      -- 补完还是没有 Code 的 .ino（这份备份里也没有）
    end if;
  end if;

  -- 5. 登入账号接回去
  if p_mode = 'replace' then
    update public.students s set auth_user_id = (old_auth ->> s.id::text)::uuid where old_auth ? s.id::text;
    update public.demo_members s set auth_user_id = (old_auth ->> s.id::text)::uuid where old_auth ? s.id::text;
  end if;

  -- 6. 触发器打开
  for v in select value from jsonb_array_elements(trgs) loop
    execute format('alter table %s enable trigger %I', v ->> 'rel', v ->> 'name');
  end loop;
  return res;
end $$;

-- ---------- 有班正在上课 → 不能整份换 / 反悔（App 画面有挡，这里再挡一次） ----------
create or replace function public._restore_not_in_class()
returns void language plpgsql stable security definer set search_path = public as $$
declare who text;
begin
  select string_agg(c.name, '、' order by c.name) into who from public.classes c where c.open and not c.archived and c.date = public.today_myt();
  if who is not null then raise exception '%', who || ' 正在上课，下课再做。'; end if;
end $$;

-- ---------- 同一时间只能有一个还原（两个分页、两台电脑一起按） ----------
create or replace function public._restore_one_at_a_time()
returns void language plpgsql volatile security definer set search_path = public as $$
begin
  if not pg_try_advisory_xact_lock(hashtext('backup_restore')) then raise exception '另一个还原正在做，等它做完再试。'; end if;
end $$;

-- ---------- 两份资料内容一不一样（不看次序、不看导出时间） ----------
create or replace function public._restore_same(a jsonb, b jsonb)
returns boolean language sql immutable set search_path = public as $$
  with x as (select 1 as side, * from jsonb_each(a) union all select 2, * from jsonb_each(b)),
       h as (select side, key, case when jsonb_typeof(value) = 'array'
                    then (select md5(coalesce(string_agg(md5(e::text), '' order by md5(e::text)), '')) from jsonb_array_elements(value) e) else md5(value::text) end as m
               from x where left(key, 1) <> '_' and key not in ('exported_at', 'with_code', 'app', 'format'))
  select not exists (select key, m from h group by key, m having count(distinct side) <> 2);
$$;

-- ---------- App 叫的：先看（p_dry）或真的做 ----------
create or replace function public.backup_restore(p_doc jsonb, p_mode text, p_dry boolean default true)
returns jsonb language plpgsql security definer
set search_path = public set statement_timeout = '180s' set lock_timeout = '15s' as $$
declare res jsonb; back jsonb := '[]'::jsonb; gone jsonb := '[]'::jsonb;
  before jsonb; src_now text; again boolean := false;
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  if p_mode not in ('add', 'replace') then raise exception '不认识的还原方式'; end if;
  -- 整份换：连预览也要下课再看（预览会锁住全部资料表一下子）。「补回不见的」上课中可以用
  if p_mode = 'replace' then perform public._restore_not_in_class(); end if;
  perform public._restore_one_at_a_time();
  if jsonb_typeof(p_doc) is distinct from 'object' or p_doc ->> 'app' is distinct from '自动工程实作课 云端版' then raise exception '这不是这个 App 的备份档'; end if;
  if coalesce((p_doc ->> 'format')::int, 0) <> 2 then raise exception '这份备份是旧格式，还原不了。请用 2026-12-21 以后的备份'; end if;
  if p_mode = 'replace' and not coalesce((p_doc ->> 'with_code')::boolean, false) then
    raise exception 'latest.json 里没有学生的 Code，整份换回去 Code 会不见。请改用 daily_日期.json'; end if;

  select coalesce(jsonb_agg(b.name order by b.name), '[]'::jsonb) into back
    from jsonb_to_recordset(p_doc -> 'students') b(id uuid, name text) where not exists (select 1 from public.students s where s.id = b.id);
  if p_mode = 'replace' then
    select coalesce(jsonb_agg(s.name order by s.name), '[]'::jsonb) into gone from public.students s
     where not exists (select 1 from jsonb_to_recordset(p_doc -> 'students') b(id uuid) where b.id = s.id);
  end if;

  if p_dry then   -- 真的做一次再全部退回，数字才准
    begin
      res := public._restore_apply(p_doc, p_mode);
      raise exception using errcode = 'RS001', message = 'dry run';
    exception when sqlstate 'RS001' then null;
    end;
  else
    before := public.svc_backup_export_with(true);
    src_now := p_mode || ' ' || coalesce(p_doc ->> 'exported_at', '');
    res := public._restore_apply(p_doc, p_mode);
    -- 断线以为没成功、再做一次：保留第一次还原之前那一份，「反悔」才回得到最初
    --   · 同一份备份、同一种还原，10 分钟内又做一次；或者这次其实什么都没变
    again := exists (select 1 from private.restore_undo u where u.id = 1 and u.src = src_now and u.made_at > now() - interval '10 minutes')
          or public._restore_same(before, public.svc_backup_export_with(true));
    if not again then
      insert into private.restore_undo (id, doc, made_at, note, src)
      values (1, before, now(), case p_mode when 'add' then '补回不见的' else '整份换回去' end || ' 之前', src_now)
      on conflict (id) do update set doc = excluded.doc, made_at = excluded.made_at, note = excluded.note, src = excluded.src;
    end if;
  end if;
  return jsonb_build_object('ok', true, 'dry', p_dry, 'mode', p_mode, 'undo_kept', again, 'exported_at', p_doc ->> 'exported_at', 'tables', res, 'students_back', back, 'students_gone', gone);
end $$;

-- ---------- 反悔：换回上一次还原之前的样子（再按一次又换过去） ----------
create or replace function public.backup_restore_undo()
returns jsonb language plpgsql security definer
set search_path = public set statement_timeout = '180s' set lock_timeout = '15s' as $$
declare u private.restore_undo; cur jsonb;
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  perform public._restore_one_at_a_time();
  select * into u from private.restore_undo where id = 1 for update;
  if u.id is null then raise exception '没有可以反悔的还原'; end if;
  perform public._restore_not_in_class();
  if u.made_at < now() - interval '24 hours' then raise exception '超过 24 小时，不能反悔了（现在换回去，这几天的新资料会不见）'; end if;
  cur := public.svc_backup_export_with(true);
  perform public._restore_apply(u.doc, 'replace');
  update private.restore_undo set doc = cur, made_at = now(), note = '反悔 之前', src = null where id = 1;
  return jsonb_build_object('ok', true, 'from', u.made_at);
end $$;

-- ---------- 空间用量（免费版：文件 1 GB、资料库 500 MB） ----------
create or replace function public.space_usage()
returns jsonb language plpgsql stable security definer set search_path = public, storage as $$
begin
  if not public.is_teacher() then return null; end if;
  return jsonb_build_object(
    'files', (select coalesce(sum((metadata ->> 'size')::bigint), 0) from storage.objects),
    'files_n', (select count(*) from storage.objects where name !~ '\.emptyFolderPlaceholder$'),
    'buckets', (select coalesce(jsonb_object_agg(bucket_id, b), '{}'::jsonb) from (select bucket_id, coalesce(sum((metadata ->> 'size')::bigint), 0) as b from storage.objects group by bucket_id) x),
    'db', pg_database_size(current_database()),
    'undo_at', (select made_at from private.restore_undo where id = 1 and made_at > now() - interval '24 hours'),
    'undo_note', (select note from private.restore_undo where id = 1 and made_at > now() - interval '24 hours'));
end $$;

revoke all on private.restore_undo from public, anon, authenticated;
revoke all on function public._restore_apply(jsonb, text) from public, anon, authenticated;
revoke all on function public._restore_not_in_class() from public, anon, authenticated;
revoke all on function public._restore_one_at_a_time() from public, anon, authenticated;
revoke all on function public._restore_same(jsonb, jsonb) from public, anon, authenticated;
revoke all on function public.backup_restore(jsonb, text, boolean) from public, anon;
revoke all on function public.backup_restore_undo() from public, anon;
revoke all on function public.space_usage() from public, anon;
grant execute on function public.backup_restore(jsonb, text, boolean) to authenticated;
grant execute on function public.backup_restore_undo() to authenticated;
grant execute on function public.space_usage() to authenticated;

-- =====================  4. latest.json 最多 10 分钟备份一次  =====================
-- 不受影响：每天的 daily、设定页「马上备份」、备份失败时的重试、照片和文件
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

-- =====================  跑完看这里：六格都要是 ✅  =====================
select case when to_regprocedure('public._restore_same(jsonb, jsonb)') is not null and to_regprocedure('public._restore_one_at_a_time()') is not null
             and position('undo_kept' in pg_get_functiondef('public.backup_restore(jsonb, text, boolean)'::regprocedure)) > 0 then '✅' else '❌ 这份是旧的' end as "第 2 版",
       case when position('r.status in (''ok'', ''sent'')' in pg_get_functiondef('public.my_parent_view()'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end as "评语草稿",
       case when position('pg_advisory_xact_lock' in pg_get_functiondef('public.game_star(text, integer, integer)'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end as "能量发一次",
       case when has_function_privilege('authenticated', 'public.backup_restore(jsonb, text, boolean)', 'execute')
             and not has_function_privilege('authenticated', 'public._restore_apply(jsonb, text)', 'execute')
             and not has_function_privilege('anon', 'public.backup_restore(jsonb, text, boolean)', 'execute')
             and position('_code_filled' in pg_get_functiondef('public._restore_apply(jsonb, text)'::regprocedure)) > 0
             and position('_restore_not_in_class' in pg_get_functiondef('public.backup_restore(jsonb, text, boolean)'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end as "还原工具",
       case when to_regprocedure('public.svc_backup_export_with(boolean)') is not null
             and position('_counts' in pg_get_functiondef(to_regprocedure('public.svc_backup_export_with(boolean)'))) > 0 then '✅' else '❌ 先跑 setup_backup_v7.sql' end as "备份格式",
       case when position('9 minutes' in pg_get_functiondef('public.svc_backup_info()'::regprocedure)) > 0
             and has_function_privilege('service_role', 'public.svc_backup_info()', 'execute')
             and not has_function_privilege('authenticated', 'public.svc_backup_info()', 'execute')
             and jsonb_exists(public.svc_backup_info(), 'refresh_token') then '✅' else '❌ 截图给 Claude' end as "10 分钟备份";
