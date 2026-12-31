-- v253：库存的「计划」跟着 BOM 自动算（可以重复跑）
-- 先跑过 setup_v9_deliver.sql

do $chk$
declare f text;
begin
  foreach f in array array['_class_plan', '_fin_rounds', '_inv_hold_span', '_inv_events', 'today_myt', 'inv_data', '_inv_src'] loop
    if not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = f) then raise exception '少了函数 %，先不要跑，把这一行截图给 Claude', f; end if;
  end loop;
end $chk$;

-- 今年一共要几个 = 上课（同一时间最多）+ 备用 + 赠送 + 带回家
-- 带回家：选了的照那件的清单；还没选的，只算「选哪一件都一定要」的（例如 UNO）
create or replace function public._inv_year()
returns table(item_id text, teach integer, spare integer, gift integer, home integer, open_n integer, total integer)
language sql stable security definer set search_path = public as $$
  with y as (select make_date(extract(year from public.today_myt())::int, 1, 1) a, make_date(extract(year from public.today_myt())::int, 12, 31) b),
  cl as (
    select c.id, c.level, c.t_start, (select count(*) from public.students s where s.class_id = c.id and s.left_at is null)::int n
      from public.classes c where not c.archived and not coalesce(c.demo, false) and coalesce(c.auto, false) and c.first_day is not null and c.t_start is not null
  ),
  ev as (
    select cl.id cid, cl.level, p.d, coalesce(p.t_start, cl.t_start)::text t, p.week, cl.n, row_number() over (partition by cl.id order by p.d) k
      from y, cl cross join lateral public._class_plan(cl.id, y.b) p
     where cl.n > 0 and p.kind = 'lesson' and p.week is not null and p.d between y.a and y.b
  ),
  it as (select i.id, i.share, i.with_student, coalesce(i.spare_pct, 20) pct from public.inv_items i where i.active and i.cat <> 'cons'),
  use as (select e.*, b.item_id, (b.qty * e.n)::int q, it.share from ev e join public.inv_bom b on b.level = e.level and b.week = e.week join it on it.id = b.item_id where b.qty > 0),
  held as (   -- 两班共用的：前后两堂同一个作品，中间还装着
    select a.cid, a.d d1, a.t t1, b.d d2, b.t t2, x.item_id, least(x.q, z.q) q
      from ev a join ev b on b.cid = a.cid and b.k = a.k + 1 and public._inv_hold_span(a.level, a.week, b.week)
      join use x on x.cid = a.cid and x.k = a.k join use z on z.cid = b.cid and z.k = b.k and z.item_id = x.item_id
     where x.share is distinct from 'own'
  ),
  t1 as (
    select m.item_id, sum(m.q)::int q from (select u.cid, u.item_id, max(u.q) q from use u where u.share = 'own' group by 1, 2) m group by 1
    union all
    select u.item_id, max(u.q + coalesce((select sum(h.q) from held h where h.item_id = u.item_id and h.cid <> u.cid and (h.d1, h.t1) < (u.d, u.t) and (u.d, u.t) < (h.d2, h.t2)), 0))::int
      from use u where u.share is distinct from 'own' group by 1
  ),
  g1 as (
    select pi.item_id, sum(pi.qty * cl.n)::int q
      from public.inv_proj p join cl on cl.level = p.level join public.inv_proj_items pi on pi.proj_id = p.id
     where p.gift and p.status = 'ok' and exists (select 1 from ev where ev.cid = cl.id and ev.week = any (p.weeks)) group by 1
  ),
  rd as (
    select cl.id cid, cl.level, r.k, r.start, r.yr, r.k = max(r.k) over (partition by cl.id) tail
      from y, cl cross join lateral public._fin_rounds(cl.id, cl.level) r where cl.n > 0 and r.yr = extract(year from y.a)::text and r.day >= (select min(ev.d) from ev where ev.cid = cl.id)
  ),
  sr as (select rd.*, s.id sid from rd join public.students s on s.class_id = rd.cid and s.left_at is null),
  pk as (   -- 选好的
    select sr.sid, sr.k, sr.tail, th.id tid,
           (select p.id from public.inv_proj p where p.level = th.level and th.week = any (p.weeks) and p.status <> 'off' order by (p.status = 'ok') desc limit 1) pid
      from sr join public.takehome th on th.student_id = sr.sid and th.year = sr.yr and th.round = sr.k and th.choice in ('now', 'picked')
  ),
  cd as (   -- 还没选的可以选哪几件（那次之前教完的）
    select rd.cid, rd.k, p.id pid from rd join public.inv_proj p on p.level = rd.level and not p.gift and p.status not in ('off', 'nomat')
     where exists (select 1 from public.inv_proj_items pi where pi.proj_id = p.id)
       and exists (select 1 from ev where ev.cid = rd.cid and ev.week = any (p.weeks))
       and not exists (select 1 from ev where ev.cid = rd.cid and ev.week = any (p.weeks) and ev.d >= rd.start)
  ),
  mn as (
    select cd.cid, cd.k, pi.item_id, min(pi.qty)::int q from cd join public.inv_proj_items pi on pi.proj_id = cd.pid group by 1, 2, 3
    having count(*) = (select count(*) from cd c2 where c2.cid = cd.cid and c2.k = cd.k)
  ),
  op as (select sr.* from sr where not exists (select 1 from pk where pk.sid = sr.sid and pk.k = sr.k)),
  h0 as (
    select pk.sid, pk.k, pk.tail, pi.item_id, sum(pi.qty)::int q from pk join public.inv_proj_items pi on pi.proj_id = pk.pid group by 1, 2, 3, 4
    union all
    select op.sid, op.k, op.tail, mn.item_id, mn.q from op join mn on mn.cid = op.cid and mn.k = op.k
  ),
  h1 as (   -- 带走自己那块的（UNO）：带走后要补发，年底最后一次不用
    select h0.item_id, sum(case when it.with_student and h0.tail then greatest(h0.q - 1, 0) else h0.q end)::int q from h0 join it on it.id = h0.item_id group by 1
  )
  select it.id, coalesce(t1.q, 0), ceil(coalesce(t1.q, 0) * it.pct / 100.0)::int, coalesce(g1.q, 0), coalesce(h1.q, 0), (select count(*) from op)::int,
         coalesce(t1.q, 0) + ceil(coalesce(t1.q, 0) * it.pct / 100.0)::int + coalesce(g1.q, 0) + coalesce(h1.q, 0)
    from it left join t1 on t1.item_id = it.id left join g1 on g1.item_id = it.id left join h1 on h1.item_id = it.id
   where t1.q is not null or g1.q is not null or h1.q is not null;
$$;
revoke all on function public._inv_year() from public, anon, authenticated;

do $sw$
declare a text; b text;
begin
  select pg_get_functiondef('public.inv_data()'::regprocedure) into a;
  if position('_inv_year' in a) = 0 then
    b := replace(a, '''alerts'', public.inv_alerts());', '''plan'', coalesce((select jsonb_object_agg(y.item_id, to_jsonb(y) - ''item_id'') from public._inv_year() y), ''{}''),
    ''gift_next'', (select jsonb_build_object(''d'', e.d, ''name'', e.week || '' '' || p.name)
                    from public._inv_events(120) e join public.inv_proj p on p.level = e.level and e.week = any (p.weeks) and p.gift and p.status = ''ok''
                   where e.d >= public.today_myt() and exists (select 1 from public.students s where s.class_id = e.class_id and s.left_at is null
                           and not exists (select 1 from public.inv_deliv d where d.student_id = s.id and d.proj_id = p.id and d.kind = ''gift'' and d.status = ''done''))
                   order by e.d limit 1),
    ''alerts'', public.inv_alerts());');
    if b = a then raise exception 'inv_data 跟预期不一样，先不要跑，把这一行截图给 Claude'; end if;
    execute b;
  end if;
end $sw$;

-- ========== 结果：新的计划 ==========
select i.name as "零件", y.total as "今年一共要", y.teach as "上课", y.spare as "备用", y.gift as "W4 赠送", y.home as "带回家", i.plan_qty as "旧计划",
       case when i.counted then i.qty::text else '没点货' end as "现在有"
  from public._inv_year() y join public.inv_items i on i.id = y.item_id order by i.sort, i.name;
