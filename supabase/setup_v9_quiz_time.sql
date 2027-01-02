-- 当堂问答 Boss 战：每题 45 秒（以前选择 20 秒、填空 30 秒）。题目和题数不变，可以重复跑
create or replace function public.battle_limit(q jsonb) returns integer language sql immutable as $$ select 45 $$;

select '每题几秒' as "项目", '选择 ' || public.battle_limit('{"type":"mc"}') || ' / 填空 ' || public.battle_limit('{"type":"fill"}') as "结果";
