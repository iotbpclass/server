"use strict";
/* =================================================================
   V9.1（2026-12-28）从备份还原 + 空间用量
   · 还原：老师在 Drive 下载 daily_日期.json → 选档 → 选「补回不见的」或「整份换回去」→ 先看会变什么 → 才做
     真正的动作都在资料库（setup_v9_review_fix.sql）：一次做完或整段不算，做之前自动留一份，24 小时内可以反悔
   · 空间：免费版 文件 1 GB、资料库 500 MB，用到 80% 亮橙点
   ================================================================= */
var DB_LIMIT = 500 * 1024 * 1024;
var SPACE = { at: 0, d: null, miss: false, busy: null };
var RST = { doc: null, name: "", mode: "", pv: null, busy: false, seq: 0 };
var RST_FILE_MAX = 80 * 1024 * 1024;

/* ---------- 空间用量 ---------- */
function rstMissing(e) { return /could not find the function|does not exist|schema cache|PGRST202/i.test(String((e && (e.message || e.code)) || e)); }
function spaceLoad(force) {
  if (!force && SPACE.at && Date.now() - SPACE.at < 6 * 3600 * 1000) return Promise.resolve(SPACE.d);
  if (SPACE.busy) return SPACE.busy;
  SPACE.at = Date.now();
  SPACE.busy = Promise.resolve(sb.rpc("space_usage")).then(function (r) {
    SPACE.busy = null;
    if (r.error) { SPACE.miss = rstMissing(r.error); if (SPACE.miss) SPACE.d = null; return SPACE.d; }
    SPACE.miss = false; SPACE.d = r.data || null; return SPACE.d;
  }, function () { SPACE.busy = null; return SPACE.d; });
  return SPACE.busy;
}
function spacePct() { return SPACE.d ? Math.max(SPACE.d.files / STORAGE_LIMIT, SPACE.d.db / DB_LIMIT) : 0; }
function spaceWhich() { return SPACE.d && SPACE.d.db / DB_LIMIT > SPACE.d.files / STORAGE_LIMIT ? "db" : "files"; }
function spaceSub() {
  if (!SPACE.d) return SPACE.miss ? "还没跑 setup_v9_review_fix.sql" : "读不到，等一下再看";
  return "照片和文件 " + sizeText(SPACE.d.files) + " / 1 GB · 资料库 " + sizeText(SPACE.d.db) + " / 500 MB";
}
var SPACE_B = { "student-files": "学生交的照片和文件", "chat-files": "聊天附件", "teacher-files": "老师发的文件", "report-photos": "月报照片" };
function spaceBar(label, used, limit, limTxt) {
  var p = used / limit, w = Math.max(used ? 1 : 0, Math.min(100, p * 100)), cl = p >= 0.95 ? " bad" : p >= 0.8 ? " warn" : "";
  return '<div class="spc-row"><div class="spc-h"><b>' + label + "</b><span>" + sizeText(used) + " / " + limTxt + '</span></div><div class="spc-bar' + cl + '" role="img" aria-label="' + label + " 用了 " + Math.round(p * 100) + '%"><i style="width:' + w.toFixed(1) + '%"></i></div></div>';
}
function spaceTip() {
  var list = [];
  if (SPACE.d) {
    var b = SPACE.d.buckets || {}, other = 0;
    list = Object.keys(b).filter(function (k) { if (!SPACE_B[k]) { other += Number(b[k]) || 0; return false; } return b[k] > 0; }).sort(function (x, y) { return b[y] - b[x]; }).map(function (k) { return SPACE_B[k] + "：" + sizeText(b[k]); });
    if (other) list.push("课程和小游戏档案：" + sizeText(other));
  }
  return "Supabase 免费版的上限。用到 80% 首页会亮橙点。<br>" + (list.length ? list.map(esc).join("<br>") : "还没有文件");
}
function spaceFull() { return SPACE.d && spacePct() >= 0.8 ? "快满了。满了以后学生" + (spaceWhich() === "db" ? "交不到 Code" : "交不到照片") + "，要清旧的，或者升级 Supabase。" : ""; }
function spaceMini() {   // 设定页那一行：两条小横条
  if (!SPACE.d) return esc(spaceSub());
  var one = function (label, used, limit, txt) {
    var p = used / limit, w = Math.max(used ? 1 : 0, Math.min(100, p * 100));
    return "<div><small><span>" + label + "</span><span>" + sizeText(used) + " / " + txt + '</span></small><div class="spc-bar' + (p >= 0.95 ? " bad" : p >= 0.8 ? " warn" : "") + '" role="img" aria-label="' + label + " 用了 " + Math.round(p * 100) + '%"><i style="width:' + w.toFixed(1) + '%"></i></div></div>';
  };
  return (spaceFull() ? "<div>" + spaceFull() + "</div>" : "") + '<div class="spc-m">' + one("照片和文件", SPACE.d.files, STORAGE_LIMIT, "1 GB") + one("资料库", SPACE.d.db, DB_LIMIT, "500 MB") + "</div>";
}
function spaceCard() {
  if (!SPACE.d) return '<div class="card"><h2>空间用量</h2><div class="muted">' + esc(spaceSub()) + "</div></div>";
  return '<div class="card"><h2>空间用量 ' + tipI(spaceTip()) + "</h2>"
    + spaceBar("照片和文件", SPACE.d.files, STORAGE_LIMIT, "1 GB") + spaceBar("资料库", SPACE.d.db, DB_LIMIT, "500 MB")
    + (spaceFull() ? '<div class="err">' + spaceFull() + "</div>" : "") + "</div>";
}
function spacePending() {
  if (!SPACE.at) spaceLoad().then(function () {   // 第一次进来在背景读，快满了才重画
    if (!T || spacePct() < 0.8) return;
    paintNav("t", TEACHER_NAV, navActive(), navDots());
    if (/^#\/t\/classes\b/.test(location.hash) && !document.querySelector("#modals .back")) route();
  });
  return spacePct() >= 0.8 ? [{ kind: "space", cid: "", name: spaceWhich() === "db" ? "资料库" : "照片和文件", pct: Math.floor(spacePct() * 100) }] : [];
}
function spacePendingRow(x) {
  return x.kind === "space" ? { title: "☁️ 空间快满", desc: "用了 " + x.pct + "%，满了以后学生交不到东西", action: "go('#/t/settings/space')", label: "去看" } : null;
}

/* ---------- 从备份还原 ---------- */
var RST_G = [   // 预览用的中文分类（顺序就是显示顺序）
  ["学生", ["students"]], ["班级", ["classes"]], ["出席和进度", ["progress", "progress_archive", "class_notes"]], ["交的 Code", ["submissions", "code_remarks", "compile_results"]],
  ["成品照片", ["photo_subs"]], ["学生的文件夹", ["code_files", "code_file_versions"]], ["聊天", ["chat_msgs"]], ["作品带回家", ["takehome", "take_auth", "student_parts", "part_drops", "part_sets"]],
  ["器材费", ["equip_fees"]], ["零件库存", ["inv_alloc", "inv_bom", "inv_bom_opt", "inv_deliv", "inv_items", "inv_log", "inv_occ", "inv_proj", "inv_proj_items"]],
  ["宠物", ["pets", "pet_inventions", "pet_items", "pet_moves", "pet_pending", "pet_sale", "pet_skills", "reward_log", "friend_events", "friendships"]],
  ["家长月报", ["monthly_reports"]], ["课程资料", ["course_learn", "course_links", "course_release", "course_release_student", "course_settings", "course_weeks", "teacher_files"]]
];
function rstGroups(tables) {   // → [[名称, 会加几笔, 现在几笔, 备份几笔]]
  var used = {}, out = [];
  function sum(keys) { var a = [0, 0, 0]; keys.forEach(function (k) { var t = tables[k]; used[k] = 1; if (t && typeof t === "object") { a[0] += t.added || 0; a[1] += t.had || 0; a[2] += t.backup || 0; } }); return a; }
  RST_G.forEach(function (g) { out.push([g[0]].concat(sum(g[1]))); });
  out.push(["练习、游戏、设定"].concat(sum(Object.keys(tables).filter(function (k) { return !used[k] && k.charAt(0) !== "_"; }))));
  return out;
}
function rstCardHTML() {
  if (SPACE.miss) return '<div class="rst-line"><span class="muted">从备份还原：还没跑 setup_v9_review_fix.sql</span></div>';
  var u = SPACE.d && SPACE.d.undo_at;
  return '<div class="rst-line"><button class="btn ghost sm" type="button" onclick="rstOpen()">从备份还原</button>'
    + (u ? '<button class="btn ghost sm" type="button" onclick="rstUndo()">反悔上次还原</button><small class="muted">' + esc(fmtTime(u)) + "</small>" : "") + "</div>";
}
function rstOpen() {
  RST = { doc: null, name: "", mode: "", pv: null, busy: false, seq: RST.seq + 1 };
  openSheet('<h2>♻️ 从备份还原 ' + tipI("1. 打开 Google Drive 的「自动工程实作课_云端备份」<br>2. 下载 <b>daily_日期.json</b>：选出事<b>之前</b>那一天的<br>3. 回来这里选那个档案<br><br>照片和文件不在备份档里，它们另外放在 Drive 的 storage 文件夹。") + '</h2><div id="rstBody"></div>', function () { RST.seq++; RST.doc = null; });
  rstPaint();
}
function rstPaint() {
  var el = $("rstBody"); if (!el) return;
  if (!RST.doc) {
    el.innerHTML = '<label class="rst-pick"><input type="file" id="rstFile" accept=".json,application/json" onchange="rstPick(this)"><span class="rst-pi" aria-hidden="true">📂</span><b>选备份档</b><small class="muted">daily_日期.json</small></label>'
      + '<div class="acts sh-in"><a class="btn ghost" href="https://drive.google.com/drive/search?q=daily_" target="_blank" rel="noopener">打开 Google Drive ↗</a></div>';
    return;
  }
  var d = RST.doc, full = !!d.with_code;
  function opt(k, ic, t, sub, tag, dis) { return '<button type="button" class="rst-opt' + (RST.mode === k ? " on" : "") + '"' + (dis || RST.busy ? " disabled" : "") + ' aria-pressed="' + (RST.mode === k) + '" onclick="rstMode(\'' + k + '\')"><span aria-hidden="true">' + ic + "</span><div><b>" + t + (tag ? ' <span class="pill ok">' + tag + "</span>" : "") + "</b><small>" + sub + "</small></div></button>"; }
  el.innerHTML = '<div class="rst-file"><span aria-hidden="true">📄</span><div class="sp"><b>' + esc(fmtTime(d.exported_at)) + " 的备份</b><small>" + esc(RST.name) + " · " + (d.students || []).length + " 位学生 · " + (d.classes || []).length + ' 个班</small></div><button class="btn ghost sm" type="button" onclick="rstReset()">换一个</button></div>'
    + '<div class="rst-opts">' + opt("add", "➕", "补回不见的", "删错学生、班级用这个。现在有的都不动", "推荐")
    + opt("replace", "⏪", "整份换回去", full ? "全部变回那时候，之后新加的会不见" : "latest.json 没有 Code，要用 daily_日期.json", "", !full) + "</div>"
    + '<div id="rstPv" aria-live="polite">' + rstPvHTML() + "</div>";
}
function rstReset() { RST.doc = null; RST.mode = ""; RST.pv = null; RST.busy = false; RST.seq++; rstPaint(); }
function rstPick(inp) {
  var f = inp.files && inp.files[0]; if (!f) return;
  function bad(t) { inp.value = ""; alertBox(t, "用不到这个档案"); }
  if (f.size > RST_FILE_MAX) return bad("这个档案太大了（" + sizeText(f.size) + "），不像备份档。");
  var my = ++RST.seq, rd = new FileReader();
  rd.onerror = function () { bad("读不到这个档案，再选一次。"); };
  rd.onload = function () {
    if (my !== RST.seq) return;
    var d = null; try { d = JSON.parse(String(rd.result).replace(/^\uFEFF/, "")); } catch (e) {}
    if (!d || typeof d !== "object" || d.app !== "自动工程实作课 云端版") return bad("这不是这个 App 的备份档。\n要选 Drive 里的 daily_日期.json。");
    if (Number(d.format) !== 2 || !Array.isArray(d.students)) return bad("这份备份是旧格式，还原不了。\n要用 2026-12-21 以后的。");
    RST.doc = d; RST.name = f.name; RST.mode = ""; RST.pv = null; rstPaint();
  };
  rd.readAsText(f);
}
function rstErr(e) {
  var m = errText(e);
  if (rstMissing(e)) return "资料库还没装还原工具。先到 Supabase 跑 setup_v9_review_fix.sql。";
  if (/statement timeout|canceling statement|lock timeout/i.test(m)) return "资料库太忙，这次没做成，什么都没改。等一下再试。";
  return friendlyDbError(e);
}
// 今天正在上课的班（昨天忘了按下课的不算，跟资料库一样）
function rstLive() { return (T.classes || []).filter(function (c) { return c.open && !c.archived && c.date === todayMYT(); }).map(function (c) { return c.name; }); }
async function rstMode(k) {
  if (RST.busy || !RST.doc) return;
  var on = k === "replace" ? rstLive() : [];
  if (on.length) { RST.mode = k; RST.seq++; RST.pv = { err: on.join("、") + " 正在上课，下课再做。" }; rstPaint(); return; }
  RST.mode = k; RST.pv = null; RST.busy = true; var my = ++RST.seq; rstPaint();
  var r; try { r = await sb.rpc("backup_restore", { p_doc: RST.doc, p_mode: k, p_dry: true }); } catch (e) { r = { error: e }; }
  if (my !== RST.seq) return;
  RST.busy = false; RST.pv = r.error ? { err: rstErr(r.error) } : r.data; rstPaint();
}
function rstNames(a) { return a.slice(0, 8).map(esc).join("、") + (a.length > 8 ? " …共 " + a.length + " 位" : ""); }
function rstCodeFilled(p) { return Number(((p || {}).tables || {})._code_filled) || 0; }
function rstRelinked(p) { return Number(((p || {}).tables || {})._students_relinked) || 0; }
function rstPvHTML() {
  if (RST.busy) return '<div class="muted rst-wait">先看看会变什么…（还没动到资料）</div>';
  var p = RST.pv; if (!p) return "";
  if (p.err) return '<div class="err">' + esc(p.err) + "</div>";
  var g = rstGroups(p.tables || {}), back = p.students_back || [], gone = p.students_gone || [], h = "";
  if (p.mode === "add") {
    var add = g.filter(function (x) { return x[1] > 0; }), rel = rstRelinked(p), cf = rstCodeFilled(p), blank = Number((p.tables || {})._code_blank) || 0;
    // 没有整笔不见，但有作品缺 Code：要讲出来，不能说「没有东西不见」
    if (!add.length && !cf && !Number((p.tables || {})._relinked)) return blank ? '<div class="rst-line"><span>⚠ 没有整笔不见的，但有 <b>' + blank + "</b> 份 .ino 没有 Code，" + (RST.doc.with_code ? "这份备份里也没有。换别天的 daily 再试。" : "latest.json 本来就不带 Code。用 daily_日期.json 再试。") + "</span></div>"
      : '<div class="okbox">没有东西不见，不用还原。</div>';
    h = '<div class="rst-h">会补回</div>' + (back.length ? '<div class="rst-names">👤 ' + rstNames(back) + "</div>" : "")
      + '<div class="rst-chips">' + add.map(function (x) { return "<span>" + x[0] + " <b>＋" + x[1] + "</b></span>"; }).join("") + (rel ? "<span>学生放回原班 <b>" + rel + "</b></span>" : "") + (cf ? "<span>补回 Code／Log <b>" + cf + "</b> 份</span>" : "") + "</div>"
      + (RST.doc.with_code ? (blank ? '<div class="muted" style="margin-top:8px">补完还有 ' + blank + " 份 .ino 没有 Code，这份备份里也没有。换别天的 daily 再试。</div>" : "")
        : '<div class="muted" style="margin-top:8px">这份是 latest.json：补回的提交没有 Code 内容。daily_日期.json 里有同一次提交的，再补一次就会填回来；没有的就找不回。</div>')
      + '<div class="acts sh-in"><button class="btn" type="button" id="rstGo" onclick="rstGo()">补回这些</button></div>';
    return h;
  }
  var diff = g.filter(function (x) { return x[2] !== x[3]; }), live = rstLive();
  return '<div class="rst-h">会变回 ' + esc(fmtTime(p.exported_at)) + " 的样子</div>"
    + (gone.length ? '<div class="rst-names bad">👤 会不见的学生：' + rstNames(gone) + "</div>" : "") + (back.length ? '<div class="rst-names">👤 会回来的学生：' + rstNames(back) + "</div>" : "")
    + (diff.length ? '<div class="rst-chips">' + diff.map(function (x) { return "<span" + (x[3] < x[2] ? ' class="bad"' : "") + ">" + x[0] + " <b>" + x[2] + " → " + x[3] + "</b></span>"; }).join("") + "</div>" : "")
    + '<div class="muted" style="margin-top:8px">笔数一样的，内容也会变回那时候。</div>'
    + (live.length ? '<div class="err">⚠ ' + live.map(esc).join("、") + " 正在上课，下课再做。</div>" : "")
    + '<div class="acts sh-in"><button class="btn red" type="button" id="rstGo" onclick="rstGo()"' + (live.length ? " disabled" : "") + ">整份换回去</button></div>";
}
async function rstGo() {
  if (RST.busy || !RST.doc || !RST.pv || RST.pv.err) return;
  var k = RST.mode, doc = RST.doc;
  if (k === "replace") {
    var v = await ask({ title: "整份换回去？", text: fmtTime(doc.exported_at) + " 之后加的、改的全部会不见。\n24 小时内可以反悔。\n\n确定的话，打 RESTORE（大写）：", input: true, placeholder: "RESTORE", yes: "换回去", danger: true });
    if (v === null) return;
    if (v.trim() !== "RESTORE") { await alertBox("没有打 RESTORE，所以没动。"); return; }
  }
  var btn = $("rstGo"); if (btn) { btn.disabled = true; btn.textContent = "还原中…不要关掉"; }
  RST.busy = true;
  var r; try { r = await sb.rpc("backup_restore", { p_doc: doc, p_mode: k, p_dry: false }); } catch (e) { r = { error: e }; }
  RST.busy = false;
  if (r.error) {
    var net = /Failed to fetch|NetworkError|Load failed|network|fetch failed/i.test(errText(r.error));
    await alertBox(net ? "连线断了，不确定有没有做完。\n重新整理看一下学生名单；没回来就再做一次，重做不会变两份。" : rstErr(r.error), net ? "连线断了" : "没有还原"); if (!net) rstPaint(); else location.reload(); return;
  }
  var add = 0; rstGroups(r.data.tables || {}).forEach(function (x) { add += x[1]; });
  await rstDone(k === "add" ? "补回了 " + add + " 笔" + (rstCodeFilled(r.data) ? "，Code／Log " + rstCodeFilled(r.data) + " 份" : "") + (Number((r.data.tables || {})._code_blank) ? "，还有 " + r.data.tables._code_blank + " 份没有 Code" : "") + ((r.data.students_back || []).length ? "，学生：" + r.data.students_back.join("、") : "") + "。" : "已经变回 " + fmtTime(doc.exported_at) + " 的样子。");
}
// 资料整批换过了 → 整页重开，免得画面还留着旧的
async function rstDone(t) { await alertBox(t + "\n24 小时内可以在「设定 → Google Drive 备份」按「反悔」。", "✅ 还原好了"); location.hash = "#/t/tracker"; location.reload(); }
async function rstUndo() {
  var u = SPACE.d && SPACE.d.undo_at; if (!u) return;
  if (!await ask({ title: "反悔上次还原？", text: "全部变回 " + fmtTime(u) + " 还原之前的样子。\n那之后加的、改的会不见。", yes: "↩ 反悔", danger: true })) return;
  toast("换回去中…");
  var r; try { r = await sb.rpc("backup_restore_undo"); } catch (e) { r = { error: e }; }
  if (r.error) { alertBox(rstErr(r.error), "没有反悔"); return; }
  await rstDone("已经变回 " + fmtTime(r.data.from) + " 的样子。");
}
