"use strict";
/* =================================================================
   V9.1（2026-12-28）只下载有变的
   以前：老师画面每 20 秒把全年的提交和进度整份重新下载（一年后每次约 1.3 MB，免费版一个月只有 5 GB）
   现在：第一次整份拿；之后只拿「上次之后改过的」，再对一下总笔数 ——
     · 笔数对得上 → 完成
     · 对不上（有人删掉了）→ 只拿编号清单，把不在的拿掉；还是对不上就整份重拿
   每 30 分钟，或老师按「刷新」，照样整份重拿一次当保险。不用跑 SQL（updated_at 资料库本来就会自己盖）。
   ================================================================= */
var DLT = {};   // 表 → { who, rows: Map(编号 → 那一笔), max: 最新的 updated_at, maxAt: 什么时候看到它的, calm: 这个 max 已经确认过, full: 上次整份拿的时间, chain }
var DLT_PK = { submissions: ["id"], progress: ["student_id", "week"], takehome: ["id"] };
var DLT_FULL_MS = 30 * 60 * 1000;   // 多久整份重拿一次
var DLT_LAP_MS = 2 * 60 * 1000;     // 往回多拿 2 分钟：刚好同时存的那几笔才不会漏。过了 2 分钟都没有更新的，就不用再往回拿（不然一次改很多笔，会一直重复下载）

function dltReset() { DLT = {}; }
function dltKey(pk, r) { return pk.map(function (k) { return r[k]; }).join("|"); }
// 给画面用的是复本：画面上先改了、但没存成功的，下一次更新会变回资料库的样子
function dltCopy(r) {
  var o = {};
  Object.keys(r).forEach(function (k) { var v = r[k]; o[k] = v && typeof v === "object" ? JSON.parse(JSON.stringify(v)) : v; });
  return o;
}
async function dltPages(table, cols, since, op) {
  var out = [], from = 0, pk = DLT_PK[table];
  for (;;) {
    var q = sb.from(table).select(cols); if (since) q = q[op || "gte"]("updated_at", since);
    pk.forEach(function (k) { q = q.order(k, { ascending: true }); });   // 用编号排：翻页时不会漏掉或重复
    var r = await q.range(from, from + 999);
    if (r.error) throw r.error;
    out = out.concat(r.data || []);
    if (!r.data || r.data.length < 1000) return out;
    from += 1000;
  }
}
async function dltCount(table) {
  var r = await sb.from(table).select(DLT_PK[table][0], { count: "exact", head: true });
  if (r.error) throw r.error;
  return typeof r.count === "number" ? r.count : -1;
}
function dltPut(c, pk, rows) {
  rows.forEach(function (r) {
    var k = dltKey(pk, r), old = c.rows.get(k);
    if (old && String(old.updated_at) > String(r.updated_at)) return;   // 比较慢才回来的旧资料，不要盖掉新的
    c.rows.set(k, r);
    if (!c.max || String(r.updated_at) > c.max) { c.max = String(r.updated_at); c.maxAt = Date.now(); }
  });
}
async function dltFull(table, cols, c) {
  var pk = DLT_PK[table], rows = await dltPages(table, cols, null);
  c.rows = new Map(); c.max = null; c.calm = null; dltPut(c, pk, rows); c.full = Date.now();
}
async function dltRun(table, cols, c) {
  var pk = DLT_PK[table];
  if (!c.full || !c.max || Date.now() - c.full > DLT_FULL_MS) return dltFull(table, cols, c);
  if (Date.now() - Date.parse(c.max) > 60 * 60 * 1000) c.calm = c.max;   // 最新的一笔都是一小时前的了 → 不用往回拿
  var calm = c.calm === c.max, was = c.max, late = Date.now() - c.maxAt > DLT_LAP_MS;
  var r = await Promise.all([calm ? dltPages(table, cols, c.max, "gt") : dltPages(table, cols, new Date(Date.parse(c.max) - DLT_LAP_MS).toISOString()), dltCount(table)]);
  dltPut(c, pk, r[0]);
  if (late && c.max === was) c.calm = was;   // 这次往回拿是在 2 分钟之后做的，也没有更新的 → 这一刻之前的都齐了
  if (c.rows.size === r[1]) return;
  var ids = await dltPages(table, pk.join(","), null), has = {}, miss = false;
  ids.forEach(function (x) { var k = dltKey(pk, x); has[k] = 1; if (!c.rows.has(k)) miss = true; });
  if (miss) return dltFull(table, cols, c);
  Array.from(c.rows.keys()).forEach(function (k) { if (!has[k]) c.rows.delete(k); });
}
// 回传整张表（跟以前 fetchAll 一样），只是传输的少。同一张表排队做，不会互相盖
async function fetchLive(table, cols) {
  var who = (ME && ME.id) || "t", c = DLT[table];
  if (!c || c.who !== who) c = DLT[table] = { who: who, rows: new Map(), max: null, full: 0, chain: Promise.resolve() };
  var job = c.chain.then(function () { return dltRun(table, cols, c); });
  c.chain = job.catch(function () {});
  await job;
  return Array.from(c.rows.values()).map(dltCopy);
}
function dltBy(k, desc) {   // 时间一样的，用编号决定先后，每次次序都一样
  return function (a, b) {
    var x = String(a[k]), y = String(b[k]), r = x < y ? -1 : x > y ? 1 : 0;
    if (r && desc) r = -r;
    return r || (String(a.id) < String(b.id) ? -1 : 1);
  };
}
async function liveSubs() { return (await fetchLive("submissions", SUB_COLS)).sort(dltBy("created_at", true)); }
async function liveProgress() { return fetchLive("progress", "*"); }
async function liveTakehome() { return (await fetchLive("takehome", "*")).sort(dltBy("created_at", false)); }
