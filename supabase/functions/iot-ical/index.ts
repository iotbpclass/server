// 自动工程实作课 · 📆 日历订阅（.ics）
// Supabase → Edge Functions → 名字：iot-ical
// 要关掉「Verify JWT」（日历 app 来拿的时候没有登入，用网址里的 ?t=token 认人）
// 配 setup4e.sql；买零件提醒和课名要 setup_v9_skill_names.sql（2026-12-30）。没跑的话其他照旧
//
// GET https://<项目>.supabase.co/functions/v1/iot-ical?t=<token>
//   → text/calendar：上课、补课、复习课、成品化、停课（STATUS:CANCELLED）、成品化选作品锁定日（全天）
//   → 只有老师的：上课前 14 天「买零件」（全天）。过了那天还没买够，就跟着今天走，买够了自己消失
// 每个事件的 UID 用「班 + 日期」，所以停课 / 换周之后订阅端是更新同一个事件，不会变成新的一个

const TZ = "Asia/Kuala_Lumpur";
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS",
};
const LOCK_DAYS = 14;   // 成品化第一堂前 14 天锁定（跟带回家规则一样）
const BUY_DAYS = 14;    // 上课前 2 个星期提醒买零件
const PAST_DAYS = 90;   // 过去的课只留 90 天

type Row = { d: string; kind: string; week?: string; t_start?: string; t_end?: string; note?: string };
type Cls = { id: string; name: string; level: string; t_start: string; t_end: string; plan: unknown };
type Buy = { cid: string; cls: string; level: string; week: string; d: string; items: { n: string; q: number; u?: string }[]; uncounted?: string[] };
type Feed = { role: string; student: string; today: string; location: string; classes: Cls[]; errors?: string[]; buy?: Buy[]; topics?: Record<string, Record<string, string>> };
type Curr = Record<string, string[]>;   // level → 36 个课题

/* ---------------- 小工具 ---------------- */
function addDays(iso: string, n: number) {
  const d = new Date(iso + "T00:00:00Z");
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}
function md(iso: string) { return Number(iso.slice(5, 7)) + "/" + Number(iso.slice(8, 10)); }
function hm(v: unknown) { const s = String(v ?? "").slice(0, 5); return /^([01]\d|2[0-3]):[0-5]\d$/.test(s) ? s : ""; }
function esc(v: unknown) {
  return String(v ?? "").replace(/\\/g, "\\\\").replace(/;/g, "\\;").replace(/,/g, "\\,").replace(/\r?\n/g, "\\n");
}
// 每行最多 75 bytes（UTF-8），中文不能切一半
function fold(line: string) {
  const enc = new TextEncoder();
  if (enc.encode(line).length <= 75) return line;
  const out: string[] = [];
  let cur = "", size = 0, limit = 75;
  for (const ch of line) {
    const n = enc.encode(ch).length;
    if (size + n > limit) { out.push(cur); cur = ""; size = 0; limit = 74; }   // 续行前面有一个空格
    cur += ch; size += n;
  }
  out.push(cur);
  return out.join("\r\n ");
}
function stampUTC(d = new Date()) { return d.toISOString().replace(/[-:]/g, "").replace(/\.\d+Z$/, "Z"); }
function local(iso: string, t: string) { return iso.replace(/-/g, "") + "T" + t.replace(":", "") + "00"; }

// plan 可能是一列一列（class_plan 回 table）或包成 {"class_plan":[...]}（回 jsonb）
function rowsOf(plan: unknown): Row[] {
  let a: unknown = plan;
  if (Array.isArray(a) && a.length === 1 && a[0] && typeof a[0] === "object" && !("d" in (a[0] as object))) {
    const v = Object.values(a[0] as object)[0];
    if (Array.isArray(v)) a = v;
  }
  if (!Array.isArray(a)) return [];
  return a.filter((x) => x && typeof x === "object" && /^\d{4}-\d{2}-\d{2}/.test(String((x as Row).d)))
    .map((x) => ({ ...(x as Row), d: String((x as Row).d).slice(0, 10) }));
}

// course.json → 每个 Level 的 36 周课题（跟网页的 buildCurriculum 一样：没列出的周 = 下一个有列的课题「（前段）」）
function buildTopics(raw: Record<string, { w?: string[]; topics?: string[] }>): Curr {
  const out: Curr = {};
  for (const level of Object.keys(raw || {})) {
    const data = raw[level] || {}, listed: Record<string, string> = {};
    (data.w || []).forEach((w, i) => { listed[String(w)] = (data.topics || [])[i] || ""; });
    const arr: string[] = [];
    for (let n = 1; n <= 36; n++) {
      const w = "W" + n;
      if (w in listed) { arr.push(listed[w]); continue; }
      let t = "";
      for (let k = n + 1; k <= 36; k++) if (("W" + k) in listed) { t = listed["W" + k] + "（前段）"; break; }
      arr.push(t);
    }
    out[level] = arr;
  }
  return out;
}
function topicOf(curr: Curr, level: string, week?: string) {
  const m = /^W(\d+)$/.exec(String(week || ""));
  return m && curr[level] ? (curr[level][Number(m[1]) - 1] || "") : "";
}

/* ---------------- 做 .ics ---------------- */
export function buildIcs(feed: Feed, curr: Curr, now = new Date()): string {
  const L: string[] = [];
  const push = (s: string) => L.push(fold(s));
  const stamp = stampUTC(now);
  const teacher = feed.role === "teacher";
  const from = addDays(feed.today, -PAST_DAYS);
  const calName = teacher ? "IoT 课程" : "IoT 课程" + (feed.classes[0] ? " · " + feed.classes[0].name : "");

  push("BEGIN:VCALENDAR");
  push("VERSION:2.0");
  push("PRODID:-//iotbpclass//IoT 课程助手//ZH");
  push("CALSCALE:GREGORIAN");
  push("METHOD:PUBLISH");
  push("X-WR-CALNAME:" + esc(calName));
  push("X-WR-TIMEZONE:" + TZ);
  push("REFRESH-INTERVAL;VALUE=DURATION:PT1H");
  push("X-PUBLISHED-TTL:PT1H");
  push("BEGIN:VTIMEZONE");
  push("TZID:" + TZ);
  push("X-LIC-LOCATION:" + TZ);
  push("BEGIN:STANDARD");
  push("DTSTART:19820101T000000");
  push("TZOFFSETFROM:+0800");
  push("TZOFFSETTO:+0800");
  push("TZNAME:+08");
  push("END:STANDARD");
  push("END:VTIMEZONE");

  const ev = (o: { uid: string; summary: string; date: string; start?: string; end?: string; desc?: string; cancelled?: boolean; free?: boolean; loc?: boolean }) => {
    push("BEGIN:VEVENT");
    push("UID:" + o.uid);
    push("DTSTAMP:" + stamp);
    if (o.start && o.end) {
      push("DTSTART;TZID=" + TZ + ":" + local(o.date, o.start));
      push("DTEND;TZID=" + TZ + ":" + local(o.date, o.end));
    } else {
      push("DTSTART;VALUE=DATE:" + o.date.replace(/-/g, ""));
      push("DTEND;VALUE=DATE:" + addDays(o.date, 1).replace(/-/g, ""));
    }
    push("SUMMARY:" + esc(o.summary));
    if (o.desc) push("DESCRIPTION:" + esc(o.desc));
    if (o.loc && feed.location) push("LOCATION:" + esc(feed.location));
    push("STATUS:" + (o.cancelled ? "CANCELLED" : "CONFIRMED"));
    push("TRANSP:" + (o.free || o.cancelled ? "TRANSPARENT" : "OPAQUE"));
    push("END:VEVENT");
  };

  const locks = new Set<string>();
  for (const c of feed.classes) {
    for (const r of rowsOf(c.plan)) {
      if (r.d < from) continue;
      const start = hm(r.t_start) || hm(c.t_start), end = hm(r.t_end) || hm(c.t_end);
      const timed = !!(start && end && end > start);
      const uid = "lesson-" + c.id + "-" + r.d.replace(/-/g, "") + "@iotclass";
      const base = { uid, date: r.d, start: timed ? start : "", end: timed ? end : "", loc: true };

      if (r.kind === "lesson") {
        const topic = ((feed.topics || {})[c.level] || {})[r.week || ""] || topicOf(curr, c.level, r.week);   // 课程编辑里的课名优先，没有才看旧的 course.json
        const extra = r.note === "补课" ? "（补课）" : r.note === "12月补课" ? "（12 月补课）" : "";
        ev({ ...base,
          summary: c.name + " · " + (r.week || "") + (topic ? " " + topic : "") + extra,
          desc: c.level + " · " + (r.week || "") + (topic ? "\n" + topic : "") + (extra ? "\n" + extra : "") });
      } else if (r.kind === "review") {
        ev({ ...base, summary: "📚 " + c.name + " · 复习课", desc: "复习周（不算课程周），可以补做旧周" });
      } else if (r.kind === "fin") {
        ev({ ...base, summary: "📦 " + c.name + " · 成品化" + (r.note ? " " + r.note : ""), desc: r.note === "1 / 2" ? "成品化第一堂：先装好、贴名字，下一堂做完（不算课程周）" : r.note === "2 / 2" ? "成品化第二堂：做完带回家（不算课程周）" : "成品化：挑一件作品装好带回家（不算课程周）" });
        if (r.note === "2 / 2") continue;   // 两堂算同一次，锁定日看第一堂
        const lock = addDays(r.d, -LOCK_DAYS - (teacher ? 0 : 1));   // 学生看的是「最后一天可以选」= 锁定前一天（跟 app 一样）
        const key = teacher ? lock : c.id + lock;
        if (lock >= from && !locks.has(key)) {
          locks.add(key);
          ev({
            uid: "lock-" + (teacher ? "all" : c.id) + "-" + r.d.replace(/-/g, "") + "@iotclass",
            date: lock, free: true,
            summary: teacher
              ? "🛒 成品化选作品锁定 · 去买零件（" + md(r.d) + " 成品化）"
              : "📦 选带回家作品：最后一天（" + md(r.d) + " 成品化）",
            desc: teacher
              ? "学生的带回家选择今天锁定，照锁定的清单去买零件。"
              : "今天是最后一天，明天就锁定。还没选的话，打开 IoT 课程助手 → 更多 → 作品带回家。",
          });
        }
      } else if (r.kind === "cancel") {
        ev({ ...base, summary: "⛔ " + c.name + " · 停课", desc: r.note ? String(r.note) : "这堂停课", cancelled: true });
      }
      // holiday / fifth / dec / over：本来就没课，不放（之前放过的同一天课程会从订阅里消失）
    }
  }
  // 买零件（老师才有）
  if (teacher) {
    for (const b of feed.buy || []) {
      const items = b.items || [], un = b.uncounted || [];
      if (!items.length && !un.length) continue;
      const due = addDays(b.d, -BUY_DAYS);
      ev({
        uid: "buy-" + b.cid + "-" + b.d.replace(/-/g, "") + "@iotclass",
        date: due < feed.today ? feed.today : due, free: true,
        summary: "🛒 " + (items.length ? "买零件：" + b.week + " 缺 " + items.length + " 样" : "先点货：" + b.week + " 有 " + un.length + " 样没点过") + "（" + md(b.d) + " 上课）",
        desc: [b.cls + " · " + b.week + " · " + md(b.d)]
          .concat(items.map((x) => x.n + " 缺 " + x.q + (x.u ? " " + x.u : "")))
          .concat(un.length ? ["还没点货：" + un.join("、")] : [])
          .concat(["", "这里没算备用的。要买多少看 app：作品带回家 → 零件库存 → 采购"]).join("\n"),
      });
    }
  }
  push("END:VCALENDAR");
  return L.join("\r\n") + "\r\n";
}

/* ---------------- 服务器 ---------------- */
let courseCache: { at: number; curr: Curr } | null = null;

function text(body: string, status: number) {
  return new Response(body, { status, headers: { ...CORS, "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store" } });
}

if (typeof Deno !== "undefined") {
  Deno.serve(async (req) => {
    if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
    if (req.method !== "GET" && req.method !== "HEAD") return text("method", 405);
    try {
      const token = new URL(req.url).searchParams.get("t") || "";
      if (!/^[0-9a-f]{40}$/.test(token)) return text("这条日历网址不对。", 404);

      const { createClient } = await import("npm:@supabase/supabase-js@2");
      const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
        { auth: { persistSession: false, autoRefreshToken: false } });

      const r = await admin.rpc("svc_ical_feed", { p_token: token });
      if (r.error) throw r.error;
      if (!r.data) return text("这条日历网址已经失效（可能重设过了），请到 IoT 课程助手拿新的。", 404);
      const feed = r.data as Feed;
      if (feed.errors && feed.errors.length) console.error("feed:", feed.errors.join(" | "));

      // 课名数据库没有的，才看 course.json（私人空间），10 分钟读一次
      if (!courseCache || Date.now() - courseCache.at > 600000) {
        let curr: Curr = {};
        try {
          const f = await admin.storage.from("private-assets").download("course.json");
          if (!f.error && f.data) curr = buildTopics((JSON.parse(await f.data.text()) || {}).curriculum || {});
        } catch (e) { console.error("course.json:", e); }
        courseCache = { at: Date.now(), curr };
      }

      const body = buildIcs(feed, courseCache.curr);
      return new Response(req.method === "HEAD" ? null : body, {
        status: 200,
        headers: {
          ...CORS,
          "Content-Type": "text/calendar; charset=utf-8",
          "Content-Disposition": 'inline; filename="iot-class.ics"',
          "Cache-Control": "private, max-age=300",
        },
      });
    } catch (e) {
      console.error(e);
      return text("日历暂时拿不到，等一下再试。", 500);
    }
  });
}
