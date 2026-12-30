/* =================================================================
   chat.js · 💬 问老师（学生 ↔ 老师一对一，setup_v9_chat.sql）
   · 学生：更多 → 💬 问老师（#/s/chat）；老师：#/t/chat（待办、学生管理的红点会带过来）
   · 讯息、附档都不能删；晚上 8 点到早上 8 点学生会看到「老师明天才会回」
   · 附档：.ino / .mblock / 照片 / 从我的 Code 挑一份；放在 chat-files（没有删除权限）
   ================================================================= */
var CHAT = { msgs: [], inbox: [], sid: "", poll: null, unreadAt: 0, key: "", drafts: {}, file: null, lib: null,
  ctx: 0, av: 0, q: 0, qd: 0, sending: {}, comp: false, pend: null };
// ctx：第几次打开的对话（换人就 +1，甲 → 乙 → 甲也算新的一次）；av：附档换过几次；q、qd：第几次读讯息、画到第几次；sending：哪几个对话正在传
var CHAT_B = "chat-files";

function chatKindOf(name) { var n = String(name || "").toLowerCase(); return /\.ino$|\.txt$|\.c$|\.cpp$|\.h$/.test(n) ? "ino" : /\.mblock$|\.sb3$/.test(n) ? "mblock" : /\.(jpe?g|png|webp|gif|heic)$/.test(n) ? "photo" : "other"; }
function chatSafe(n) { return String(n || "file").replace(/[^\w.\-\u4e00-\u9fff]+/g, "_").slice(-80); }
function chatNight() { var h = Number(new Date(Date.now() + 8 * 3600e3).toISOString().slice(11, 13)); return h >= 20 || h < 8; }
function chatTime(t) { var d = new Date(new Date(t).getTime() + 8 * 3600e3).toISOString(); return d.slice(5, 10).replace("-", "/") + " " + d.slice(11, 16); }
async function chatUrl(path, dl) { var r = await sb.storage.from(CHAT_B).createSignedUrl(path, 3600, dl ? { download: chatSafe(dl) } : undefined); return r.data ? (r.data.signedUrl || r.data.signedURL) : ""; }
// 照片直接打开；其他档案用原本的名字下载
async function chatOpenFile(path, name, kind) { var u = await chatUrl(path, kind === "photo" ? "" : name); if (u) window.open(u, "_blank", "noopener"); else toast("打不开这个档案", true); }

function chatBubbles(msgs, meTeacher) {
  if (!msgs.length) return '<div class="chat-empty">' + (meTeacher ? "还没有讯息。" : botArt(4) + studentText("有问题就在下面写给老师，也可以附上你的 .ino、mBlock 或照片。", "Ask your teacher anything below. You can attach your .ino, mBlock file or a photo.")) + "</div>";
  var last = "";
  return msgs.map(function (m) {
    var mine = meTeacher ? m.from_teacher : !m.from_teacher, day = chatTime(m.created_at).slice(0, 5), sep = "";
    if (day !== last) { sep = '<div class="chat-day">' + day + "</div>"; last = day; }
    var file = m.file_path ? '<button type="button" class="chat-file" onclick="chatOpenFile(' + jsq(m.file_path) + "," + jsq(m.file_name || "") + "," + jsq(m.file_kind || "") + ')">' + chatFileIcon(m.file_kind) + "<span>" + esc(m.file_name || studentText("档案", "File")) + "</span></button>" : "";
    return sep + '<div class="chat-b ' + (mine ? "me" : "them") + '"><div class="chat-bb">' + (m.body ? '<div class="chat-tx">' + esc(m.body) + "</div>" : "") + file + '<small>' + chatTime(m.created_at).slice(6) + (mine && meTeacher && m.read_at ? " · 看过了" : "") + "</small></div></div>";
  }).join("");
}
function chatFileIcon(kind) { return uiIcon(kind === "photo" ? "camera" : kind === "mblock" ? "puzzle" : "file"); }
// 打到一半的字按「跟谁讲」分开记；换一个学生，选好的附档就放掉（以前会跟着传给下一个学生）
function chatKey(teacher) { return teacher ? "t|" + CHAT.sid : "s|" + (ME && ME.id); }
function chatComposer(teacher) {
  var k = chatKey(teacher); if (CHAT.key !== k) { CHAT.key = k; CHAT.ctx++; CHAT.av++; CHAT.file = null; CHAT.lib = null; }
  return '<div class="chat-comp"><div id="chatPicked"></div><textarea id="chatIn" rows="1" maxlength="2000" aria-label="' + esc(teacher ? "回覆" : studentText("写给老师", "Write to your teacher")) + '" placeholder="' + esc(teacher ? "回覆……" : studentText("写给老师……", "Write to your teacher…")) + '">' + esc(CHAT.drafts[k] || "") + '</textarea>'
    + '<div class="chat-acts"><label class="btn ghost sm chat-up" tabindex="0" role="button" onkeydown="if(event.key===\'Enter\'||event.key===\' \'){event.preventDefault();this.click()}">' + uiIcon("plus") + (teacher ? "附档" : studentText("附档", "Attach")) + '<input type="file" id="chatFile" hidden accept=".ino,.txt,.c,.cpp,.h,.mblock,.sb3,image/*"></label>'
    + (teacher ? "" : '<button type="button" class="btn ghost sm" onclick="chatPickLib()">' + uiIcon("save") + studentText("我的 Code", "My Code") + "</button>")
    + '<span class="sp" style="flex:1"></span><button type="button" class="btn sm" id="chatSend" onclick="chatSend(' + (teacher ? "true" : "false") + ')">' + (teacher ? "传送" : studentText("传送", "Send")) + "</button></div></div>";
}
function chatHookFile() {
  var f = $("chatFile"), t = $("chatIn"), k = CHAT.key, c = CHAT.ctx; if (!f || !t) return;
  f.onchange = function () {
    var x = f.files && f.files[0]; if (!x) return;
    if (CHAT.ctx !== c) { toast(chatText("你换了学生，刚才选的附档没有放进来", "Attachment not added"), true); return; }   // 选档案的时候换了人：不能跑去别人那里
    CHAT.file = x; CHAT.lib = null; CHAT.av++; chatChip();
  };
  t.oninput = function () { CHAT.drafts[k] = t.value; chatGrow(); };
  // 正在用中文输入法拼字的时候不要动输入框，拼完再清
  CHAT.comp = false;
  t.addEventListener("compositionstart", function () { CHAT.comp = true; });
  t.addEventListener("compositionend", function () { CHAT.comp = false; CHAT.drafts[k] = t.value; chatFlush(); });
  chatFlush(); chatChip(); chatGrow(); chatBtn();
}
function chatText(zh, en) { return ME && ME.role === "teacher" ? zh : studentText(zh, en); }
function chatBtn() { var b = $("chatSend"); if (b) b.disabled = !!CHAT.sending[CHAT.key]; }   // 只锁正在传的那个对话，别的照样可以传
// 传出去了：只清掉「传的那一句」。传送中又打的字留着（接在后面打的，留后面那段）
function chatSent(key, raw) {
  var t = CHAT.key === key ? $("chatIn") : null;
  if (t && CHAT.comp) { CHAT.pend = { key: key, raw: raw }; return; }
  var d = t ? t.value : CHAT.drafts[key] || "", rest = d.trim() === raw.trim() ? "" : raw && d.indexOf(raw) === 0 ? d.slice(raw.length).replace(/^\s+/, "") : d;
  if (rest) CHAT.drafts[key] = rest; else delete CHAT.drafts[key];
  if (t && t.value !== rest) { t.value = rest; chatGrow(); }
}
function chatFlush() { var p = CHAT.pend; if (!p) return; CHAT.pend = null; chatSent(p.key, p.raw); }
function chatGrow() { var t = $("chatIn"); if (!t) return; t.style.height = "auto"; t.style.height = Math.min(132, Math.max(48, t.scrollHeight + 2)) + "px"; chatFit(); }
// 选好的附档：写出来，按 ✕ 拿掉
function chatChip() {
  var p = $("chatPicked"), f = $("chatFile"), a = CHAT.file ? { name: CHAT.file.name, kind: chatKindOf(CHAT.file.name) } : CHAT.lib; if (!p) return;
  if (f) f.value = "";   // 同一个文件再选一次也要有反应
  p.innerHTML = a ? '<span class="chat-chip">' + chatFileIcon(a.kind) + "<b>" + esc(a.name) + '</b><button type="button" onclick="chatUnpick()" aria-label="' + esc(ME && ME.role === "teacher" ? "拿掉附档" : studentText("拿掉附档", "Remove attachment")) + '">' + uiIcon("close") + "</button></span>" : "";
  chatFit();
}
function chatUnpick() { CHAT.file = null; CHAT.lib = null; CHAT.av++; chatChip(); }
async function chatUpload(sid, teacher, file, lib) {   // file、lib：按传送那一刻选好的，传到一半换了也不影响
  var name, blob, kind;
  if (file) {
    name = file.name; kind = chatKindOf(name);
    if (file.size > 10 * 1048576) throw new Error(studentText("档案太大（最多 10 MB）", "File too large (max 10 MB)"));
    blob = kind === "photo" && typeof clCompress === "function" ? await clCompress(file) : file;
    if (kind === "photo") name = name.replace(/\.[^.]+$/, "") + ".jpg";
  } else if (lib) {
    name = lib.name; kind = lib.kind; blob = lib.blob;
  } else return null;
  // 储存空间不收中文档名：路径只用英文数字，原本的名字存在 file_name
  var ext = (/\.([A-Za-z0-9]{1,8})$/.exec(name) || [])[1];
  var path = sid + "/" + (teacher ? "t_" : "") + Date.now().toString(36) + "_" + Math.random().toString(36).slice(2, 8) + (ext ? "." + ext.toLowerCase() : "");
  var r = await sb.storage.from(CHAT_B).upload(path, blob, { upsert: false, contentType: kind === "photo" ? "image/jpeg" : "application/octet-stream" });
  if (r.error) throw r.error;
  return { path: path, name: name, kind: kind };
}
async function chatSend(teacher) {
  var key = CHAT.key; if (CHAT.sending[key]) return;
  if (!CHAT.comp) chatFlush();
  var t = $("chatIn"), raw = t ? t.value : "", body = raw.trim(), sid = teacher ? CHAT.sid : (ME && ME.id), file = CHAT.file, lib = CHAT.lib, ctx = CHAT.ctx, av = CHAT.av, epoch = SESSION_EPOCH;
  if (!body && !file && !lib) return;
  CHAT.sending[key] = true; chatBtn();
  try {
    var up = await chatUpload(sid, teacher, file, lib);
    var r = teacher ? await sb.rpc("chat_reply", { p_student: sid, p_body: body, p_file_path: up && up.path, p_file_name: up && up.name, p_kind: up && up.kind })
                    : await sb.rpc("chat_send", { p_body: body, p_file_path: up && up.path, p_file_name: up && up.name, p_kind: up && up.kind });
    if (r.error) throw r.error;
    if (r.data && r.data.ok === false) throw new Error(r.data.error);
    if (!sessionAlive(epoch)) return;
    chatSent(key, raw);
    if (CHAT.ctx === ctx && CHAT.av === av) chatUnpick();   // 传送中又选了新的附档：留着
    if (!teacher) await chatMyLoad(true); else if (CHAT.key === key) await chatThreadLoad(true); else chatInboxLoad();
  } catch (e) {
    if (!sessionAlive(epoch)) return;
    var s = teacher && CHAT.key !== key && typeof findStudent === "function" ? findStudent(sid) : null;   // 已经换去别人那里：讲明是给谁的
    toast((s ? "给 " + s.name + " 的讯息没传出去" + (file || lib ? "，附档要重新选" : "") + "：" : "") + (/chat_|chat-files/.test(String(e && e.message)) ? "还没跑 setup_v9_chat.sql：" : "") + friendlyDbError(e), true);
  } finally { delete CHAT.sending[key]; chatBtn(); }
}

/* ---------- 学生 ---------- */
async function stuChat() {
  if (!ME || ME.role !== "student") { $("app").innerHTML = '<div class="card">' + emptyState("none", studentText("体验班不能用", "Not available for trial classes"), "") + "</div>"; return; }
  $("app").innerHTML = whoHTML() + stuBackMore() + '<div class="sx-title"><h1>💬 ' + studentText("问老师", "Ask teacher") + " " + tipI(studentText("只有你跟老师看得到。讯息传了就不能删。作业还是要用「交 Code」交，这里是问问题用的。", "Only you and your teacher can see this. Messages can't be deleted. Hand in homework with Submit — this is for questions.")) + "</h1></div>"
    + (chatNight() ? '<div class="chat-night">' + uiIcon("moon") + "<span>" + studentText("老师晚上 8 点后不回讯息，你可以先传，老师明天会回你。", "Your teacher doesn't reply after 8 pm. Send it anyway — you'll get a reply tomorrow.") + "</span></div>" : "")
    + '<section class="sx-panel chat-panel"><div id="chatList" class="chat-list"><div class="loading"><i></i><i></i><i></i></div></div>' + chatComposer(false) + "</section>";
  chatHookFile(); chatFit();
  await chatMyLoad(true);
  chatStartPoll("#/s/chat", function () { return chatMyLoad(false); });
}
// 讯息区的高度照画面剩多少来算：输入框和「传送」一定看得到，不会被下面的导航栏盖住（晚上 8 点多一条提示时会挤出去）
function chatFit() {
  var l = $("chatList"), c = document.querySelector(".chat-panel .chat-comp"), n = $("nav"); if (!l || !c || location.hash !== "#/s/chat") return;
  var r = n ? n.getBoundingClientRect() : null, nb = r && r.height && r.width > innerWidth * 0.6 && r.bottom >= innerHeight - 2 ? innerHeight - r.top : 0;
  var end = l.scrollHeight - l.scrollTop - l.clientHeight < 30;
  l.style.height = Math.max(180, Math.min(520, innerHeight - (l.getBoundingClientRect().top + window.scrollY) - c.offsetHeight - nb - 14)) + "px";
  if (end) l.scrollTop = l.scrollHeight;   // 本来看着最新一句，高度变了还是看着最新一句
}
window.addEventListener("resize", chatFit);
async function chatMyLoad(scroll) {
  var q = ++CHAT.q, r = await sb.rpc("chat_my");
  var el = $("chatList"); if (!el || q < CHAT.qd) return; CHAT.qd = q;   // 比较晚问的已经画了：慢回来的旧答案不要
  if (r.error || !r.data || !r.data.ok) {   // 网络断一下：已经载到的讯息留着，不盖掉；还没载到才写读不到
    if (!CHAT.msgs || !el.querySelector(".chat-b,.chat-empty")) { CHAT.sig = ""; el.innerHTML = errState(r.error && /chat_my/.test(r.error.message || "") ? "请老师跑 setup_v9_chat.sql" : r.error || (r.data && r.data.error), "chatMyLoad(true)"); }
    return;
  }
  chatTopDot(false); if (window.STU_DOTS && STU_DOTS.chat) { STU_DOTS.chat = false; if (typeof chatStuDots === "function") chatStuDots(); }
  var sig = JSON.stringify(r.data.msgs.map(function (m) { return m.id + (m.read_at ? 1 : 0); }));
  if (sig === CHAT.sig && !scroll) return;
  CHAT.sig = sig; CHAT.msgs = r.data.msgs;
  el.innerHTML = chatBubbles(CHAT.msgs, false); el.scrollTop = el.scrollHeight;
  STU_DOTS.chat = false; chatStuDots();
}
async function chatPickLib() {
  var c = CHAT.ctx, L = (typeof CL !== "undefined" && CL.lib) || null;
  if (!L && typeof clLoad === "function") { try { L = await clLoad(); } catch (e) {} }
  if (CHAT.ctx !== c || location.hash !== "#/s/chat") return;   // 清单还没读到就走了
  var files = ((L && L.files) || []).filter(function (f) { return f.kind !== "photo"; });
  if (!files.length) { toast(studentText("你的「我的 Code」还没有存东西", "Nothing saved in My Code yet")); return; }
  var b = openSheet("<h2>" + studentText("从我的 Code 挑一份", "Pick from My Code") + '</h2><div class="llist">' + files.map(function (f, i) {
    return '<button type="button" class="lrow clrow" data-i="' + i + '"><span class="fi">' + (typeof kindIcon === "function" ? kindIcon(f.kind) : "📄") + '</span><span class="sp"><b>' + esc(f.title) + "</b></span></button>";
  }).join("") + "</div>");
  b.querySelectorAll("[data-i]").forEach(function (btn) {
    btn.onclick = async function () {
      var f = files[+btn.getAttribute("data-i")], av = ++CHAT.av;   // 连着选两份：后面选的算
      try {
        var blob = f.kind === "ino" ? new Blob([f.code || ""], { type: "text/plain" }) : (f.file_path ? await clBlob(f.file_path) : null);
        if (!blob) throw new Error(studentText("读不到这一份", "Couldn't read this file"));
        if (CHAT.ctx !== c || CHAT.av !== av) return;
        CHAT.lib = { name: f.title + (f.kind === "mblock" ? ".mblock" : ".ino"), kind: f.kind === "mblock" ? "mblock" : "ino", blob: blob }; CHAT.file = null;
        CHAT.av++; chatChip();
        b.close();
      } catch (e) { if (CHAT.ctx === c && CHAT.av === av) toast(friendlyDbError(e), true); }
    };
  });
}
function chatStuDots() {
  if (typeof STU_DOTS !== "object") return;
  STU_DOTS.more = STU_DOTS.chat ? "red" : STU_DOTS.take || false;   // 看完讯息，带回家那个点还在
  if (typeof paintNav === "function" && typeof studentNav === "function" && /^#\/s\//.test(location.hash)) paintNav("s", studentNav(), stuNavActive(location.hash.split("/")[2] || "submit"), STU_DOTS);
  if (location.hash === "#/s/more" && typeof stuMore === "function") stuMore();
}

/* ---------- 老师 ---------- */
function chatWith(sid) { closeSheets && closeSheets(true); CHAT.sid = sid || ""; if (location.hash === "#/t/chat") pageChat(); else go("#/t/chat"); }
async function pageChat() {
  CHAT.sid = CHAT.sid || "";
  $("app").innerHTML = (typeof trkNavHTML === "function" ? trkNavHTML(typeof trackerClass === "function" ? trackerClass() : null, "chatpage", null) : '<h1>💬 学生讯息</h1>')
    + '<div class="muted" style="margin:-4px 0 10px;font-size:12.5px">💬 学生在「问老师」传来的问题。讯息不能删，学生晚上 8 点后会看到「老师明天才回」。</div>'
    + '<div class="chat-t"><section class="chat-inbox card" id="chatInbox"><div class="loading"><i></i><i></i><i></i></div></section><section class="chat-thread card" id="chatThread">' + (CHAT.sid ? "" : '<div class="chat-empty">左边选一个学生。</div>') + "</section></div>";
  await chatInboxLoad();
  if (CHAT.sid) chatOpen(CHAT.sid);
  chatStartPoll("#/t/chat", function () { return Promise.all([chatInboxLoad(), CHAT.sid ? chatThreadLoad(false) : null]); });
}
async function chatInboxLoad() {
  var r = await sb.rpc("chat_inbox"), el = $("chatInbox"); if (!el) return;
  if (r.error) { if (!el.querySelector(".chat-row,.chat-empty")) el.innerHTML = errState(/chat_inbox/.test(r.error.message || "") ? "还没跑 setup_v9_chat.sql" : r.error, "chatInboxLoad()"); return; }
  CHAT.inbox = r.data || [];
  var unread = CHAT.inbox.reduce(function (a, x) { return a + (x.unread || 0); }, 0);
  if (T) { T.chatUnread = unread; } chatTopDot(unread);
  el.innerHTML = CHAT.inbox.length ? CHAT.inbox.map(function (x) {
    var c = typeof findClass === "function" ? findClass(x.class_id) : null;
    return '<button type="button" class="chat-row' + (x.student_id === CHAT.sid ? " on" : "") + '" onclick="chatOpen(' + jsq(x.student_id) + ')"><span class="sp"><b>' + esc(x.name) + ' <span class="lvl">' + esc(x.level) + "</span></b><small>" + esc((c ? c.name + " · " : "") + (x.last || "")) + '</small></span><span class="chat-meta"><small>' + chatTime(x.last_at).slice(0, 5) + "</small>" + (x.unread ? '<i class="chat-n">' + x.unread + "</i>" : "") + "</span></button>";
  }).join("") : '<div class="chat-empty">还没有学生传讯息。</div>';
}
async function chatOpen(sid) {
  CHAT.sid = sid; CHAT.tsig = "";
  document.querySelectorAll(".chat-row").forEach(function (b) { b.classList.toggle("on", b.getAttribute("onclick").indexOf(sid) >= 0); });
  var s = typeof findStudent === "function" ? findStudent(sid) : null, el = $("chatThread"); if (!el) return;
  el.innerHTML = '<div class="chat-th"><button type="button" class="btn ghost sm chat-back" onclick="CHAT.sid=\'\';pageChat()">‹</button><b>' + esc(s ? s.name : "") + '</b>' + (s ? ' <span class="lvl">' + esc(s.level) + '</span><span class="sp" style="flex:1"></span><button type="button" class="btn ghost sm" onclick="openStudent(' + jsq(sid) + ')">' + uiIcon("user") + '学生资料</button>' : "") + '</div><div id="chatList" class="chat-list"><div class="loading"><i></i><i></i><i></i></div></div>' + chatComposer(true);
  document.querySelector(".chat-t").classList.add("open");
  chatHookFile();
  await chatThreadLoad(true);
  chatInboxLoad();
}
async function chatThreadLoad(scroll) {
  var sid = CHAT.sid; if (!sid) return;
  var q = ++CHAT.q, r = await sb.rpc("chat_thread", { p_student: sid }), el = $("chatList"); if (!el || CHAT.sid !== sid || q < CHAT.qd) return; CHAT.qd = q;   // 换了学生：慢回来的不要写到别人那里
  if (r.error || !r.data) { if (!CHAT.tsig) el.innerHTML = errState(r.error, "chatThreadLoad(true)"); return; }
  var sig = JSON.stringify(r.data.msgs.map(function (m) { return m.id + (m.read_at ? 1 : 0); }));
  if (sig === CHAT.tsig && !scroll) return;
  CHAT.tsig = sig;
  el.innerHTML = chatBubbles(r.data.msgs, true); el.scrollTop = el.scrollHeight;
}

/* ---------- 轮询 + 红点 ---------- */
function chatStartPoll(hash, fn) {
  clearInterval(CHAT.poll);
  CHAT.poll = setInterval(function () { if (location.hash !== hash || document.hidden) return; fn(); }, 15000);
}
function chatTopDot(on) { var b = document.getElementById("chatTop"); if (b) b.classList.toggle("has", !!on); }
async function chatUnreadTick() {
  if (!window.ME || !window.sb || document.hidden) return;
  try {
    if (ME.role === "teacher") {
      var r = await sb.rpc("chat_unread_teacher"); if (r.error) return;
      var n = r.data || 0; chatTopDot(n); if (T && T.chatUnread !== n) { T.chatUnread = n; if (typeof paintNav === "function" && /^#\/t\//.test(location.hash)) paintNav("t", TEACHER_NAV, navActive(), navDots()); }
    } else if (ME.role === "student") {
      var r2 = await sb.rpc("chat_unread_me"); if (r2.error) return;
      var on = (r2.data || 0) > 0; chatTopDot(on);
      if (!!STU_DOTS.chat !== on) { STU_DOTS.chat = on ? "red" : false; chatStuDots(); }
    }
  } catch (e) {}
}
setInterval(chatUnreadTick, 15000);
// 回到 app（切回分页、手机从背景回来）马上检查一次
document.addEventListener("visibilitychange", function () { if (!document.hidden) chatUnreadTick(); });
window.addEventListener("focus", function () { chatUnreadTick(); });
// 推播到了（app 开着的时候）→ 马上更新红点
if (navigator.serviceWorker) navigator.serviceWorker.addEventListener("message", function (e) {
  if (e.data && e.data.type === "push") { chatUnreadTick(); if (/#\/[ts]\/chat/.test(location.hash) && CHAT.poll) { try { (location.hash.indexOf("#/t/") === 0 ? Promise.all([chatInboxLoad(), CHAT.sid ? chatThreadLoad(false) : null]) : chatMyLoad(false)); } catch (_) {} } }
});
setTimeout(chatUnreadTick, 4000);

(function () {
  var css = ".chat-panel{padding:0!important;overflow:hidden;display:flex;flex-direction:column}"
    + ".chat-list{height:min(58vh,520px);overflow-y:auto;padding:12px;display:flex;flex-direction:column;gap:6px;background:var(--panel2)}"
    + ".chat-empty{color:var(--ink3);font-size:13px;text-align:center;margin:auto;padding:20px}"
    + ".chat-day{align-self:center;font-size:11px;color:var(--ink3);background:var(--panel);border-radius:99px;padding:1px 10px;margin:6px 0}"
    + ".chat-b{display:flex}.chat-b.me{justify-content:flex-end}"
    + ".chat-bb{max-width:78%;border-radius:16px;padding:8px 12px;background:var(--panel);border:1px solid var(--line);display:flex;flex-direction:column;gap:4px}"
    + ".chat-b.me .chat-bb{background:var(--accent);color:var(--accent-ink);border-color:transparent}"
    + ".chat-tx{white-space:pre-wrap;overflow-wrap:anywhere;font-size:14.5px;line-height:1.5}"
    + ".chat-bb small{font-size:11.5px;opacity:.85;align-self:flex-end}"
    + ".chat-file{border:1px solid currentColor;background:none;color:inherit;border-radius:10px;padding:5px 10px;min-height:40px;font:inherit;font-size:13px;font-weight:700;cursor:pointer;text-align:left;display:inline-flex;align-items:center;gap:7px;max-width:100%}.chat-file span:last-child{min-width:0;overflow-wrap:anywhere}.chat-file .ui-glyph{width:17px;height:17px;flex:none}"
    + ".chat-comp{border-top:1px solid var(--line);padding:10px;background:var(--panel)}.chat-comp textarea{margin:0;min-height:48px;height:48px;resize:none;border-radius:14px;line-height:1.45}"
    + ".chat-acts{display:flex;gap:8px;align-items:center;margin-top:8px}.chat-acts .btn{min-height:44px;margin:0;display:inline-flex;align-items:center;gap:7px;white-space:nowrap}.chat-acts .ui-glyph{width:18px;height:18px;flex:none}.chat-up{cursor:pointer}@media(max-width:359px){.chat-acts{gap:6px}.chat-acts .btn{padding-left:10px;padding-right:10px;gap:5px}}"
    + ".chat-chip{display:inline-flex;align-items:center;gap:8px;max-width:100%;box-sizing:border-box;border:1px solid var(--line);border-radius:12px;padding:3px 3px 3px 12px;margin-bottom:8px;font-size:13px}.chat-chip b{min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.chat-chip .ui-glyph{width:16px;height:16px;flex:none}.chat-chip button{all:unset;cursor:pointer;width:40px;height:40px;border-radius:9px;display:grid;place-items:center;flex:none}.chat-chip button:hover{background:var(--panel2)}.chat-chip button:focus-visible{outline:2px solid var(--accent)}"
    + ".chat-night{display:flex;align-items:center;gap:8px;background:#fef3c7;color:#92400e;border-radius:12px;padding:8px 12px;font-size:13px;font-weight:700;margin-bottom:10px}.chat-night .ui-glyph{width:18px;height:18px;flex:none}"
    + ".chat-t{display:grid;grid-template-columns:minmax(220px,320px) minmax(0,1fr);gap:12px;align-items:start}"
    + ".chat-inbox{padding:6px!important;max-height:70vh;overflow-y:auto}.chat-thread{padding:0!important;overflow:hidden}"
    + ".chat-row{display:flex;gap:8px;width:100%;text-align:left;background:none;border:0;border-radius:12px;padding:10px;cursor:pointer;color:var(--ink);font:inherit}"
    + ".chat-row:hover,.chat-row.on{background:var(--panel2)}.chat-row .sp{flex:1;min-width:0}.chat-row b{display:block;font-size:14px}"
    + ".chat-row small{display:block;color:var(--ink3);font-size:12px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}"
    + ".chat-meta{display:flex;flex-direction:column;align-items:flex-end;gap:4px}.chat-n{font-style:normal;background:#ef4444;color:#fff;border-radius:99px;font-size:11px;font-weight:800;padding:0 7px}"
    + ".chat-th{display:flex;align-items:center;gap:8px;padding:10px 12px;border-bottom:1px solid var(--line)}.chat-back{display:none}"
    + "@media(max-width:760px){.chat-t{grid-template-columns:1fr}.chat-t.open .chat-inbox{display:none}.chat-t:not(.open) .chat-thread{display:none}.chat-back{display:inline-flex}}";
  var st = document.createElement("style"); st.textContent = css; document.head.appendChild(st);
})();
