/* 自动工程实作课 · 成品化作品：学生自己选、第一堂前 14 天锁定（setup_v9_finish.sql）
   学生：随时进「带回家」选这一次成品化要带的作品（1 件），锁定前可以改；上一次锁定后可以先选下一次
   老师：不用开关；带回家页看每一次谁选了、谁没选（锁定了还没选 → 红点，帮他选）、成品化过了谁还没交付 */

var TR = { s: null, sAt: 0, t: null, tAt: 0 };
var TR_GIFT_FALLBACK = {};

function trMD(d) { d = String(d || ""); return d.slice(5, 7).replace(/^0/, "") + "/" + d.slice(8, 10).replace(/^0/, ""); }
function trDay(d) { d = String(d || ""); var m = Number(d.slice(5, 7)), x = Number(d.slice(8, 10)); return LANG === "en" ? x + " " + ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][m - 1] : m + "月" + x + "日"; }   // 学生页用：3/6 会看成 6 月 3 日
function trWD(d) { if (LANG === "en") return ""; return "（星期" + ["日", "一", "二", "三", "四", "五", "六"][new Date(String(d) + "T12:00:00Z").getUTCDay()] + "）"; }
function trPrev(d) { var x = new Date(String(d) + "T12:00:00Z"); x.setUTCDate(x.getUTCDate() - 1); return x.toISOString().slice(0, 10); }   // 锁定前一天 = 最后可以改的那天
function trLastDay(d) { return trDay(trPrev(d)); }
function trWhen(x) { return x.start && x.start !== x.day ? (LANG === "en" ? trDay(x.start) + " + " + trDay(x.day) : trDay(x.start) + " ＋ " + trDay(x.day)) : trDay(x.day); }
function trT(zh, en) { return LANG === "en" ? en : zh; }

// 课程表里的作品（同名连续周合成一个），只要「作品」那几周
function trWorks(level) {
  var c = (typeof CURR !== "undefined" && CURR[level]) || null, out = [];
  if (!c || !c.works) return out;
  c.works.forEach(function (w, i) {
    var nm = String(w || "").trim(), kind = (c.kinds || [])[i];
    if (!nm || (kind && kind !== "作品")) return;
    nm = nm.replace(/（.*?）|\(.*?\)/g, "").trim() || nm;
    var wk = "W" + (i + 1), last = out[out.length - 1];
    if (last && last.name === nm && parseInt(last.weeks[last.weeks.length - 1].slice(1), 10) === i) last.weeks.push(wk);
    else out.push({ name: nm, weeks: [wk] });
  });
  return out;
}
function trLast(p) { return p.weeks[p.weeks.length - 1]; }
function trWn(w) { return parseInt(String(w).slice(1), 10) || 0; }
// 资料库给的「可以选的作品」（Level + 作品最后一周）→ 加上名字（setup_takehome.sql）
function trOptWorks(opts, myLevel, takenLv, keep) {
  var tk = {}; (takenLv || []).forEach(function (t) { tk[t.level + "|" + t.week] = 1; });
  if (keep) delete tk[keep.level + "|" + keep.week];
  return (opts || []).filter(function (o) { return !tk[o.level + "|" + o.week]; }).map(function (o) {
    var p = trWorks(o.level).filter(function (x) { return trLast(x) === o.week; })[0];
    return { level: o.level, weeks: (o.weeks && o.weeks.length ? o.weeks : (p ? p.weeks : [o.week])), name: p ? p.name : o.level + " " + o.week, why: o.why, other: o.level !== myLevel };
  });
}
function trWhyTag(p) {
  return (p.other ? ' <span class="pill">' + esc(p.level) + "</span>" : "")
    + (p.why === "auth" ? ' <span class="pill acc">' + trT("老师开放", "Opened by teacher") + "</span>" : p.why === "past" ? ' <span class="pill">' + trT("以前上过", "Done before") + "</span>" : "");
}

/* ---------- 学生 ---------- */
async function trLoad(force) {
  if (!ME || ME.role !== "student") return null;
  if (!force && TR.s && Date.now() - TR.sAt < 60000) return TR.s;
  var r = await sb.rpc("my_take_rounds");
  if (r.error || !r.data || !r.data.ok) { TR.s = null; return null; }
  TR.s = r.data; TR.sAt = Date.now(); trStuDot();
  return TR.s;
}
function trNeed(d) {   // 学生要不要被提醒：开放中还没选 / 锁定了还没选
  d = d || TR.s; if (!d) return null;
  return (d.rounds || []).filter(function (x) { return !x.pick && (x.state === "open" || x.state === "locked"); })[0] || null;
}
function trStuDot() {
  if (typeof STU_DOTS !== "object") return;
  var n = trNeed(), on = n ? (n.state === "locked" ? "red" : "orange") : false;   // 🟠 快到锁定；🔴 已锁定还没选
  var more = STU_DOTS.chat ? "red" : on;   // 老师回了讯息的红点不要被这里盖掉
  if (STU_DOTS.more !== more || STU_DOTS.take !== on) {
    STU_DOTS.more = more; STU_DOTS.take = on;
    if ($("v861Take") && typeof v861TakeRow === "function") $("v861Take").outerHTML = v861TakeRow();
    var sp = (location.hash.split("/")[2] || "").split("?")[0];
    if (location.hash.indexOf("#/s/") === 0 && typeof paintNav === "function") paintNav("s", studentNav(), stuNavActive(sp), STU_DOTS);
    if (sp === "more" && typeof stuMore === "function") stuMore();
  }
}
function trMoreState() {   // 「更多」那一行写什么
  var n = trNeed(); if (n) return n.state === "open" ? stuDot("", trT("选 1 件 · 最后一天 " + trLastDay(n.lock), "Pick 1 · last day " + trLastDay(n.lock))) : stuDot("bad", trT("锁定了还没选，请问老师", "Locked, not picked — ask your teacher"));
  var p = ((TR.s && TR.s.rounds) || []).filter(function (x) { return x.pick && x.state !== "done"; })[0];
  return p ? stuDot("ok", trT("选好了：", "Picked: ") + p.pick.week + " " + p.pick.project) : "";
}
function trTodayBanner() {   // 学生今日页最上面的提醒
  var n = trNeed(); if (!n) return "";
  var txt = n.state === "open"
    ? trT("📦 选第 " + (n.n || n.k) + " 次成品化要带回家的作品", "📦 Pick your project for finishing day " + (n.n || n.k))
    : trT("📦 第 " + (n.n || n.k) + " 次成品化已经锁定，你还没选", "📦 Finishing day " + (n.n || n.k) + " is locked and you haven't picked");
  var sub = n.state === "open" ? trT("最后一天 " + trLastDay(n.lock) + "，之后就锁定", "Last day " + trLastDay(n.lock) + ", then it locks") : trT("请问老师帮你选", "Ask your teacher to pick for you");
  return '<button class="nextbar t-warn" style="width:100%;text-align:left;cursor:pointer;color:var(--ink);font-family:inherit" onclick="go(\'#/s/take\')"><div class="sp"><b>' + esc(txt) + '</b><div class="muted">' + esc(sub) + '</div></div><span class="btn sm">→</span></button>';
}
function trStudentHTML() {
  var d = TR.s; if (!d) return "";
  if (!d.year || !(d.rounds || []).length) return '<div class="card"><div class="muted">' + trT("老师还没设定成品化日期，定了这里会写什么时候可以选。", "Finishing dates are not set yet. You'll see here when you can pick.") + "</div></div>";
  var paid = {}; ((STU.th && STU.th.records) || []).forEach(function (r) { paid[r.id] = r.paid; });
  var own = d.rounds.some(function (x) { return !x.skip && x.state !== "done"; });
  var h = '<div class="card tkr"><div class="tkh"><h2>' + trT("每次选 1 件", "Pick 1 each time") + "</h2>" + (own ? '<button type="button" class="btn ghost sm" onclick="trExtraAll()">' + trT("＋ 多带一件（自费）", "＋ One more (paid)") + "</button>" : "") + "</div>";
  var fee = function (p, e) { return p.fee === "自费" ? "<em>" + trT("自费 · ", "Extra cost · ") + ((e ? p.paid : paid[p.id]) ? trT("付了", "paid") : trT("还没付", "not paid")) + "</em>" : ""; };
  d.rounds.forEach(function (x) {
    var st = x.skip ? stuDot("off", trT("赠送作品，不用选", "Gift project · nothing to pick"))
      : x.state === "done" ? stuDot("ok", trT("带回家了", "Taken home"))
      : x.state === "wait" ? stuDot("off", trT(trDay(x.opens) + "起可以选", "Opens " + trDay(x.opens)))
      : x.state === "locked" ? (x.pick ? stuDot("ok", trT("选好了 · 已锁定", "Picked · locked")) : stuDot("bad", trT("锁定了还没选，请老师帮你选", "Locked — ask your teacher to pick")))
      : x.pick ? stuDot("ok", trT("选好了 · 可以换到 " + trLastDay(x.lock), "Picked · change until " + trLastDay(x.lock))) : stuDot("", trT("要选 · 最后一天 " + trLastDay(x.lock), "Pick · last day " + trLastDay(x.lock)));
    h += '<div class="tkt"><div class="h"><b>' + trWhen(x) + "</b>" + (x.skip ? "" : "<small>" + trT("第 " + (x.n || x.k) + " 次" + (x.start && x.start !== x.day ? " · 两堂做同一件" : ""), "No. " + (x.n || x.k) + (x.start && x.start !== x.day ? " · 2 lessons, 1 project" : "")) + "</small>") + st + "</div>";
    var open = x.state === "open", B = function (act, t) { return '<button type="button" class="btn ghost sm" onclick="' + act + '">' + t + "</button>"; };
    if (x.pick) h += tkRow((x.pick.level && x.pick.level !== d.level ? x.pick.level + " " : "") + x.pick.week, esc(x.pick.project) + fee(x.pick), open ? B("trChange(" + x.k + ")", trT("换一件", "Change")) + B("trPick(" + x.k + ",null,null)", trT("不要了", "Remove")) : "");
    (x.extras || []).forEach(function (e) {
      h += tkRow((e.level && e.level !== d.level ? e.level + " " : "") + e.week, esc(e.project) + fee(e, true) + (e.delivered && x.state !== "done" ? "<small>" + trT("带回家了", "Taken home") + "</small>" : ""), open && !e.paid && !e.delivered ? B("trExtraDel(" + x.k + "," + jsq(e.id) + ")", trT("不要了", "Remove")) : "");
    });
    if (!x.pick && open) h += trChoicesHTML(x, trOptWorks(x.options, d.level, d.taken_lv));
    h += "</div>";
  });
  return h + "</div>";
}
function trChoicesHTML(x, can, extra) {
  if (!can.length) return '<div class="empty">' + trT("还没有可以选的作品", "Nothing to pick yet") + "</div>";
  return can.map(function (p) {
    return tkRow(p.weeks[0] + (p.weeks.length > 1 ? "–" + trLast(p).slice(1) : ""), esc(p.name) + trWhyTag(p),
      (p.other ? "" : trCodeBtn(trLast(p), p.level)) + '<button type="button" class="btn sm" onclick="' + (extra ? "trExtraAdd" : "trPick") + "(" + x.k + "," + jsq(trLast(p)) + "," + jsq(p.name) + "," + jsq(p.level) + ')">' + trT("选这件", "Pick") + "</button>");
  }).join("");
}
function trChange(k) {
  var d = TR.s, x = (d.rounds || []).filter(function (r) { return r.k === k; })[0]; if (!x) return;
  openSheet("<h2>" + trT("换第 " + (x.n || k) + " 次成品化的作品", "Change pick " + (x.n || k)) + "</h2>" + trChoicesHTML(x, trOptWorks(x.options, d.level, d.taken_lv, x.pick)));
}
/* 多带一件：一颗按钮，列出全部作品，系统自动排进最早可以带的那一次 */
function trExtraAll() {
  var d = TR.s; if (!d) return;
  var RS = (d.rounds || []).filter(function (x) { return !x.skip; });
  var tk = {}; (d.taken_lv || []).forEach(function (t) { tk[t.level + "|" + t.week] = 1; });
  var gift = {}; (d.gift_weeks || []).forEach(function (w) { gift[w] = 1; });
  var inOpts = function (x, lv, wk) { return (x.options || []).some(function (o) { return o.level === lv && o.week === wk; }); };
  var list = trWorks(d.level).filter(function (p) { return !p.weeks.some(function (w) { return gift[w]; }); }).map(function (p) { return { level: d.level, weeks: p.weeks, name: p.name, other: false }; });
  // 别的 Level（老师开放 / 以前上过）也列进来
  RS.forEach(function (x) { if (x.state === "open") trOptWorks(x.options, d.level, []).forEach(function (o) { if (o.other && !list.some(function (q) { return q.level === o.level && trLast(q) === trLast(o); })) list.push(o); }); });
  var free = null;   // 要先选的那一次（免费的还没选）
  var rows = list.map(function (p) {
    var wk = trLast(p), lab = (p.other ? p.level + " " : "") + p.weeks[0] + (p.weeks.length > 1 ? "–" + wk.slice(1) : ""), why = "", btn = "";
    if (tk[p.level + "|" + wk]) why = trT("已经选了", "Already picked");
    else {
      var x = RS.filter(function (r) { return r.state === "open" && inOpts(r, p.level, wk); })[0];
      if (x && !x.pick) { why = trT("先选免费的", "Free one first"); free = free || x; }
      else if (x && (x.extras || []).length >= 3) why = trT("第 " + (x.n || x.k) + " 次已经多带 3 件", "3 extras already");
      else if (x) { why = trT("第 " + (x.n || x.k) + " 次 · " + trDay(x.day), "#" + (x.n || x.k) + " · " + trDay(x.day)); btn = '<button class="btn sm" onclick="trExtraAdd(' + x.k + "," + jsq(wk) + "," + jsq(p.name) + "," + jsq(p.level) + ')">' + trT("选这件", "Pick") + "</button>"; }
      else {
        var y = p.other ? null : RS.filter(function (r) { return r.state !== "done" && r.state !== "locked" && (r.max_week || 0) >= trWn(wk); })[0];
        if (y && y.state === "open") why = trT("停用了，问老师", "Ask your teacher");
        else if (y) why = trT(trDay(y.opens) + "后再选", "Pick after " + trDay(y.opens));
        else why = trT("今年来不及，问老师", "Too late this year — ask");
      }
    }
    return { dim: !btn, h: '<div class="tl wk' + (btn ? " can" : " off") + '"><span class="k">' + esc(lab) + '</span><span class="n">' + esc(p.name) + (p.other ? trWhyTag(p) : "") + '</span><span class="q">' + why + "</span>" + btn + "</div>" };
  });
  rows.sort(function (a, b) { return a.dim - b.dim; });
  var ok = rows.some(function (r) { return !r.dim; });
  openSheet("<h2>" + trT("多带一件（自费）", "Take one more (paid)") + " " + tipI(trT("免费名额每次成品化 1 件，多带的要自费。选了会自动排进最早可以带回家的那一次，跟那一次一起锁定。", "Free picks are 1 per finishing day. Extra ones are paid, go into the earliest finishing day you can take them, and lock with it.")) + '</h2><div class="muted">' + trT("每件要另外付钱，价钱老师会通知。", "Each one is paid. Your teacher will tell you the price.") + "</div>"
    + (ok ? "" : '<div class="tl-why">' + (free ? trT("先选好第 " + (free.n || free.k) + " 次免费的那件，才可以多带。", "Pick your free one for #" + (free.n || free.k) + " first.") : trT("现在没有可以多带的，等教到新的作品再来看。", "Nothing to add right now. Check back after new projects are taught.")) + "</div>")
    + '<div style="margin-top:6px">' + rows.map(function (r) { return r.h; }).join("") + "</div>");
}
function trExtraOpen(k) {
  var d = TR.s, x = (d.rounds || []).filter(function (r) { return r.k === k; })[0]; if (!x) return;
  openSheet("<h2>" + trT("多带一件（自费）", "Take one more (paid)") + '</h2><div class="muted">' + trT("免费名额只算每次 1 件。多带的要自费（价钱老师会通知），一样在 " + trDay(x.lock) + " 锁定。", "Free picks are 1 per finishing day. Extra ones are paid (your teacher will tell you the price) and lock on " + trDay(x.lock) + ".") + "</div>" + trChoicesHTML(x, trOptWorks(x.options, d.level, d.taken_lv), true));
}
async function trExtraAdd(k, week, name, level) {
  if (!(await ask({ title: trT("多带这件？", "Take this one too?"), text: trT(week + " " + name + " 要自费，确定吗？", week + " " + name + " is paid. Sure?"), yes: tx("yes"), no: tx("cancel") }))) return;
  var r = await sb.rpc("take_round_extra", { p_round: k, p_week: week, p_project: name, p_remove: null, p_level: level || null });
  if (r.error) { alertBox(friendlyDbError(r.error)); return; }
  if (!r.data.ok) { alertBox(r.data.error || "不成功"); return; }
  closeSheets(true); toast("✅ " + name + trT("（自费）", " (paid)"));
  await trLoad(true); if (typeof stuTake === "function") stuTake();
}
async function trExtraDel(k, id) {
  if (!(await ask({ title: trT("不多带这件了？", "Remove this extra?"), text: trT("锁定前还可以再加。", "You can add again before it locks."), yes: tx("yes"), no: tx("cancel") }))) return;
  var r = await sb.rpc("take_round_extra", { p_round: k, p_week: null, p_project: null, p_remove: id });
  if (r.error) { alertBox(friendlyDbError(r.error)); return; }
  if (!r.data.ok) { alertBox(r.data.error || "不成功"); return; }
  toast(trT("取消了", "Removed")); await trLoad(true); if (typeof stuTake === "function") stuTake();
}
async function trPick(k, week, name, level) {
  if (week && STU.th && STU.th.free_left <= 0) {
    var x = (TR.s.rounds || []).filter(function (r) { return r.k === k; })[0];
    if (!(x && x.pick) && !(await ask({ title: "?", text: thFill(t2("confirm_paid")), yes: tx("yes"), no: tx("cancel") }))) return;
  }
  if (!week && !(await ask({ title: trT("不要这件了？", "Remove this pick?"), text: trT("锁定前还可以再选。", "You can pick again before it locks."), yes: tx("yes"), no: tx("cancel") }))) return;
  var r = await sb.rpc("take_round_pick", { p_round: k, p_week: week, p_project: name, p_level: level || null });
  if (r.error) { alertBox(friendlyDbError(r.error)); return; }
  if (!r.data.ok) { alertBox(r.data.error || "不成功"); return; }
  closeSheets(true); toast(week ? trT("选好了：", "Picked: ") + name : trT("取消了", "Removed"));
  await trLoad(true); if (typeof stuTake === "function") stuTake();
}

/* ---------- 老师 ---------- */
// 课程表里有哪些作品 → 存到云端，伺服器才知道「只有赠品」的那一次成品化不用选（setup4e）
async function trSyncWorks() {
  if (!ME || ME.role !== "teacher" || typeof CURR === "undefined") return;
  var m = {};
  Object.keys(CURR).forEach(function (lv) { var g = trWorks(lv).map(function (p) { return p.weeks; }); if (g.length) m[lv] = g; });
  if (!Object.keys(m).length) return;
  var j = JSON.stringify(m), key = "trWorks:" + (ME.id || "");
  try { if (localStorage.getItem(key) === j) return; } catch (e) {}
  var r = await sb.rpc("set_course_works", { p: m });
  if (!r.error && r.data && r.data.ok) { try { localStorage.setItem(key, j); } catch (e) {} TR.tAt = 0; }
}
async function trTeacherLoad(force) {
  if (!ME || ME.role !== "teacher") return null;
  if (!force && TR.t && Date.now() - TR.tAt < 60000) return TR.t;
  var r = await sb.rpc("take_rounds_teacher");
  if (r.error || !r.data || !r.data.ok) return null;
  var ch = JSON.stringify(TR.t && TR.t.rows) !== JSON.stringify(r.data.rows);
  TR.t = r.data; TR.tAt = Date.now();
  if (ch && typeof paintNav === "function" && /^#\/t\//.test(location.hash)) paintNav("t", TEACHER_NAV, navActive(), navDots());
  return TR.t;
}
// 每个班每一次：锁定了还没选的、成品化过了还没交付的
function trClassRounds(cid) {
  var rows = ((TR.t && TR.t.rows) || []).filter(function (x) { return x.class === cid && !x.skip; }), by = {};
  rows.forEach(function (x) { (by[x.k] = by[x.k] || { k: x.k, n: x.n || x.k, day: x.day, start: x.start, lock: x.lock, state: x.state, rows: [] }).rows.push(x); });
  return Object.keys(by).map(function (k) { return by[k]; }).sort(function (a, b) { return a.k - b.k; });
}
function trPending(cs) {
  var out = [], today = (TR.t && TR.t.today) || todayMYT();
  cs.forEach(function (c) {
    trClassRounds(c.id).forEach(function (R) {
      var unpicked = R.rows.filter(function (x) { return !x.pick && x.state === "locked"; });
      var undeliv = R.rows.filter(function (x) { return R.day < today && ((x.pick && !x.pick.delivered) || (x.extras || []).some(function (e) { return !e.delivered; })); });
      if (unpicked.length) out.push({ kind: "trpick", cid: c.id, name: c.name, k: R.k, day: R.day, names: unpicked.map(function (x) { return x.name; }) });
      if (undeliv.length) out.push({ kind: "trdeliv", cid: c.id, name: c.name, k: R.k, day: R.day, names: undeliv.map(function (x) { return x.name; }) });
    });
  });
  return out;
}
function trPendingRow(x) {
  if (x.kind === "trpick") return { title: "📦 成品化 " + trMD(x.day) + " 已锁定，还有人没选", desc: x.name + "：" + x.names.join("、") + " → 帮他选", action: "UI.th.cls=" + jsq(x.cid) + ";go('#/t/takehome')", label: "去帮他选" };
  if (x.kind === "trdeliv") return { title: "📦 成品化 " + trMD(x.day) + " 过了，还没实体交付", desc: x.name + "：" + x.names.join("、"), action: "UI.th.cls=" + jsq(x.cid) + ";go('#/t/takehome')", label: "去交付" };
  return null;
}
// 带回家页：这个班每一次成品化的状况
function trTeacherHTML(c) {
  var Rs = trClassRounds(c.id); if (!Rs.length) return "";
  var today = (TR.t && TR.t.today) || todayMYT();
  var h = '<div class="card"><div class="row" style="justify-content:space-between;gap:8px;flex-wrap:wrap"><b>📦 成品化作品（学生自己选，前 14 天锁定）</b>' + tipI("学生随时进「带回家」选，每次 1 件；上课前 14 天锁定，你照这些去买零件。锁定后还没选的，按名字帮他选。上一次锁定后学生就可以先选下一次。<br>学生只能选<b>班上教过的</b>作品、自己以前在别的 Level 上过的，还有你「开放」的。停用 / 跳过 / 还没教到的要你开放。") + '<button class="btn ghost sm" type="button" onclick="trAuthSheet(' + jsq(c.id) + ')">🔓 开放作品</button></div>';
  Rs.forEach(function (R) {
    var picked = R.rows.filter(function (x) { return x.pick; }), st = R.state === "open" ? "可以选 · " + trMD(R.lock) + " 锁定" : R.state === "locked" ? "🔒 已锁定" : R.state === "done" ? "✅ 交付了" : trMD(R.rows[0].opens) + " 后开放";
    h += '<div class="tr-round"><div class="row" style="justify-content:space-between;gap:8px;flex-wrap:wrap"><b>第 ' + R.n + " 次 · " + (R.start && R.start !== R.day ? trMD(R.start) + " ＋ " : "") + trMD(R.day) + trWD(R.day) + '</b><span class="muted">' + esc(st) + " · 选了 " + picked.length + " / " + R.rows.length + "</span></div>";
    h += '<div class="tr-names">' + R.rows.map(function (x) {
      var late = !x.pick && x.state === "locked", undel = x.pick && !x.pick.delivered && R.day < today;
      var cls = x.pick ? (x.pick.delivered ? "ok" : undel ? "warn" : "acc") : late ? "bad" : "";
      var lbl = esc(x.name) + (x.pick ? "：" + esc(x.pick.week + " " + x.pick.project) + (x.pick.delivered ? " ✅" : undel ? " · 还没交付" : "") : late ? "：还没选" : "：还没选");
      lbl += (x.extras || []).map(function (e) { return " ＋" + esc(e.week + " " + e.project) + "（自费" + (e.paid ? "✅" : "") + (e.delivered ? " · 交付了" : "") + "）"; }).join("");
      return '<button type="button" class="pill ' + cls + '" onclick="trTeacherPick(' + jsq(x.student) + "," + R.k + ')" title="按一下帮他选 / 改">' + lbl + "</button>";
    }).join(" ") + "</div></div>";
  });
  return h + "</div>";
}
function trTeacherPick(sid, k) {
  var s = (T.students || []).filter(function (x) { return x.id === sid; })[0]; if (!s) return;
  var row = ((TR.t && TR.t.rows) || []).filter(function (x) { return x.student === sid && x.k === k; })[0]; if (!row) return;
  if (row.pick && row.pick.delivered) { alertBox(s.name + " 第 " + (row.n || k) + " 次的作品已经交付了。要撤销去「零件库存 → 交付」。"); return; }
  var tkl = (T.takehome || []).filter(function (t) { return t.student_id === sid && t.year === row.year && (t.choice === "now" || t.choice === "picked"); }).map(function (t) { return { level: t.level, week: t.week }; });
  var can = trOptWorks(row.options, s.level, tkl, row.pick);
  var b = openSheet("<h2>📦 " + esc(s.name) + " · 第 " + (row.n || k) + " 次成品化（" + trMD(row.day) + "）</h2><div class=\"muted\">" + (row.pick ? "现在：" + esc(row.pick.week + " " + row.pick.project) + "。" : "") + "老师可以在锁定后帮他选 / 改。</div>"
    + (row.extras || []).map(function (e) { return '<div class="file"><span class="mono">' + esc(e.week) + '</span><div class="sp">' + esc(e.project) + ' <span class="pill bad">多带 · 自费' + (e.paid ? " ✅已付" : "") + "</span></div>" + (e.delivered ? '<span class="pill ok">交付了</span>' : '<button class="btn ghost sm" data-xr="' + esc(e.id) + '">取消</button>') + "</div>"; }).join("")
    + (can.length ? can.map(function (p) { return '<div class="file"><span class="mono" style="color:var(--accent);font-weight:800">' + esc(p.weeks[0] + (p.weeks.length > 1 ? "–" + trLast(p) : "")) + '</span><div class="sp">' + esc(p.name) + trWhyTag(p) + '</div><button class="btn sm" data-w="' + esc(trLast(p)) + '" data-l="' + esc(p.level) + '" data-n="' + esc(p.name) + '">' + (row.pick ? "换成这件" : "选这件") + "</button>" + (row.pick ? '<button class="btn ghost sm" data-xw="' + esc(trLast(p)) + '" data-l="' + esc(p.level) + '" data-n="' + esc(p.name) + '">＋自费多带</button>' : "") + "</div>"; }).join("") : '<div class="empty">没有可以选的作品（要的话按「🔓 开放作品」）</div>')
    + (row.pick ? '<div class="acts"><button class="btn ghost" id="trClr">取消他的选择</button></div>' : ""));
  async function save(w, n, l) {
    var r = await sb.rpc("take_round_set", { p_student: sid, p_round: k, p_week: w, p_project: n, p_level: l || null });
    if (r.error || !r.data.ok) { alertBox(r.error ? friendlyDbError(r.error) : r.data.error); return; }
    b.close(); toast(w ? "✅ " + s.name + "：" + n : "取消了");
    try { T.takehome = await liveTakehome(); } catch (e) {}
    await trTeacherLoad(true); if (location.hash === "#/t/takehome") pageTakehome();
  }
  b.querySelectorAll("[data-w]").forEach(function (x) { x.onclick = function () { save(x.getAttribute("data-w"), x.getAttribute("data-n"), x.getAttribute("data-l")); }; });
  async function extra(w, n, rm, l) {
    var r = await sb.rpc("take_round_extra_set", { p_student: sid, p_round: k, p_week: w, p_project: n, p_remove: rm, p_level: l || null });
    if (r.error || !r.data.ok) { alertBox(r.error ? friendlyDbError(r.error) : r.data.error); return; }
    b.close(); toast(rm ? "取消了" : "✅ " + s.name + "：＋" + n + "（自费）");
    try { T.takehome = await liveTakehome(); } catch (e) {}
    await trTeacherLoad(true); if (location.hash === "#/t/takehome") pageTakehome();
  }
  b.querySelectorAll("[data-xw]").forEach(function (x) { x.onclick = function () { extra(x.getAttribute("data-xw"), x.getAttribute("data-n"), null, x.getAttribute("data-l")); }; });
  b.querySelectorAll("[data-xr]").forEach(function (x) { x.onclick = function () { extra(null, null, x.getAttribute("data-xr")); }; });
  var clr = b.querySelector("#trClr"); if (clr) clr.onclick = function () { save(null, null); };
}

/* 🔓 老师整班开放作品（班 × Level × 作品），包括停用 / 跳过 / 还没教到 / 别的 Level */
async function trAuthSheet(cid, lv) {
  var c = (T.classes || []).filter(function (x) { return x.id === cid; })[0]; if (!c) return;
  lv = lv || c.level;
  var r = await sb.from("take_auth").select("level,week").eq("class_id", cid);
  if (r.error) { alertBox(/take_auth/.test(errText(r.error)) ? "还没跑 setup_takehome.sql。先去 Supabase 跑一次。" : friendlyDbError(r.error)); return; }
  var on = {}; (r.data || []).forEach(function (a) { on[a.level + "|" + a.week] = 1; });
  var off = typeof schOff === "function" ? schOff(lv) : [];
  var works = trWorks(lv);
  closeSheets(true);
  var b = openSheet("<h2>🔓 开放作品给 " + esc(c.name) + " 全班</h2>"
    + '<div class="muted">开了之后，这个班每个学生成品化都可以选这件（还是要占名额）。平常教过的作品不用开。</div>'
    + '<div class="chips" style="margin-top:8px">' + LEVELS.filter(function (l) { return trWorks(l).length; }).map(function (l) { return '<button type="button" class="chip' + (l === lv ? " on" : "") + '" data-lv="' + esc(l) + '">' + esc(l) + (l === c.level ? "（这班）" : "") + "</button>"; }).join("") + "</div>"
    + (works.length ? works.map(function (p) {
        var w = trLast(p), k = lv + "|" + w, isOff = p.weeks.some(function (x) { return off.indexOf(x) >= 0; }) && lv === c.level;
        return '<div class="file"><span class="mono" style="font-weight:800">' + esc(p.weeks[0] + (p.weeks.length > 1 ? "–" + w : "")) + '</span><div class="sp">' + esc(p.name) + (isOff ? ' <span class="pill">停用</span>' : "") + "</div>"
          + '<button class="btn sm' + (on[k] ? "" : " ghost") + '" data-aw="' + esc(w) + '" data-on="' + (on[k] ? "1" : "") + '">' + (on[k] ? "✅ 已开放 · 收回" : "开放") + "</button></div>";
      }).join("") : '<div class="empty">' + esc(lv) + " 没有作品资料（course.json）</div>"));
  b.querySelectorAll("[data-lv]").forEach(function (x) { x.onclick = function () { trAuthSheet(cid, x.getAttribute("data-lv")); }; });
  b.querySelectorAll("[data-aw]").forEach(function (x) {
    x.onclick = async function () {
      var w = x.getAttribute("data-aw"), turnOn = !x.getAttribute("data-on");
      var r2 = await sb.rpc("take_auth_set", { p_class: cid, p_level: lv, p_week: w, p_on: turnOn });
      if (r2.error) { alertBox(friendlyDbError(r2.error)); return; }
      toast(turnOn ? "🔓 " + lv + " " + w + " 开放了" : lv + " " + w + " 收回了");
      await trTeacherLoad(true); trAuthSheet(cid, lv);
    };
  });
}

(function () {
  var st = document.createElement("style");
  st.textContent = ".tr-round{border:1px solid var(--line);border-radius:12px;padding:10px 12px;margin-top:8px;background:var(--panel)}.tr-names{display:flex;flex-wrap:wrap;gap:6px;margin-top:6px}.tr-names .pill{cursor:pointer;font-family:inherit}";
  document.head.appendChild(st);
})();
window.addEventListener("hashchange", function () { setTimeout(function () { if (ME && ME.role === "teacher") trTeacherLoad(false); else if (ME && ME.role === "student") trLoad(false); }, 900); });
setTimeout(function () { if (typeof ME !== "undefined" && ME) { if (ME.role === "teacher") trSyncWorks().catch(function () {}).then(function () { return trTeacherLoad(true); }); else if (ME.role === "student") trLoad(true); } }, 3500);
