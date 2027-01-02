/* 器材费（作品带回家 → 器材费）：一人一年一笔，打勾就记下日期时间。资料在 equip_fees（setup_v9_equip_fee.sql），只有老师读得到 */
var FEE = { year: 0, rows: null, only: false, busy: {}, seq: 0 }, FEE_RM = 300;
function feeRM(n) { return "RM" + Number(n).toLocaleString("en-US"); }
function feeLocal(iso) { return new Date(new Date(iso).getTime() + 8 * 3600000).toISOString().slice(0, 16); }   // 一律照马来西亚时间
function feeWhen(iso) { return feeLocal(iso).replace("T", "　"); }
function feeRow(sid) { return (FEE.rows || {})[sid] || { amount: FEE_RM, paid_at: null }; }

async function pageFee() {
  if (!FEE.year) FEE.year = Math.max(2027, Number(todayMYT().slice(0, 4)));
  if (FEE.rows) feeDraw(); else $("app").innerHTML = feeHead() + '<div class="card"><div class="loading"><i></i><i></i><i></i></div></div>';
  var seq = ++FEE.seq, epoch = SESSION_EPOCH, r;
  try { r = await sb.from("equip_fees").select("student_id,amount,paid_at").eq("year", FEE.year); } catch (e) { r = { error: e }; }
  if (seq !== FEE.seq || !sessionAlive(epoch) || location.hash !== "#/t/fee") return;
  if (r.error) {
    if (!FEE.rows) $("app").innerHTML = feeHead() + '<div class="card">' + (/equip_fees/.test(r.error.message || "") ? emptyState("none", "还差一步", "先到 Supabase 跑 setup_v9_equip_fee.sql，再重新打开这一页。") : errState(friendlyDbError(r.error), "pageFee()")) + "</div>";
    else toast("读不到最新的，下面是之前的资料", true);
    return;
  }
  var m = {}; (r.data || []).forEach(function (x) { m[x.student_id] = x; });
  FEE.rows = m; feeDraw();
}
function feeHead() {
  var now = Number(todayMYT().slice(0, 4)), ys = []; for (var y = 2027; y <= Math.max(2027, now + 1); y++) ys.push(y);
  var ip = infoPair("<b>打勾</b> = 收到了，日期和时间自动记下。点日期可以改成真正收钱的时间。<br><b>点金额</b>可以改：半途插班的 RM200 / RM100。<br>只有你看得到，学生和家长都看不到。");
  return thNavHTML("fee", '<select id="feeY" aria-label="哪一年" onchange="FEE.year=+this.value;FEE.rows=null;pageFee()">' + ys.map(function (y) { return '<option value="' + y + '"' + (y === FEE.year ? " selected" : "") + ">" + y + " 年</option>"; }).join("") + "</select>", ip);
}
function feeGroups() {
  var seen = {}, g = classesByNow().filter(function (c) { return !c.archived && !c.demo && studentsOf(c).length; }).map(function (c) { return { name: c.name, list: studentsOf(c) }; });
  g.forEach(function (x) { x.list.forEach(function (s) { seen[s.id] = 1; }); });
  var out = Object.keys(FEE.rows).filter(function (id) { return !seen[id] && FEE.rows[id].paid_at; }).map(function (id) { return findStudent(id) || { id: id, name: "（找不到名字）" }; });
  if (out.length) g.push({ name: "退班／没有班的", list: out });   // 付过钱的不能不见
  return g;
}
function feeDraw() {
  var n = 0, tot = 0, got = 0, want = 0, G = feeGroups();
  G.forEach(function (x) { x.list.forEach(function (s) { var r = feeRow(s.id); tot++; if (r.paid_at) { n++; got += r.amount; } else want += r.amount; }); });
  var h = feeHead() + '<div class="card fee-sum"><div><small>付了</small><b>' + n + " / " + tot + " 人</b></div><div><small>已收</small><b>" + feeRM(got) + '</b></div><div class="' + (want ? "w" : "") + '"><small>还没收</small><b>' + feeRM(want) + '</b></div><button type="button" class="btn sm' + (FEE.only ? "" : " ghost") + '" aria-pressed="' + FEE.only + '" onclick="FEE.only=!FEE.only;feeDraw()">只看没付的</button></div>';
  if (!tot) h += '<div class="card">' + emptyState("none", "还没有学生", "班里加了学生，就会出现在这里。") + "</div>";
  G.forEach(function (x) {
    var k = x.list.filter(function (s) { return feeRow(s.id).paid_at; }).length, L = FEE.only ? x.list.filter(function (s) { return !feeRow(s.id).paid_at; }) : x.list;
    if (FEE.only && !L.length) return;
    h += '<div class="card fee-c"><h2>' + esc(x.name) + '<span class="muted">' + k + " / " + x.list.length + "</span></h2>" + L.map(function (s) {
      var r = feeRow(s.id), q = jsq(s.id), dis = FEE.busy[s.id] ? " disabled" : "";
      return '<div class="fee-r' + (r.paid_at ? " on" : "") + '"><button type="button" class="fee-k" role="checkbox" aria-checked="' + !!r.paid_at + '" aria-label="' + esc(s.name) + ' 付了器材费" onclick="feeTick(' + q + ')"' + dis + ">" + (r.paid_at ? "✓" : "") + '</button><div class="n"><b>' + esc(s.name) + "</b><small>" + (r.paid_at ? '<button type="button" class="fee-d" title="改日期时间" onclick="feeDate(' + q + ')"' + dis + ">" + feeWhen(r.paid_at) + "</button>" : "还没付") + '</small></div><button type="button" class="fee-a" title="改金额" onclick="feeAmt(' + q + ')"' + dis + ">" + feeRM(r.amount) + "</button></div>";
    }).join("") + "</div>";
  });
  if (FEE.only && tot && n === tot) h += '<div class="card">' + emptyState("none", "全部都付了", "") + "</div>";
  var y = window.scrollY; $("app").innerHTML = h; window.scrollTo(0, y);
}
async function feeSave(sid, patch) {
  if (FEE.busy[sid]) return { ok: false, error: "还在存，等一下" };
  var yr = FEE.year, r0 = feeRow(sid), row = { student_id: sid, year: yr, amount: r0.amount, paid_at: r0.paid_at, updated_at: new Date().toISOString() }, r;
  Object.keys(patch).forEach(function (k) { row[k] = patch[k]; });
  FEE.busy[sid] = 1;
  try { r = await sb.from("equip_fees").upsert(row, { onConflict: "student_id,year" }); } catch (e) { r = { error: e }; }
  delete FEE.busy[sid];
  if (!r.error && FEE.rows && FEE.year === yr) { FEE.seq++; FEE.rows[sid] = row; }
  if (location.hash === "#/t/fee" && FEE.rows) feeDraw();
  return r.error ? { ok: false, error: "没有存到：" + friendlyDbError(r.error) } : { ok: true };
}
async function feeTick(sid) {
  var r = feeRow(sid), s = findStudent(sid) || { name: "" };
  if (r.paid_at && !await ask({ title: "取消 " + s.name + " 的勾？", text: "会变回「还没付」，" + feeWhen(r.paid_at) + " 这个时间也会拿掉。", yes: "取消勾", danger: true })) return;
  var on = !r.paid_at, j = await feeSave(sid, { paid_at: on ? new Date().toISOString() : null });
  toast(j.ok ? on ? s.name + " 收到了 " + feeRM(r.amount) : s.name + " 改回还没付" : j.error, !j.ok);
}
function feeForm(title, inner, read) {
  var b = openSheet("<h2>" + esc(title) + "</h2>" + inner + '<div id="feeMsg" class="err" style="display:none"></div><div class="acts"><button class="btn ghost" type="button" onclick="closeSheets()">取消</button><button class="btn" type="button" id="feeOk">存</button></div>');
  b.querySelector("#feeOk").onclick = async function () {
    var btn = this, v = read(b); btn.disabled = true;
    var j = v.error ? { ok: false, error: v.error } : await feeSave(v.sid, v.patch);
    if (j.ok) { b.close(); toast("✓ 存好了"); return; }
    var m = b.querySelector("#feeMsg"); m.style.display = ""; m.textContent = j.error; btn.disabled = false;
  };
}
function feeDate(sid) {
  var s = findStudent(sid) || { name: "" };
  feeForm(s.name + " · 什么时候收的", '<label for="feeAt">日期和时间</label><input id="feeAt" type="datetime-local" value="' + feeLocal(feeRow(sid).paid_at) + '">', function (b) {
    var v = b.querySelector("#feeAt").value, t = new Date(v + ":00+08:00");
    if (!v || isNaN(t)) return { error: "日期和时间都要填" };
    if (t > Date.now() + 60000) return { error: "这个时间还没到" };
    return { sid: sid, patch: { paid_at: t.toISOString() } };
  });
}
function feeAmt(sid) {
  var s = findStudent(sid) || { name: "" };
  feeForm(s.name + " · 器材费多少", '<div class="fee-q">' + [300, 200, 100].map(function (n) { return '<button type="button" class="btn ghost sm" onclick="$(\'feeN\').value=' + n + '">RM' + n + "</button>"; }).join("") + '</div><label for="feeN">金额（RM）</label><input id="feeN" type="number" min="0" max="9999" step="1" inputmode="numeric" value="' + feeRow(sid).amount + '">', function (b) {
    var v = b.querySelector("#feeN").value; if (!/^\d{1,4}$/.test(v)) return { error: "金额要 0–9999 的整数" };
    return { sid: sid, patch: { amount: +v } };
  });
}
