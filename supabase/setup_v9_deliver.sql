-- v252：做成品带走学生自己的 UNO、撤销交付还原来源、采购和提醒（可以重复跑）
-- 先跑过 setup_v9_l1_bom.sql、setup_v9_finish.sql

do $chk$
declare f text;
begin
  foreach f in array array['_inv_pool', '_inv_deliv_line', '_inv_occ_take', '_inv_events', '_inv_hold_span', 'inv_deliver', 'inv_deliver_preview', 'inv_deliver_undo', 'inv_need', 'inv_purchase', 'inv_alerts', '_fin_rounds', 'today_myt'] loop
    if not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = f) then raise exception '少了函数 %，先不要跑，把这一行截图给 Claude', f; end if;
  end loop;
  if position('ownc' in pg_get_functiondef('public.inv_need(integer)'::regprocedure)) = 0 then raise exception '要先跑 setup_v9_l1_bom.sql'; end if;
  if not exists (select 1 from public.inv_items where id = 'uno') then raise exception '库存没有 UNO 这一样，先不要跑，把这一行截图给 Claude'; end if;
end $chk$;

-- ========== 1. 做成品时一起带走的专属零件（UNO）、交付时记下从哪里拿 ==========
do $col$
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'inv_items' and column_name = 'with_student') then
    alter table public.inv_items add column with_student boolean not null default false;
    update public.inv_items set with_student = true where id = 'uno';
  end if;
end $col$;
alter table public.inv_deliv add column if not exists src jsonb;

create or replace function public.inv_go(p_id text, p_on boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  update public.inv_items set with_student = coalesce(p_on, false), updated_at = now() where id = p_id;
  return jsonb_build_object('ok', found);
end $$;

-- 每一件的零件从哪里拿：own = 学生自己那个，occ = 这个作品预留的，其他从公共库存拿
create or replace function public._inv_src(p_lines jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l jsonb; y jsonb; out jsonb := '[]'; own jsonb; occ jsonb; used jsonb := '{}'; want int; got int; k text; a record; o record;
begin
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    own := '[]'; occ := '[]';
    if (l->>'ok')::boolean then
      for y in select * from jsonb_array_elements(l->'items') loop
        if (y->>'cons')::boolean then continue; end if;
        want := (y->>'qty')::int;
        if exists (select 1 from public.inv_items i where i.id = y->>'item' and i.with_student) then
          for a in select x.id, x.qty from public.inv_alloc x where x.student_id = (l->>'student')::uuid and x.item_id = y->>'item' and x.returned_at is null order by x.at loop
            exit when want <= 0;
            got := least(a.qty - coalesce((used->>a.id::text)::int, 0), want);
            if got > 0 then
              own := own || jsonb_build_array(jsonb_build_object('id', a.id, 'item', y->>'item', 'qty', got));
              used := used || jsonb_build_object(a.id::text, coalesce((used->>a.id::text)::int, 0) + got); want := want - got;
            end if;
          end loop;
        end if;
        if l->>'class' is not null and l->>'proj' is not null then
          for o in select x.id, x.items from public.inv_occ x where x.status = 'active' and x.class_id = (l->>'class')::uuid and x.proj_id = l->>'proj' order by x.at loop
            exit when want <= 0;
            k := o.id::text || '|' || (y->>'item');
            select coalesce(sum((z->>'qty')::int), 0) into got from jsonb_array_elements(o.items) z where z->>'item' = y->>'item';
            got := least(got - coalesce((used->>k)::int, 0), want);
            if got > 0 then
              occ := occ || jsonb_build_array(jsonb_build_object('id', o.id, 'item', y->>'item', 'qty', got));
              used := used || jsonb_build_object(k, coalesce((used->>k)::int, 0) + got); want := want - got;
            end if;
          end loop;
        end if;
      end loop;
    end if;
    out := out || jsonb_build_array(l || jsonb_build_object('src', jsonb_build_object('own', own, 'occ', occ)));
  end loop;
  return out;
end $$;

-- ========== 2. 预览 ==========
create or replace function public.inv_deliver_preview(p_rows jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare lines jsonb; agg jsonb;
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  select coalesce(jsonb_agg(public._inv_deliv_line(x)), '[]') into lines from jsonb_array_elements(coalesce(p_rows, '[]')) x;
  lines := public._inv_src(lines);
  select coalesce(jsonb_agg(jsonb_build_object('item', i.id, 'name', i.name, 'unit', i.unit, 'cons', i.cat = 'cons', 'counted', i.counted, 'active', i.active,
           'have', p.avail + s.own + s.occ, 'qty', i.qty, 'alloc', p.alloc, 'occ', p.occ, 'release', s.occ, 'own', s.own, 'go', i.with_student,
           'take', s.q, 'after', i.qty - s.q,
           'short', case when i.cat = 'cons' then 0 when not i.counted then null else greatest(s.q - (p.avail + s.own + s.occ), 0) end) order by i.sort), '[]')
    into agg
    from (select y->>'item' item, sum((y->>'qty')::int)::int q,
                 sum(coalesce((select sum((z->>'qty')::int) from jsonb_array_elements(l->'src'->'own') z where z->>'item' = y->>'item'), 0))::int own,
                 sum(coalesce((select sum((z->>'qty')::int) from jsonb_array_elements(l->'src'->'occ') z where z->>'item' = y->>'item'), 0))::int occ
            from jsonb_array_elements(lines) l, jsonb_array_elements(l->'items') y
           where (l->>'ok')::boolean group by 1) s
    join public.inv_items i on i.id = s.item
    join public._inv_pool() p on p.item_id = i.id;
  return jsonb_build_object('ok', true, 'lines', lines, 'items', agg,
    'blocked', exists (select 1 from jsonb_array_elements(agg) a where not (a->>'cons')::boolean and (not (a->>'counted')::boolean or (a->>'short')::int > 0)));
end $$;

-- ========== 3. 确认交付 ==========
create or replace function public.inv_deliver(p_req uuid, p_rows jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare x jsonb; l jsonb; y jsonb; z jsonb; it public.inv_items; did uuid; lines jsonb := '[]'; n int := 0; need record; pl record; al public.inv_alloc; oc public.inv_occ; own_n int := 0; refill int := 0; tail boolean;
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  if p_req is null then return jsonb_build_object('ok', false, 'error', '少了请求编号'); end if;
  perform pg_advisory_xact_lock(hashtext('inv_deliver'));
  if exists (select 1 from public.inv_deliv where req = p_req) then
    return jsonb_build_object('ok', true, 'again', true, 'n', (select count(*) from public.inv_deliv where req = p_req));
  end if;
  begin
    for x in select * from jsonb_array_elements(coalesce(p_rows, '[]')) loop
      l := public._inv_deliv_line(x);
      if not (l->>'ok')::boolean then raise exception '%', coalesce(l->>'name', '') || '：' || (l->>'problem'); end if;
      if (x ? 'items') and coalesce(trim(x->>'reason'), '') = '' then raise exception '%', coalesce(l->>'name', '') || '：数量跟标准清单不一样，要写原因'; end if;
      lines := lines || jsonb_build_array(l);
    end loop;
    if jsonb_array_length(lines) = 0 then raise exception '没有选要交付的'; end if;
    -- 先锁住要用的零件（发专属也会锁同一行），再决定从哪里拿
    perform 1 from public.inv_items i where i.id in (select e->>'item' from jsonb_array_elements(lines) l2, jsonb_array_elements(l2->'items') e) order by i.id for update;
    lines := public._inv_src(lines);
    for l in select * from jsonb_array_elements(lines) loop
      tail := exists (select 1 from public.takehome t where t.id = (l->>'th')::uuid and t.round = (select max(m.k) from public._fin_rounds(t.class_id, t.level) m where m.yr = t.year));   -- 年底最后一次：不用补发
      for z in select * from jsonb_array_elements(l->'src'->'own') loop
        select * into al from public.inv_alloc where id = (z->>'id')::uuid and returned_at is null for update;
        if al.id is null or al.qty < (z->>'qty')::int then raise exception '刚刚有人改过专属零件，重新按一次「预览」'; end if;
        if al.qty = (z->>'qty')::int then update public.inv_alloc set returned_at = now(), note = '随作品带回家：' || coalesce(l->>'proj_name', '') where id = al.id;
        else update public.inv_alloc set qty = qty - (z->>'qty')::int where id = al.id; end if;
        own_n := own_n + (z->>'qty')::int; if not tail then refill := refill + (z->>'qty')::int; end if;
      end loop;
      for z in select * from jsonb_array_elements(l->'src'->'occ') loop
        select * into oc from public.inv_occ where id = (z->>'id')::uuid and status = 'active' for update;
        if oc.id is null then raise exception '刚刚有人改过占用，重新按一次「预览」'; end if;
        perform public._inv_occ_take(oc.id, z->>'item', (z->>'qty')::int);
      end loop;
    end loop;
    for need in
      select e->>'item' item, sum((e->>'qty')::int) q
        from jsonb_array_elements(lines) l2, jsonb_array_elements(l2->'items') e where not (e->>'cons')::boolean group by 1 order by 1
    loop
      select * into it from public.inv_items where id = need.item;
      if not it.counted then raise exception '%', it.name || ' 还没点过货，不知道够不够。先点货。'; end if;
      select * into pl from public._inv_pool() p where p.item_id = it.id;
      if pl.avail < need.q then raise exception '%', it.name || ' 不够：要 ' || need.q || '，可用只有 ' || pl.avail || case when pl.alloc + pl.occ > 0 then '（实物 ' || pl.qty || '，别人的专属 ' || pl.alloc || '，占用 ' || pl.occ || '）' else '' end; end if;
    end loop;
    for l in select * from jsonb_array_elements(lines) loop
      insert into public.inv_deliv (req, kind, takehome_id, student_id, student_name, class_id, proj_id, proj_name, level, week, proj_version, items, reason, src)
      values (p_req, l->>'kind', (l->>'th')::uuid, (l->>'student')::uuid, coalesce(l->>'name', ''), (l->>'class')::uuid, l->>'proj', coalesce(l->>'proj_name', ''),
              coalesce(l->>'level', ''), coalesce(l->>'week', ''), (l->>'proj_version')::int, l->'items', coalesce(l->>'reason', ''), l->'src')
      returning id into did;
      for y in select * from jsonb_array_elements(l->'items') loop
        if (y->>'cons')::boolean then continue; end if;
        update public.inv_items set qty = qty - (y->>'qty')::int, updated_at = now() where id = y->>'item' returning * into it;
        insert into public.inv_log (item_id, item_name, delta, kind, note, takehome_id, student_name, delivery_id, qty_before, qty_after)
        values (it.id, it.name, -(y->>'qty')::int, 'deliver', coalesce(l->>'level', '') || ' ' || coalesce(l->>'proj_name', '') || case when l->>'kind' = 'gift' then '（赠送）' else '' end
                || case when exists (select 1 from jsonb_array_elements(l->'src'->'own') o where o->>'item' = it.id) then ' · 带走自己那块' else '' end
                || case when coalesce(l->>'reason', '') <> '' then ' · 调整：' || (l->>'reason') else '' end,
                (l->>'th')::uuid, coalesce(l->>'name', ''), did, it.qty + (y->>'qty')::int, it.qty);
      end loop;
      n := n + 1;
    end loop;
  exception
    when unique_violation then return jsonb_build_object('ok', false, 'error', '有一件刚刚已经交付过了，重新整理再看');
    when raise_exception then return jsonb_build_object('ok', false, 'error', sqlerrm);
  end;
  return jsonb_build_object('ok', true, 'n', n, 'own', own_n, 'refill', refill);
end $$;

-- ========== 4. 撤销：登记错误 = 全部放回原来的地方；实物退回 = 放回公共库存 ==========
create or replace function public.inv_deliver_undo(p_id uuid, p_kind text, p_note text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d public.inv_deliv; y jsonb; z jsonb; it public.inv_items; al public.inv_alloc; oc public.inv_occ; own_ok int := 0; own_no int := 0; occ_ok int := 0; occ_no int := 0; its jsonb; hit boolean;
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  if p_kind not in ('error', 'returned') then return jsonb_build_object('ok', false, 'error', '要选「登记错误」还是「实物退回」'); end if;
  perform pg_advisory_xact_lock(hashtext('inv_deliver'));
  select * into d from public.inv_deliv where id = p_id for update;
  if d.id is null then return jsonb_build_object('ok', false, 'error', '找不到这次交付'); end if;
  if d.status = 'undone' then return jsonb_build_object('ok', false, 'error', '这次交付已经撤销过了'); end if;
  for y in select * from jsonb_array_elements(d.items) loop
    if coalesce((y->>'cons')::boolean, false) or y->>'item' is null then continue; end if;
    update public.inv_items set qty = qty + (y->>'qty')::int, updated_at = now() where id = y->>'item' returning * into it;
    if it.id is not null then
      insert into public.inv_log (item_id, item_name, delta, kind, note, takehome_id, student_name, delivery_id, qty_before, qty_after)
      values (it.id, it.name, (y->>'qty')::int, 'deliver_undo', case when p_kind = 'error' then '撤销交付（登记错误）' else '实物退回' end || case when coalesce(p_note, '') <> '' then '：' || p_note else '' end,
              d.takehome_id, d.student_name, d.id, it.qty - (y->>'qty')::int, it.qty);
    end if;
  end loop;
  if p_kind = 'error' and d.src is not null then
    for z in select * from jsonb_array_elements(coalesce(d.src->'own', '[]')) loop
      select * into al from public.inv_alloc where id = (z->>'id')::uuid for update;
      if al.id is null then own_no := own_no + (z->>'qty')::int;
      elsif al.returned_at is null then update public.inv_alloc set qty = qty + (z->>'qty')::int where id = al.id; own_ok := own_ok + (z->>'qty')::int;
      elsif exists (select 1 from public.inv_alloc b where b.student_id = al.student_id and b.item_id = al.item_id and b.returned_at is null) then own_no := own_no + (z->>'qty')::int;   -- 已经补发新的了
      else update public.inv_alloc set returned_at = null, note = '' where id = al.id; own_ok := own_ok + (z->>'qty')::int; end if;
    end loop;
    for z in select * from jsonb_array_elements(coalesce(d.src->'occ', '[]')) loop
      select * into oc from public.inv_occ where id = (z->>'id')::uuid for update;
      if oc.id is null then occ_no := occ_no + (z->>'qty')::int; continue; end if;
      hit := false; its := '[]';
      for y in select * from jsonb_array_elements(oc.items) loop
        if y->>'item' = z->>'item' and not hit then its := its || jsonb_build_array(jsonb_build_object('item', y->>'item', 'qty', (y->>'qty')::int + (z->>'qty')::int)); hit := true;
        else its := its || jsonb_build_array(y); end if;
      end loop;
      if not hit then its := its || jsonb_build_array(jsonb_build_object('item', z->>'item', 'qty', (z->>'qty')::int)); end if;
      update public.inv_occ set items = its, status = 'active', released_at = null where id = oc.id; occ_ok := occ_ok + (z->>'qty')::int;
      insert into public.inv_log (item_id, item_name, delta, kind, note)
      select z->>'item', i.name, 0, 'occ', oc.class_name || ' 撤销交付，占用放回 ' || (z->>'qty') || ' 个：' || oc.label from public.inv_items i where i.id = z->>'item';
    end loop;
  end if;
  update public.inv_deliv set status = 'undone', undo_kind = p_kind, undo_note = coalesce(p_note, ''), undone_at = now() where id = p_id;
  return jsonb_build_object('ok', true, 'own', own_ok, 'own_no', own_no, 'occ', occ_ok, 'occ_no', occ_no, 'old', d.src is null);
end $$;

-- ========== 5. 跨课保留：看到窗口外的下一堂 ==========
do $sw$
declare a text; b text;
begin
  select pg_get_functiondef('public.inv_need(integer)'::regprocedure) into a;
  if position('p_days + 42' in a) = 0 then
    b := replace(a, 'from public._inv_events(p_days) e)', 'from public._inv_events(p_days + 42) e)');
    if b = a then raise exception 'inv_need（1）跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    a := b; b := replace(a, 'where e.d >= (now() at time zone ''Asia/Kuala_Lumpur'')::date and', 'where e.d >= public.today_myt() and e.d <= public.today_myt() + p_days and');
    if b = a then raise exception 'inv_need（2）跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
  select pg_get_functiondef('public._inv_events(integer)'::regprocedure) into a;
  if position('today date := (now() at time zone' in a) > 0 then execute replace(a, '(now() at time zone ''Asia/Kuala_Lumpur'')::date', 'public.today_myt()'); end if;
end $sw$;

-- 上课每人一份的总数（不管发了没有）：备品照这个算
create or replace function public._inv_base(p_days integer)
returns table(item_id text, n integer) language sql stable security definer set search_path = public as $$
  select i.id, greatest(coalesce((select sum(z.q) from (
    select e.class_id, b.item_id, max(b.qty * e.n) q
      from public._inv_events(p_days) e join public.inv_bom b on b.level = e.level and b.week = e.week join public.inv_items i on i.id = b.item_id
     where e.d >= public.today_myt() and e.d <= public.today_myt() + p_days and i.active and i.cat <> 'cons' and i.share = 'own' group by 1, 2) z where z.item_id = i.id), 0),
    coalesce((select sum(a.qty) from public.inv_alloc a where a.item_id = i.id and a.returned_at is null), 0))::int
    from public.inv_items i where i.share = 'own' and i.active and i.cat <> 'cons';
$$;

-- ========== 6. 采购 ==========
create or replace function public.inv_purchase(p_days integer default 14)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare today date := public.today_myt(); teach jsonb; deliv jsonb; refill jsonb; base jsonb; rows_ jsonb; unk int; later int; far int; fard date; fins jsonb; fp jsonb;
begin
  if not public.is_teacher() then raise exception '要先登入老师账号'; end if;
  p_days := least(greatest(coalesce(p_days, 14), 7), 120);
  with th as (   -- 学生已确定、还没交付的；日期 = 那一次成品化的第一堂
    select t.id, t.student_id sid, t.level, t.week, t.round, t.year, coalesce(r.start, t.date) dd,
           coalesce(t.round = (select max(m.k) from public._fin_rounds(t.class_id, t.level) m where m.yr = t.year), false) tail,
           (select p.id from public.inv_proj p where p.level = t.level and t.week = any (p.weeks) and p.status <> 'off' order by (p.status = 'ok') desc limit 1) pid
      from public.takehome t left join lateral (select f.start from public._fin_rounds(t.class_id, t.level) f where f.yr = t.year and f.k = t.round limit 1) r on true
     where t.choice in ('now', 'picked') and not exists (select 1 from public.inv_deliv d where d.takehome_id = t.id and d.status = 'done')
  ), gifts as (
    select distinct p.id pid, s.id sid
      from public.inv_proj p join public._inv_events(p_days) e on e.level = p.level and e.week = any (p.weeks)
      join public.students s on s.class_id = e.class_id and s.left_at is null
     where p.gift and p.status = 'ok' and e.d <= today + p_days
       and not exists (select 1 from public.inv_deliv d where d.student_id = s.id and d.proj_id = p.id and d.kind = 'gift' and d.status = 'done')
  ), raw as (
    select th.sid, pi.item_id, pi.qty, th.tail from th join public.inv_proj p on p.id = th.pid and p.status = 'ok' join public.inv_proj_items pi on pi.proj_id = p.id where th.dd is null or th.dd <= today + p_days
    union all
    select g.sid, pi.item_id, pi.qty, false from gifts g join public.inv_proj_items pi on pi.proj_id = g.pid
  ), per as (   -- 会带走自己那块的零件：不用另外准备；交付后要补发一块给他，年底最后一次不用补
    select r.item_id, r.sid, sum(r.qty)::int q, bool_or(r.tail) tail, i.with_student go,
           coalesce((select sum(a.qty) from public.inv_alloc a where a.student_id = r.sid and a.item_id = r.item_id and a.returned_at is null), 0)::int own
      from raw r join public.inv_items i on i.id = r.item_id group by 1, 2, 5
  )
  select coalesce(jsonb_object_agg(item_id, q), '{}'), coalesce(jsonb_object_agg(item_id, rf), '{}') into deliv, refill
    from (select item_id, sum(case when go then greatest(q - own, 0) else q end)::int q, sum(case when go and not tail then least(q, own) else 0 end)::int rf from per group by 1) z;
  select count(*) filter (where w.known = false and (w.dd is null or w.dd <= today + p_days)), count(*) filter (where w.dd > today + p_days), min(w.dd) filter (where w.dd > today + p_days) into unk, far, fard
    from (select exists (select 1 from public.inv_proj p where p.level = t.level and t.week = any (p.weeks) and p.status in ('ok', 'nomat')) known,
                 coalesce((select f.start from public._fin_rounds(t.class_id, t.level) f where f.yr = t.year and f.k = t.round limit 1), t.date) dd
            from public.takehome t where t.choice in ('now', 'picked') and not exists (select 1 from public.inv_deliv d where d.takehome_id = t.id and d.status = 'done')) w;
  select count(*) into later from public.takehome t where t.choice = 'later';
  select coalesce(jsonb_object_agg(n.item_id, jsonb_build_object('need', n.need, 'cls', n.cls, 'week', n.week, 'd', n.d, 'held', n.held)), '{}') into teach from public.inv_need(p_days) n;
  select coalesce(jsonb_object_agg(b.item_id, b.n), '{}') into base from public._inv_base(p_days) b;
  select coalesce(jsonb_agg(to_jsonb(q) || jsonb_build_object('target', q.teach + q.spare_n + q.deliv + q.refill,
           'buy', case when not q.counted then null else greatest(q.teach + q.spare_n + q.deliv + q.refill - q.avail, 0) end) order by q.sort), '[]')
    into rows_
    from (select i.id item, i.name, i.spec, i.unit, i.cat, i.price, i.url, i.spare_pct spare, i.counted, i.qty, p.alloc, p.occ, p.avail, i.sort,
                 coalesce((teach->i.id->>'need')::int, 0) teach, teach->i.id teach_at, coalesce((deliv->>i.id)::int, 0) deliv, coalesce((refill->>i.id)::int, 0) refill,
                 ceil(greatest(coalesce((base->>i.id)::int, 0), coalesce((teach->i.id->>'need')::int, 0)) * i.spare_pct / 100.0)::int spare_n
            from public.inv_items i join public._inv_pool() p on p.item_id = i.id
           where i.active and i.cat <> 'cons' and (teach ? i.id or deliv ? i.id or base ? i.id)) q
   where q.teach + q.spare_n + q.deliv + q.refill > 0;
  select value into fp from public.app_settings where key = 'finishing_plan';
  select coalesce(jsonb_agg(d order by d), '[]') into fins
    from (select coalesce((j.v->'prep'->>e.x)::date, e.x::date) d from jsonb_each(coalesce(fp, '{}')) j(k, v), jsonb_array_elements_text(j.v->'days') e(x)) z where d >= today and d <= today + 120;
  return jsonb_build_object('ok', true, 'days', p_days, 'today', today, 'rows', rows_, 'unknown_proj', unk, 'later', later, 'far', far, 'far_day', fard, 'fins', fins);
end $$;

-- ========== 7. 提醒：赠送作品 3 个星期前就叫；没点货的也算进去 ==========
do $al$
declare a text; b text;
begin
  select pg_get_functiondef('public.inv_alerts()'::regprocedure) into a;
  if position('gift_d' in a) = 0 then
    a := replace(a, '(now() at time zone ''Asia/Kuala_Lumpur'')::date', 'public.today_myt()');
    b := replace(a, 'last_ok date; daily boolean;', 'last_ok date; daily boolean; gift_d date; gift_n text; gift_buy int := 0; gift_unc jsonb := ''[]'';');
    if b = a then raise exception 'inv_alerts（1）跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    a := b;
    b := replace(a, '  select (value #>> ''{}'')::date into last_ok', '  select e.d, e.week || '' '' || p.name into gift_d, gift_n
    from public._inv_events(21) e join public.inv_proj p on p.level = e.level and e.week = any (p.weeks) and p.gift and p.status = ''ok''
   where e.d >= today and exists (select 1 from public.students s where s.class_id = e.class_id and s.left_at is null
           and not exists (select 1 from public.inv_deliv d where d.student_id = s.id and d.proj_id = p.id and d.kind = ''gift'' and d.status = ''done''))
   order by e.d limit 1;
  if gift_d is not null then
    pu := public.inv_purchase(gift_d - today);
    select count(*) filter (where (r->>''buy'')::int > 0), coalesce(jsonb_agg(r->>''name'' order by (r->>''sort'')::int) filter (where not (r->>''counted'')::boolean), ''[]'') into gift_buy, gift_unc
      from jsonb_array_elements(pu->''rows'') r where (r->>''deliv'')::int + (r->>''refill'')::int > 0;
  end if;
  select (value #>> ''{}'')::date into last_ok');
    if b = a then raise exception 'inv_alerts（2）跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    a := b;
    b := replace(a, '+ case when buy > 0 then 1 else 0 end', '+ case when buy > 0 then 1 else 0 end + case when gift_buy > 0 or jsonb_array_length(gift_unc) > 0 then 1 else 0 end');
    if b = a then raise exception 'inv_alerts（3）跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    a := b;
    b := replace(a, '''fin'', fin, ''buy'', buy,', '''fin'', fin, ''buy'', buy, ''gift'', case when gift_d is null then null else jsonb_build_object(''d'', gift_d, ''name'', gift_n, ''buy'', gift_buy, ''uncounted'', gift_unc) end,');
    if b = a then raise exception 'inv_alerts（4）跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
end $al$;

-- ========== 8. 按钮、RGB 两班共用（2026-12-31 决定；只改一次，之后自己在 App 改的不会被盖掉） ==========
do $sh$
begin
  if not exists (select 1 from public.app_settings where key = 'v252_share') then
    insert into public.app_settings (key, value) select 'v252_share', coalesce(jsonb_object_agg(id, share), '{}'::jsonb) from public.inv_items where id in ('btn', 'rgb');
    update public.inv_items set share = 'shared', updated_at = now() where id in ('btn', 'rgb') and share is distinct from 'shared'
       and not exists (select 1 from public.inv_alloc a where a.item_id = inv_items.id and a.returned_at is null);
  end if;
end $sh$;

revoke all on function public._inv_src(jsonb), public._inv_base(integer) from public, anon, authenticated;
revoke all on function public.inv_go(text, boolean) from public, anon;
grant execute on function public.inv_go(text, boolean) to authenticated;

-- ========== 结果 ==========
select n as "项目", r as "结果" from (
  select 1 o, '带回家用学生自己那块' n, case when (select with_student from public.inv_items where id = 'uno') then '✅' else '❌ 截图给 Claude' end r
  union all select 2, '撤销会放回原来的地方', case when position('own_no' in pg_get_functiondef('public.inv_deliver_undo(uuid, text, text)'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end
  union all select 3, '采购分开算补发和备用', case when position('refill' in pg_get_functiondef('public.inv_purchase(integer)'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end
  union all select 4, '赠送作品提早提醒', case when position('gift_d' in pg_get_functiondef('public.inv_alerts()'::regprocedure)) > 0 then '✅' else '❌ 截图给 Claude' end
  union all select 10 + row_number() over (order by i.sort), i.name, case i.share when 'shared' then '两班共用' when 'own' then case when i.with_student then '个人专属，做成品时带走' else '个人专属' end when 'na' then '做成品用' else '没设' end
              || '，实物 ' || case when i.counted then i.qty::text else '没点货' end || '，专属 ' || p.alloc || '，占用 ' || p.occ || '，可用 ' || case when i.counted then p.avail::text else '?' end
              from public.inv_items i join public._inv_pool() p on p.item_id = i.id where i.cat <> 'cons' and (i.id in ('uno', 'bb', 'btn', 'rgb') or i.id in (select pi.item_id from public.inv_proj_items pi join public.inv_proj pr on pr.id = pi.proj_id where pr.level = 'L1' and pr.gift and pr.status = 'ok'))) x order by o;
