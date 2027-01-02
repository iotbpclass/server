-- v258：器材费清单（一人一年一笔，打勾记日期时间）。只有老师看得到。可以重复跑，不会清掉已经打的勾
create table if not exists public.equip_fees (
  student_id uuid not null references public.students(id) on delete cascade,
  year integer not null check (year between 2026 and 2100),
  amount integer not null default 300 check (amount between 0 and 9999),
  paid_at timestamptz,                         -- 空的 = 还没付
  updated_at timestamptz not null default now(),
  primary key (student_id, year));
alter table public.equip_fees enable row level security;
drop policy if exists teacher_all on public.equip_fees;
create policy teacher_all on public.equip_fees to authenticated using (public.is_teacher()) with check (public.is_teacher());
revoke all on public.equip_fees from anon, authenticated;
grant select, insert, update, delete on public.equip_fees to authenticated;

select '器材费清单' as "项目", '✅ 可以用了，现在有 ' || count(paid_at) || ' 个人打了勾' as "结果" from public.equip_fees;
