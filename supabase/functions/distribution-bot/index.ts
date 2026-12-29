// سؤال الصباح على تيليجرام | distribution-bot | الإصدار v1.0
// تسأل مدير المشرفين كل يوم الساعة 8 صباحًا بتوقيت الرياض: هل الخطة كما هي أم حصل تعديل؟
// «كما هي» تعتمد التوزيع نهائيًا، و«حصل تعديل» تفتح اللوحة ليعدّل ثم يعتمد. ومن لا يجيب لا تُعتمد خطته.
// لا تحمل الرسائل أسماء العمال ولا بياناتهم، بل الأعداد فقط.
//
// الإعداد في Supabase:
//   1) إضافة السر TELEGRAM_BOT_TOKEN في Edge Functions > Secrets. لا يوضع رمز البوت في أي ملف ولا يُرسل في محادثة.
//   2) إيقاف "Verify JWT" لهذه الدالة: رسائل تيليجرام لا تحمل حساب دخول، والحماية هنا بتوقيع خاص بها.
//   3) تشغيل distribution_telegram_v1.0.sql.
//   4) من اللوحة: زر «تنبيه تيليجرام» لربط حساب مدير المشرفين.
const ORIGIN = Deno.env.get("ALLOWED_ORIGIN") ?? "https://yahya3dp-ship-it.github.io";
const DASHBOARD = Deno.env.get("DASHBOARD_URL") ?? "https://yahya3dp-ship-it.github.io/teams-mini-app/dashboard.html";
const TOKEN = Deno.env.get("TELEGRAM_BOT_TOKEN") ?? "";
const BASE = Deno.env.get("SUPABASE_URL") ?? "";
const HOOK = BASE + "/functions/v1/distribution-bot";

type Day = { date: string; approved: boolean; final: boolean; teams: number; workers: number; changed: number; stamp: string };

const reply = (status: number, body: unknown) => Response.json(body, {
  status,
  headers: { "Access-Control-Allow-Origin": ORIGIN, "Access-Control-Allow-Headers": "apikey, authorization, content-type", "Cache-Control": "no-store", Vary: "Origin" },
});

function secretKey(): string {
  try {
    const keys = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    if (keys.default) return keys.default;
  } catch { /* المشاريع التي لا تحتوي إلا على المفتاح القديم */ }
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
}
async function rpc(name: string, args: unknown, headers?: Record<string, string>) {
  const key = secretKey();
  const res = await fetch(BASE + "/rest/v1/rpc/" + name, {
    method: "POST",
    headers: { "Content-Type": "application/json", ...(headers ?? { apikey: key, ...(key.startsWith("sb_") ? {} : { Authorization: "Bearer " + key }) }) },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(10000),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${name} ${res.status}`);
  return text ? JSON.parse(text) : null;
}
// الخطأ يحمل اسم الأمر ورقمه فقط: عنوان الطلب يحتوي على رمز البوت فلا يُكتب في السجلات
async function telegram(method: string, body: unknown = {}) {
  let res: Response;
  try {
    res = await fetch(`${Deno.env.get("TELEGRAM_URL") ?? "https://api.telegram.org"}/bot${TOKEN}/${method}`, {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body), signal: AbortSignal.timeout(10000),
    });
  } catch { throw new Error(`telegram ${method}: network`); }
  const data = await res.json().catch(() => ({}));
  if (!data.ok) throw new Error(`telegram ${method}: ${res.status}`);
  return data.result;
}
// توقيع الرسائل القادمة من تيليجرام، مشتق من رمز البوت فلا يلزم سر آخر
async function hookSecret(): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(TOKEN), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mark = new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode("distribution-bot webhook")));
  return Array.from(mark, (b) => b.toString(16).padStart(2, "0")).join("");
}
function same(a: string, b: string): boolean {
  let diff = a.length ^ b.length;
  for (let i = 0; i < b.length; i++) diff |= (a.charCodeAt(i) || 0) ^ b.charCodeAt(i);
  return diff === 0;
}

const dateText = (v: string) => new Intl.DateTimeFormat("ar-EG-u-ca-gregory-nu-latn", { weekday: "long", day: "numeric", month: "long", timeZone: "UTC" }).format(new Date(v + "T00:00:00Z"));
const OPEN = { text: "فتح لوحة التوزيع", url: DASHBOARD };
const totals = (d: Day) => `توزيع ${dateText(d.date)}\nالفرق: ${d.teams}، العمال: ${d.workers}` + (d.approved ? `\nالفرق التي تغيّرت منذ اعتماد الخطة: ${d.changed}` : "");
function question(d: Day, before = "") {
  if (d.final) return { text: `${before}${totals(d)}\n\nالتوزيع معتمد نهائيًا.`, reply_markup: { inline_keyboard: [[OPEN]] } };
  if (!d.approved) return { text: `${before}${totals(d)}\n\nالتوزيع مسودة لم تُعتمد بعد. راجعه في اللوحة ثم اعتمده.`, reply_markup: { inline_keyboard: [[OPEN]] } };
  return {
    text: `${before}${totals(d)}\n\n` + (d.changed ? "هل التوزيع المحفوظ الآن نهائي، أم يوجد تعديل آخر؟" : "هل الخطة كما هي، أم حصل تعديل؟"),
    reply_markup: { inline_keyboard: [[
      { text: d.changed ? "نهائي، اعتماد" : "كما هي، اعتماد", callback_data: `ok:${d.date}:${d.stamp}` },
      { text: "حصل تعديل", callback_data: "edit:" + d.date },
    ]] },
  };
}

// الربط من اللوحة: رمز الربط يصدره حساب المستخدم نفسه، فتتحقق قاعدة البيانات من دوره
async function link(req: Request): Promise<Response> {
  if (!TOKEN) return reply(503, { error: "token" });
  let code: string;
  try {
    code = await rpc("distribution_telegram_code", {}, { apikey: req.headers.get("apikey") ?? "", Authorization: req.headers.get("authorization") ?? "" });
  } catch { return reply(403, { error: "role" }); }
  const current = (await telegram("getWebhookInfo")).url;
  // البوت مربوط ببرنامج آخر: لا يُقطع عنه
  if (current && current !== HOOK) return reply(409, { error: "used" });
  await telegram("setWebhook", { url: HOOK, secret_token: await hookSecret(), allowed_updates: ["message", "callback_query"] });
  return reply(200, { url: `https://t.me/${(await telegram("getMe")).username}?start=${code}` });
}

async function ask(): Promise<Response> {
  if (!TOKEN) return reply(503, { error: "token" });
  const due = await rpc("distribution_bot_ask", {}) as (Day & { chats: string[] }) | null;
  let sent = 0;
  for (const chat of due?.chats ?? []) {
    try {
      await telegram("sendMessage", { chat_id: chat, ...question(due!, "صباح الخير.\n") });
      sent++;
    } catch (e) {
      console.error("distribution-bot:", (e as Error).message);
      await rpc("distribution_bot_unsent", { p_date: due!.date, p_chat: chat });
    }
  }
  return reply(200, { sent });
}

// deno-lint-ignore no-explicit-any
async function update(u: any) {
  const press = u.callback_query, message = press?.message ?? u.message, chat = message?.chat;
  // المحادثات الخاصة فقط: في المجموعة قد يضغط الزر شخص آخر
  if (chat?.type !== "private" || (press ?? message).from?.id !== chat.id) return;
  const say = (body: Record<string, unknown>) => telegram("sendMessage", { chat_id: chat.id, ...body });
  if (!press) {
    const code = /^\/start ([0-9a-f]{64})$/.exec(message.text ?? "")?.[1];
    if (code) {
      const done = await rpc("distribution_bot_link", { p_code: code, p_chat: chat.id });
      return say({ text: done ? "رُبط حسابك بلوحة توزيع الفرق. سيصلك كل يوم عمل الساعة 8 صباحًا سؤال عن خطة اليوم.\nلعرض حالة اليوم في أي وقت أرسل أي رسالة." : "انتهت صلاحية الرابط أو استُخدم من قبل. أنشئ رابطًا جديدًا من لوحة التوزيع." });
    }
    const day = await rpc("distribution_bot_day", { p_chat: chat.id }) as Day | null;
    if (!day) return say({ text: "هذا الحساب غير مربوط بلوحة توزيع الفرق. الربط من اللوحة: زر «تنبيه تيليجرام» في حساب مدير المشرفين." });
    return say(day.teams ? question(day) : { text: `لا يوجد توزيع محفوظ ليوم ${dateText(day.date)}.`, reply_markup: { inline_keyboard: [[OPEN]] } });
  }
  // تعديل الرسالة نفسها يمنع الضغط على زر قديم. وفشله لا يلغي ما حُفظ
  const edit = (body: Record<string, unknown>) => telegram("editMessageText", { chat_id: chat.id, message_id: message.message_id, ...body }).catch(() => say(body));
  const [, action, date, stamp] = /^(ok|edit|show):(\d{4}-\d{2}-\d{2})(?::([0-9a-f]{16}))?$/.exec(press.data ?? "") ?? [];
  let note = "";
  if (action === "edit" || action === "show") {
    const day = await rpc("distribution_bot_day", { p_chat: chat.id }) as Day | null;
    if (!day) note = "هذا الحساب غير مخوّل.";
    else if (day.date !== date) note = "هذا السؤال ليوم سابق.";
    else if (day.final || action === "show") await edit(question(day));
    else {
      await edit({ text: `${totals(day)}\n\nلم يُعتمد نهائيًا بعد. عدّل التوزيع في اللوحة مع سبب كل تعديل، ثم اضغط «اعتماد نهائي» فيها.`, reply_markup: { inline_keyboard: [[OPEN], [{ text: "حُفظت التعديلات، عرض الحالة", callback_data: "show:" + day.date }]] } });
    }
  } else if (action === "ok") {
    const day = await rpc("distribution_bot_confirm", { p_chat: chat.id, p_date: date, p_stamp: stamp ?? "" });
    if (day.status === "denied") note = "هذا الحساب غير مخوّل.";
    else if (day.status === "old") note = "هذا السؤال ليوم سابق. راجع اللوحة.";
    else if (day.status === "changed") { note = "تغيّر التوزيع بعد هذه الرسالة. راجع الأعداد ثم أكّد."; await edit(question(day)); }
    else if (day.status === "draft") await edit(question(day));
    else { note = "اعتُمد التوزيع نهائيًا."; await edit(question({ ...day, final: true })); }
  }
  await telegram("answerCallbackQuery", { callback_query_id: press.id, text: note }).catch(() => {});
}

async function handle(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return reply(200, {});
  if (req.method !== "POST") return reply(405, { error: "method" });
  try {
    const signed = req.headers.get("x-telegram-bot-api-secret-token");
    if (signed !== null) {
      if (!TOKEN || !same(signed, await hookSecret())) return reply(403, { error: "signature" });
      await update(await req.json());
      return reply(200, {});
    }
    const { action } = await req.json();
    if (action === "ask") return await ask();
    if (action === "link") return req.headers.get("origin") === ORIGIN ? await link(req) : reply(403, { error: "origin" });
    return reply(400, { error: "action" });
  } catch (e) {
    // نوع العطل فقط، من غير أي بيانات. والرمز 500 يجعل تيليجرام يعيد إرسال الرسالة
    console.error("distribution-bot:", e instanceof SyntaxError ? "bad JSON" : (e as Error).message);
    return reply(500, { error: "bot" });
  }
}

Deno.serve(handle);
