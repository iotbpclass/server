/* V9.0 🎮 问答与游戏：共用导航（标题 / 班级 / 分页）+ 总览页
   班级只选一次（UI.qgCid），每个分页进来都跟着这个班。 */
var QG_KEYS = ["qg", "quiz", "prac", "chal", "games", "stars", "pets", "petskills", "friends"];
var QG_TABS = [["qg", "总览"], ["quiz", "当堂问答"], ["prac", "语法练习"], ["chal", "挑战"], ["games", "小游戏"], "|", ["stars", "星星榜"], "|", ["pets", "宠物"], ["petskills", "宠物技能"], ["friends", "好友"]];

function qgClasses() { return (typeof classesByNow === "function" ? classesByNow() : (T.classes || [])).filter(function (c) { return !c.archived; }); }
// 现在选的班：之前选过的 → 正在上课的 → 第一个
function qgCid() {
  var list = qgClasses();
  if (UI.qgCid && list.some(function (c) { return c.id === UI.qgCid; })) return UI.qgCid;
  var live = list.filter(function (c) { return typeof inClassToday === "function" && inClassToday(c) && !c.demo; })[0];
  var first = list.filter(function (c) { return !c.demo; })[0] || list[0];
  UI.qgCid = live ? live.id : (first ? first.id : "");
  return UI.qgCid;
}
// 选班：每个分页自己的「现在的班」一起换
function qgPick(id) {
  UI.qgCid = id;
  var c = findClass(id) || {};
  if (typeof QA !== "undefined") { QA.cid = id; if (c.level) QA.bl = c.level; }
  if (typeof PR !== "undefined") PR.cid = id;
  if (typeof CHT !== "undefined") CHT.cid = id;
  if (typeof PSK !== "undefined") PSK.cid = id;
  if (typeof SPICK !== "undefined") { try { SPICK = id; } catch (e) {} }
  if (typeof FA !== "undefined" && c.level) FA.lv = c.level;
  if (typeof route === "function") route();
}
function qgSync() {   // 分页进来时：照共用的班设好
  var id = qgCid(); if (!id) return "";
  var c = findClass(id) || {};
  if (typeof QA !== "undefined" && !c.demo) { if (QA.cid !== id) { QA.cid = id; QA.bl = c.level; } }
  if (typeof PR !== "undefined") PR.cid = id;
  if (typeof CHT !== "undefined") CHT.cid = id;
  if (typeof PSK !== "undefined" && !c.demo) PSK.cid = id;
  if (typeof FA !== "undefined" && c.level && FA.lv !== c.level && !c.demo) FA.lv = c.level;
  if (typeof SPICK !== "undefined") SPICK = id;
  return id;
}
function qgDue(c) { return !!(c && !c.demo && typeof gamesDue === "function" && gamesDue(c).length); }
// ip：那一页的 ⓘ（infoPair），放在标题旁边；tools：标题右边的按钮
function qgNavHTML(active, ip, tools) {
  var cid = qgSync(), list = qgClasses();
  var seg = '<div class="seg t2-cls">' + list.map(function (c) {
    var n = typeof studentsOf === "function" ? studentsOf(c).length : 0;
    return '<button type="button" class="' + (c.id === cid ? "on" : "") + '" onclick="qgPick(' + jsq(c.id).replace(/"/g, "&quot;") + ')">' + esc(c.name) + (c.demo ? " · 体验班" : "") + "<small>" + n + "</small>" + (qgDue(c) ? '<span class="segdot d-yellow" title="这班有这一课该开的游戏"></span>' : "") + "</button>";
  }).join("") + "</div>";
  var tabs = '<div class="seg t2-tabs qg-tabs">' + QG_TABS.map(function (t) {
    if (t === "|") return '<i class="qg-sep" aria-hidden="true"></i>';
    var due = t[0] === "games" && qgDue(list.filter(function (c) { return c.id === cid; })[0]);
    return '<button type="button" class="' + (active === t[0] ? "on" : "") + '" onclick="go(\'#/t/' + t[0] + '\')">' + t[1] + (due ? '<span class="segdot d-yellow"></span>' : "") + "</button>";
  }).join("") + "</div>";
  return '<div class="qg-nav"><div class="t2-head"><h1>🎮 问答与游戏</h1>' + (ip ? ip.btn : "") + (tools ? '<span class="sp"></span><div class="th-tools">' + tools + "</div>" : "") + "</div>" + (ip ? ip.box : "")
    + '<div class="t2-top">' + (list.length ? '<div class="t2-clsrow">' + seg + "</div>" : "") + '<div class="t2-bar">' + tabs + "</div></div></div>";
}

/* ---------- 总览 ---------- */
var QG = { chal: null, psk: null };   // 总览要看的「挑战过关几人」「宠物快忘哪几课」
async function pageQg() {
  var app = $("app"); if (!app || !T) return;
  var ip = infoPair("<b>当堂问答</b>：开放后学生先进 Boss 等候室，按「投影」开始。<br><b>挑战</b>：那一课上课当天自动解锁，之前的可以补做。<br><b>宠物技能</b>：列出最多人快忘的几课，上课可以带全班复习。<br>这一班的 Level 没有的（例如 L1 没有语法练习），卡片不会出现。");
  app.innerHTML = qgNavHTML("qg", ip) + '<div id="qgMain"><div class="card"><div class="loading"><i></i><i></i><i></i></div></div></div>';
  var cid = qgCid(), c = findClass(cid), rpc = function (fn) { return cid ? sb.rpc(fn, { p_class: cid }).then(function (r) { return r.error ? null : r.data; }, function () { return null; }) : null; };
  var R = await Promise.all([
    Promise.resolve(typeof loadQuizOpen === "function" ? loadQuizOpen() : null).catch(function () {}),
    Promise.resolve(typeof pracTeacherLoad === "function" && !T.pracBank ? pracTeacherLoad() : null).catch(function () {}),
    Promise.resolve(typeof loadGamesCatalog === "function" ? loadGamesCatalog(false) : null).catch(function () {}),
    rpc("chal_class_view"), c && !c.demo ? rpc("teacher_pet_skills") : null
  ]);
  if (location.hash !== "#/t/qg" || qgCid() !== cid) return;
  QG.chal = R[3]; QG.psk = R[4] && R[4].ok ? R[4] : null;
  qgDraw();
}
function qgChalText(v, wk) {   // 「接线 11 / 15 过关」：这一课几个人过了
  if (!v || !v.people) return "代码侦探、接线挑战，看谁做了。";
  if (!v.people.length) return "这一班还没有学生。";
  var out = [["det", v.det_weeks, "侦探"], ["wire", v.wire_weeks, "接线"]].filter(function (k) { return (k[1] || []).indexOf(wk) >= 0; }).map(function (k) {
    var n = v.people.filter(function (p) { return (p.runs || []).some(function (r) { return r.kind === k[0] && r.week === wk && r.done; }); }).length;
    return k[2] + " " + n + " / " + v.people.length;
  });
  return out.length ? out.join("、") + " 过关" : wk + " 没有挑战题。";
}
function qgDraw() {
  var el = $("qgMain"); if (!el) return;
  var c = findClass(qgCid());
  if (!c) { el.innerHTML = '<div class="card">' + emptyState("none", "还没有班", "先去时间表开班。") + "</div>"; return; }
  var id = jsq(c.id), wk = c.week || "W1", n = studentsOf(c).length, demo = !!c.demo;
  var qo = (T.quizOpen || {})[c.id];
  var left = '<div class="card t2-m"><small>这一课</small><b>' + esc(wk) + '</b><div class="r2-sub">' + esc(topicOf(c.level, wk) || "") + (((c.sessions || {})[wk]) ? " · " + esc(String(c.sessions[wk]).slice(5).replace("-", "/")) : "") + "</div></div>"
    + '<div class="card t2-m"><small>学生</small><b>' + n + " 人</b></div>";
  var tile = function (ic, title, pill, sub, btns, go_, wide) {
    return '<div class="card qg-tile' + (wide ? " qg-wide" : "") + '"><div class="qg-th"><b>' + uiIcon(ic) + title + "</b>" + pill + '<span class="sp"></span><button type="button" class="t2-b" title="打开' + title + '" aria-label="打开' + title + '" onclick="go(\'#/t/' + go_ + '\')">›</button></div><div class="qg-sub">' + sub + '</div><div class="qg-btns">' + btns + "</div></div>";
  };
  var pl = function (k, t) { return '<span class="qg-pl ' + k + '">' + t + "</span>"; };
  var tiles = [];
  // 当堂问答
  if (!demo) tiles.push(tile("clipboard", "当堂问答", qo ? pl("g", "● 开着") : pl("gr", "没开"), qo ? "交了 " + (qo.done || 0) + " / " + n + " · " + esc(qo.week || wk) : esc(wk) + " · " + qaCountText(wk),
    qo ? '<button class="btn ghost sm" type="button" onclick="QA.cid=' + id + ';QA.autoRace=true;go(\'#/t/quiz\')">' + uiIcon("monitor") + '投影</button><button class="btn ghost sm b-stop" type="button" onclick="qaClose(' + id + ').then(function(){if(location.hash===\'#/t/qg\')pageQg()})">' + uiIcon("stop") + "关掉</button>"
       : '<button class="btn sm" type="button" onclick="qaOpen(' + id + ').then(function(ok){if(ok&&location.hash===\'#/t/qg\')pageQg()})">' + uiIcon("play") + "开放问答</button>", "quiz"));
  // 语法练习：这个 Level 有题库才出现
  var pn = typeof pracN === "function" ? pracN(c.level, wk) : 0, pAny = Object.keys((T && T.pracBank) || {}).some(function (k) { return k.indexOf(c.level + "|") === 0; });
  var pOpen = pn && typeof pracIsOpen === "function" && pracIsOpen(c, wk), pAuto = pn && !pOpen && typeof pracAuto === "function" && pracAuto(c, wk);
  if (!demo && pAny) tiles.push(tile("edit", "语法练习", !pn ? pl("gr", "没题目") : pOpen ? pl("g", "● 开着") : pAuto ? pl("g", "已自动开放") : pl("gr", "没开"), pn ? esc(wk) + " 有 " + pn + " 题" : esc(wk) + " 没有语法练习",
    !pn || pAuto ? "" : '<button class="btn ' + (pOpen ? "ghost " : "") + 'sm" type="button" onclick="pracToggle(' + id + "," + jsq(wk) + "," + !pOpen + ')">' + (pOpen ? "收回" : uiIcon("play") + "开放练习") + "</button>", "prac"));
  // 挑战
  tiles.push(tile("puzzle", "挑战", pl("gr", esc(wk)), esc(qgChalText(QG.chal, wk)), '<button class="btn ghost sm" type="button" onclick="go(\'#/t/chal\')">看谁做了 ›</button>', "chal"));
  // 小游戏：这个 Level 有游戏、或者已经开了几个，才出现
  var gd = typeof gamesDue === "function" ? gamesDue(c) : [], gOpen = (c.games || []).length;
  var gAll = typeof GZ !== "undefined" && GZ.at ? gamesForLevel(demo ? DEMO_LEVEL : c.level, GZ.games).length : 1;
  if (gAll || gOpen || gd.length) tiles.push(tile("game", "小游戏", gd.length ? pl("y", "该开 " + gd.length + " 个") : pl(gOpen ? "g" : "gr", "开了 " + gOpen + " 个"),
    gd.length ? esc(gd.map(function (g) { return typeof gameName === "function" ? gameName(g) : g; }).join("、")) : (gOpen ? "学生在「互动」玩得到。" : "还没开放游戏。"),
    gd.length ? '<button class="btn sm" type="button" onclick="gamesOpenDue(' + id + ')">' + uiIcon("play") + "开这一课的游戏</button>" : '<button class="btn ghost sm" type="button" onclick="go(\'#/t/games\')">管理游戏 ›</button>', "games"));
  // 宠物技能：直接列最多人快忘的几课
  if (!demo) {
    var rv = QG.psk && typeof pskWorst === "function" ? pskWorst(QG.psk) : null;
    tiles.push(tile("paw", "宠物技能", "", !rv ? "学生的宠物快忘记哪几课，上课可以带全班复习。" : !rv.length ? "全班的宠物都还记得，没有要复习的课。"
      : '<div class="qg-rv">' + rv.map(function (x) { return "<span>" + esc(x.w.week) + (x.w.topic && x.w.topic !== x.w.week ? " " + esc(x.w.topic) : "") + "<i>" + pskNeedText(x.w) + "</i></span>"; }).join("") + "</div>",
      '<button class="btn ghost sm" type="button" onclick="go(\'#/t/petskills\')">看每个学生 ›</button><button class="btn ghost sm" type="button" onclick="go(\'#/t/stars\')">星星榜 ›</button>', "petskills", tiles.length % 2 === 0));
  }
  el.innerHTML = '<div class="t2-grid"><div class="t2-left">' + left + '</div><div class="qg-tiles">' + tiles.join("") + "</div></div>";
}
