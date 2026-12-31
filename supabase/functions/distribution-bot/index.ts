// بوت توزيع الفرق على تيليجرام | distribution-bot | الإصدار v1.1
// 1) سؤال الصباح:
// تسأل مدير المشرفين كل يوم الساعة 8 صباحًا بتوقيت الرياض: هل الخطة كما هي أم حصل تعديل؟
// «كما هي» تعتمد التوزيع نهائيًا، و«حصل تعديل» تفتح اللوحة ليعدّل ثم يعتمد. ومن لا يجيب لا تُعتمد خطته.
// لا تحمل رسائل الصباح أسماء العمال ولا بياناتهم، بل الأعداد فقط.
// 2) ربط حساب كل مشرف ومدخل وعامل برقمه الوظيفي (جديد في v1.1):
// برابط أو رمز QR يصلح مرة واحدة، أو بمشاركة رقم الجوال ثم تأكيد الاسم. ومن لا يُعرف يظهر لمدير المشرفين في اللوحة.
// رسائل العمال بالعربية والإنجليزية والأوردية والبنغالية.
//
// الإعداد في Supabase:
//   1) إضافة السر TELEGRAM_BOT_TOKEN في Edge Functions > Secrets. لا يوضع رمز البوت في أي ملف ولا يُرسل في محادثة.
//   2) إيقاف "Verify JWT" لهذه الدالة: رسائل تيليجرام لا تحمل حساب دخول، والحماية هنا بتوقيع خاص بها.
//   3) تشغيل distribution_telegram_v1.1.sql.
//   4) من اللوحة: زر «تنبيه تيليجرام» لربط حساب مدير المشرفين.
const ORIGIN = Deno.env.get("ALLOWED_ORIGIN") ?? "https://yahya3dp-ship-it.github.io";
const DASHBOARD = Deno.env.get("DASHBOARD_URL") ?? "https://yahya3dp-ship-it.github.io/teams-mini-app/dashboard.html";
const LINK_PAGE = Deno.env.get("LINK_PAGE_URL") ?? "https://yahya3dp-ship-it.github.io/teams-mini-app/telegram-link.html";
const TOKEN = Deno.env.get("TELEGRAM_BOT_TOKEN") ?? "";
const BASE = Deno.env.get("SUPABASE_URL") ?? "";
const HOOK = BASE + "/functions/v1/distribution-bot";

// deno-lint-ignore no-explicit-any
type Any = any;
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
  if (!await connect(true)) return reply(409, { error: "used" });
  return reply(200, { url: await startLink(code) });
}
// استقبال رسائل البوت هنا. البوت المربوط ببرنامج آخر لا يُقطع عنه، فتعود false
async function connect(renew = false): Promise<boolean> {
  const current = (await telegram("getWebhookInfo")).url;
  if (current && current !== HOOK) return false;
  if (renew || !current) await telegram("setWebhook", { url: HOOK, secret_token: await hookSecret(), allowed_updates: ["message", "callback_query"] });
  return true;
}
let username = "";
const startLink = async (code: string) => `https://t.me/${username ||= (await telegram("getMe")).username}?start=${code}`;

// أمر من اللوحة بحساب المستخدم نفسه: قاعدة البيانات تتحقق من دوره، ورسالتها العربية تصل إليه كما هي
async function asUser(req: Request, name: string, args: unknown): Promise<{ data?: Any; error?: Response }> {
  const res = await fetch(BASE + "/rest/v1/rpc/" + name, {
    method: "POST", body: JSON.stringify(args), signal: AbortSignal.timeout(10000),
    headers: { "Content-Type": "application/json", apikey: req.headers.get("apikey") ?? "", Authorization: req.headers.get("authorization") ?? "" },
  });
  const data = await res.json().catch(() => null);
  if (res.ok) return { data };
  return { error: reply(res.status === 401 || res.status === 403 ? 403 : 400, { error: "refused", message: /[\u0600-\u06ff]/.test(data?.message ?? "") ? data.message : "" }) };
}
// رابط شخص واحد لرمز QR في اللوحة
async function workerLink(req: Request, worker: string): Promise<Response> {
  if (!TOKEN) return reply(503, { error: "token" });
  const { data, error } = await asUser(req, "distribution_telegram_worker_code", { p_worker: worker });
  if (error) return error;
  if (!await connect()) return reply(409, { error: "used" });
  return reply(200, { url: await startLink(data.token) });
}
// اختار مدير المشرفين صاحب حساب غير مربوط: يُربط ثم يُبلَّغ صاحبه
async function assign(req: Request, chat: string, worker: string): Promise<Response> {
  const { data, error } = await asUser(req, "distribution_telegram_assign", { p_chat: chat, p_worker: worker });
  if (error) return error;
  const told = await telegram("sendMessage", { chat_id: chat, ...linkedText(data, langOf(data.lang)) }).then(() => true, () => false);
  return reply(200, { told });
}

// ===== رسائل العمال =====
type Lang = "ar" | "en" | "ur" | "bn";
type Person = { code: string; name: string; name_en: string };
const langOf = (v?: string | null): Lang => (["ar", "en", "ur", "bn"].find((x) => v?.toLowerCase().startsWith(x)) ?? "ar") as Lang;
const TEXT: Record<Lang, Record<string, string>> = {
  ar: {
    welcome: "مرحبًا بك في بوت توزيع الفرق.\nلربط حسابك برقمك الوظيفي، امسح رمز QR الذي يعرضه لك مشرفك، أو اضغط زر «مشاركة رقم جوالي» في الأسفل.",
    share: "مشاركة رقم جوالي", own: "شارك رقمك أنت من الزر في الأسفل. لا يُقبل رقم شخص آخر.",
    ask: "هل هذا أنت؟", yes: "نعم، هذا أنا", no: "لا، لست أنا", code: "الرقم الوظيفي",
    linked: "تم ربط حسابك.", wrong: "لست أنا", waiting: "وصل طلبك إلى الإدارة، وستصلك رسالة هنا بعد ربط حسابك.",
    expired: "انتهت صلاحية هذا الرابط أو استُخدم من قبل. اطلب رمزًا جديدًا من مشرفك.",
    other: "حسابك مربوط بعامل آخر. إن كان هذا خطأ فأبلغ مشرفك.", taken: "هذا العامل مربوط بحساب آخر. أبلغ مشرفك.",
    undone: "أُلغي الربط. اطلب رمزك الصحيح من مشرفك.",
  },
  en: {
    welcome: "Welcome to the teams bot.\nTo link your account to your employee number, scan the QR code your supervisor shows you, or press “Share my phone number” below.",
    share: "Share my phone number", own: "Please share your own number with the button below. Another person's number is not accepted.",
    ask: "Is this you?", yes: "Yes, this is me", no: "No, this is not me", code: "Employee number",
    linked: "Your account is linked.", wrong: "This is not me", waiting: "Your request has reached the management. You will get a message here when your account is linked.",
    expired: "This link has expired or was already used. Ask your supervisor for a new code.",
    other: "Your account is linked to another worker. If this is wrong, tell your supervisor.", taken: "This worker is linked to another account. Tell your supervisor.",
    undone: "The link was cancelled. Ask your supervisor for your correct code.",
  },
  ur: {
    welcome: "ٹیموں کے بوٹ میں خوش آمدید۔\nاپنا اکاؤنٹ اپنے ملازم نمبر سے جوڑنے کے لیے اپنے سپروائزر کا دکھایا ہوا QR کوڈ اسکین کریں، یا نیچے «میرا موبائل نمبر بھیجیں» دبائیں۔",
    share: "میرا موبائل نمبر بھیجیں", own: "نیچے دیے گئے بٹن سے اپنا نمبر بھیجیں۔ کسی اور کا نمبر قبول نہیں ہوتا۔",
    ask: "کیا یہ آپ ہیں؟", yes: "جی ہاں، یہ میں ہوں", no: "نہیں، یہ میں نہیں ہوں", code: "ملازم نمبر",
    linked: "آپ کا اکاؤنٹ جڑ گیا ہے۔", wrong: "یہ میں نہیں ہوں", waiting: "آپ کی درخواست انتظامیہ تک پہنچ گئی ہے۔ اکاؤنٹ جڑنے پر آپ کو یہاں پیغام ملے گا۔",
    expired: "یہ لنک ختم ہو چکا ہے یا پہلے استعمال ہو چکا ہے۔ اپنے سپروائزر سے نیا کوڈ لیں۔",
    other: "آپ کا اکاؤنٹ کسی اور ملازم سے جڑا ہوا ہے۔ اگر یہ غلط ہے تو اپنے سپروائزر کو بتائیں۔", taken: "یہ ملازم کسی اور اکاؤنٹ سے جڑا ہوا ہے۔ اپنے سپروائزر کو بتائیں۔",
    undone: "ربط ختم کر دیا گیا ہے۔ اپنے سپروائزر سے اپنا درست کوڈ لیں۔",
  },
  bn: {
    welcome: "টিম বটে স্বাগতম।\nআপনার অ্যাকাউন্ট কর্মী নম্বরের সঙ্গে যুক্ত করতে সুপারভাইজারের দেখানো QR কোড স্ক্যান করুন, অথবা নিচের «আমার মোবাইল নম্বর পাঠান» বোতাম চাপুন।",
    share: "আমার মোবাইল নম্বর পাঠান", own: "নিচের বোতাম দিয়ে নিজের নম্বর পাঠান। অন্য কারও নম্বর গ্রহণ করা হয় না।",
    ask: "এটা কি আপনি?", yes: "হ্যাঁ, এটা আমি", no: "না, এটা আমি নই", code: "কর্মী নম্বর",
    linked: "আপনার অ্যাকাউন্ট যুক্ত হয়েছে।", wrong: "এটা আমি নই", waiting: "আপনার অনুরোধ কর্তৃপক্ষের কাছে পৌঁছেছে। অ্যাকাউন্ট যুক্ত হলে এখানে বার্তা পাবেন।",
    expired: "এই লিংকের মেয়াদ শেষ বা এটি আগেই ব্যবহার হয়েছে। সুপারভাইজারের কাছ থেকে নতুন কোড নিন।",
    other: "আপনার অ্যাকাউন্ট অন্য কর্মীর সঙ্গে যুক্ত। ভুল হলে সুপারভাইজারকে জানান।", taken: "এই কর্মী অন্য অ্যাকাউন্টের সঙ্গে যুক্ত। সুপারভাইজারকে জানান।",
    undone: "সংযোগ বাতিল হয়েছে। সুপারভাইজারের কাছ থেকে আপনার সঠিক কোড নিন।",
  },
};
const LANGS: [Lang, string][] = [["ar", "العربية"], ["en", "English"], ["ur", "اردو"], ["bn", "বাংলা"]];
// \u2068 و\u2069 تعزلان الاسم والرقم عن اتجاه السطر
const who = (p: Person, l: Lang) => `\u2068${l === "ar" ? p.name : p.name_en}\u2069\n${TEXT[l].code}: \u2068${p.code}\u2069`;
// رمز العامل داخل الزر: الحد 64 بايت لكل زر في تيليجرام
const fits = (code: string) => new TextEncoder().encode(code).length <= 60;
function linkedText(p: Person, l: Lang) {
  return { text: `${TEXT[l].linked}\n${who(p, l)}`, ...(fits(p.code) ? { reply_markup: { inline_keyboard: [[{ text: TEXT[l].wrong, callback_data: "x:" + p.code }]] } } : {}) };
}
const shareButton = (l: Lang) => ({ keyboard: [[{ text: TEXT[l].share, request_contact: true }]], resize_keyboard: true, one_time_keyboard: true });
const TEAM_BUTTON = { inline_keyboard: [[{ text: "ربط عمال فرقي", callback_data: "team" }]] };

// عمال فرق المشرف غير المربوطين، زر لكل عامل
function teamList(t: { total: number; linked: number; workers: Person[] }) {
  const again = [{ text: "تحديث القائمة", callback_data: "team" }];
  if (!t.total) return { text: "لا يوجد عمال في فرقك اليوم أو في الأيام القادمة. تظهر القائمة بعد حفظ التوزيع.", reply_markup: { inline_keyboard: [again] } };
  const left = t.workers.filter((w) => fits(w.code));
  return {
    text: `عمال فرقك: ${t.total}، المربوطون: ${t.linked}.\n` + (left.length ? "اختر العامل لعرض رمزه، ثم اطلب منه مسحه بكاميرا جواله والضغط على «ابدأ» (Start)." : "كل عمال فرقك مربوطون."),
    reply_markup: { inline_keyboard: [...left.slice(0, 90).map((w) => [{ text: `${w.name} (${w.code})`, callback_data: "w:" + w.code }]), again] },
  };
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

async function update(u: Any) {
  const press = u.callback_query, message = press?.message ?? u.message, chat = message?.chat, from = (press ?? message)?.from;
  // المحادثات الخاصة فقط: في المجموعة قد يضغط الزر شخص آخر
  if (chat?.type !== "private" || from?.id !== chat.id) return;
  const say = (body: Record<string, unknown>) => telegram("sendMessage", { chat_id: chat.id, ...body });
  // تعديل الرسالة نفسها يمنع الضغط على زر قديم. وفشله لا يلغي ما حُفظ
  const edit = (body: Record<string, unknown>) => telegram("editMessageText", { chat_id: chat.id, message_id: message.message_id, ...body }).catch(() => say(body));
  const account = { p_name: [from.first_name, from.last_name].filter(Boolean).join(" "), p_username: from.username ?? "" };
  if (press) {
    const note = await pressed(press.data ?? "", chat.id, account, say, edit, from.language_code);
    await telegram("answerCallbackQuery", { callback_query_id: press.id, text: note }).catch(() => {});
    return;
  }

  const start = /^\/start ([0-9a-f]{64}|w[0-9a-f]{32})$/.exec(message.text ?? "")?.[1];
  if (start && !start.startsWith("w")) {
    const done = await rpc("distribution_bot_link", { p_code: start, p_chat: chat.id });
    return say({ text: done ? "رُبط حسابك بلوحة توزيع الفرق. سيصلك كل يوم عمل الساعة 8 صباحًا سؤال عن خطة اليوم.\nلعرض حالة اليوم في أي وقت أرسل أي رسالة." : "انتهت صلاحية الرابط أو استُخدم من قبل. أنشئ رابطًا جديدًا من لوحة التوزيع." });
  }
  const me = await rpc("distribution_bot_me", { p_chat: chat.id }) as { worker: Person | null; supervisor: boolean; lang: string | null; waiting: boolean };
  const l = langOf(me.lang ?? from.language_code);

  if (start) {
    const v = await rpc("distribution_bot_worker_start", { p_chat: chat.id, p_code: start });
    if (v.status !== "linked") return say({ text: TEXT[l][v.status] });
    await say(linkedText(v, l));
    if ((await rpc("distribution_bot_me", { p_chat: chat.id })).supervisor) await say({ text: "أنت من المشرفين. اربط عمال فرقك من هذا الزر:", reply_markup: TEAM_BUTTON });
    return;
  }
  if (message.contact) {
    // تيليجرام يضع user_id في جهة الاتصال، فلا يُقبل إلا رقم صاحب الحساب نفسه. والرسالة المحوّلة قد تكون لغيره
    if (message.contact.user_id !== from.id || message.forward_origin) return say({ text: TEXT[l].own, reply_markup: shareButton(l) });
    const v = await rpc("distribution_bot_phone", { p_chat: chat.id, p_phone: message.contact.phone_number, ...account });
    if (v.status === "linked") return say(linkedText(v, l));
    if (v.status === "ask" && fits(v.code)) {
      return say({ text: `${TEXT[l].ask}\n${who(v, l)}`, reply_markup: { inline_keyboard: [[{ text: TEXT[l].yes, callback_data: "y:" + v.code }], [{ text: TEXT[l].no, callback_data: "n:" + v.code }]] } });
    }
    return say({ text: TEXT[l].waiting, reply_markup: { remove_keyboard: true } });
  }

  const day = await rpc("distribution_bot_day", { p_chat: chat.id }) as Day | null;
  if (day) await say(day.teams ? question(day) : { text: `لا يوجد توزيع محفوظ ليوم ${dateText(day.date)}.`, reply_markup: { inline_keyboard: [[OPEN]] } });
  if (me.supervisor) return say({ text: `${TEXT.ar.linked}\n${who(me.worker!, "ar")}`, reply_markup: TEAM_BUTTON });
  if (me.worker) return say(linkedText(me.worker, l));
  if (day) return;
  if (me.waiting) return say({ text: TEXT[l].waiting });
  await welcome(say, l);
}

type Say = (body: Record<string, unknown>) => Promise<unknown>;
async function welcome(say: Say, l: Lang) {
  await say({ text: TEXT[l].welcome, reply_markup: shareButton(l) });
  await say({ text: LANGS.map(([, name]) => name).join(" | "), reply_markup: { inline_keyboard: [LANGS.map(([id, text]) => ({ text, callback_data: "lang:" + id }))] } });
}

// الضغط على زر. تعود بنص التنبيه القصير إن وُجد
async function pressed(data: string, chat: number, account: { p_name: string; p_username: string }, say: Say, edit: Say, device?: string): Promise<string> {
  const own = /^(lang|x|y|n|w):(.+)$/s.exec(data);
  if (own || data === "team") {
    const [, action, value] = own ?? [];
    if (action === "lang") {
      const l = langOf(value);
      await rpc("distribution_bot_lang", { p_chat: chat, p_lang: l });
      await say({ text: TEXT[l].welcome, reply_markup: shareButton(l) });
      return "";
    }
    if (action === "w") {
      const v = await rpc("distribution_bot_team_code", { p_chat: chat, p_worker: value });
      if (v.status === "denied") return "هذا العامل ليس في فرقك الآن. حدّث القائمة.";
      if (v.status === "linked") return "هذا العامل مربوط بالفعل. حدّث القائمة.";
      const link = await startLink(v.token);
      // الرمز بعد # لا يصل إلى أي خادم
      await say({
        text: `رمز العامل: ${v.name}\nالرقم الوظيفي: \u2068${v.code}\u2069\n\nافتح الرمز واطلب من العامل نفسه مسحه بكاميرا جواله. يصلح مرة واحدة لمدة 24 ساعة، فلا ترسله إلى شخص آخر.`,
        reply_markup: { inline_keyboard: [[{ text: "عرض رمز QR", url: `${LINK_PAGE}#${new URL(link).pathname.slice(1)}.${v.token}` }]] },
      });
      return "";
    }
    if (!action) {
      const team = await rpc("distribution_bot_team", { p_chat: chat });
      if (!team) return "هذه القائمة للمشرفين فقط.";
      await edit(teamList(team));
      return "";
    }
    const me = await rpc("distribution_bot_me", { p_chat: chat });
    const l = langOf(me.lang ?? device);
    if (action === "x") {
      if (await rpc("distribution_bot_not_me", { p_chat: chat, p_worker: value, ...account })) await edit({ text: TEXT[l].undone });
      return "";
    }
    const v = await rpc("distribution_bot_phone_answer", { p_chat: chat, p_worker: value, p_yes: action === "y" });
    await edit(v.status === "linked" ? linkedText(v, l) : { text: TEXT[l][v.status] });
    if (v.status === "linked" && !me.worker && (await rpc("distribution_bot_me", { p_chat: chat })).supervisor) await say({ text: "أنت من المشرفين. اربط عمال فرقك من هذا الزر:", reply_markup: TEAM_BUTTON });
    return "";
  }

  const [, action, date, stamp] = /^(ok|edit|show):(\d{4}-\d{2}-\d{2})(?::([0-9a-f]{16}))?$/.exec(data) ?? [];
  let note = "";
  if (action === "edit" || action === "show") {
    const day = await rpc("distribution_bot_day", { p_chat: chat }) as Day | null;
    if (!day) note = "هذا الحساب غير مخوّل.";
    else if (day.date !== date) note = "هذا السؤال ليوم سابق.";
    else if (day.final || action === "show") await edit(question(day));
    else {
      await edit({ text: `${totals(day)}\n\nلم يُعتمد نهائيًا بعد. عدّل التوزيع في اللوحة مع سبب كل تعديل، ثم اضغط «اعتماد نهائي» فيها.`, reply_markup: { inline_keyboard: [[OPEN], [{ text: "حُفظت التعديلات، عرض الحالة", callback_data: "show:" + day.date }]] } });
    }
  } else if (action === "ok") {
    const day = await rpc("distribution_bot_confirm", { p_chat: chat, p_date: date, p_stamp: stamp ?? "" });
    if (day.status === "denied") note = "هذا الحساب غير مخوّل.";
    else if (day.status === "old") note = "هذا السؤال ليوم سابق. راجع اللوحة.";
    else if (day.status === "changed") { note = "تغيّر التوزيع بعد هذه الرسالة. راجع الأعداد ثم أكّد."; await edit(question(day)); }
    else if (day.status === "draft") await edit(question(day));
    else { note = "اعتُمد التوزيع نهائيًا."; await edit(question({ ...day, final: true })); }
  }
  return note;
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
    const { action, worker, chat } = await req.json();
    if (action === "ask") return await ask();
    if ((action === "worker_link" || action === "assign") && req.headers.get("origin") !== ORIGIN) return reply(403, { error: "origin" });
    if (action === "worker_link") return await workerLink(req, String(worker));
    if (action === "assign") return await assign(req, String(chat), String(worker));
    if (action === "link") return req.headers.get("origin") === ORIGIN ? await link(req) : reply(403, { error: "origin" });
    return reply(400, { error: "action" });
  } catch (e) {
    // نوع العطل فقط، من غير أي بيانات. والرمز 500 يجعل تيليجرام يعيد إرسال الرسالة
    console.error("distribution-bot:", e instanceof SyntaxError ? "bad JSON" : (e as Error).message);
    return reply(500, { error: "bot" });
  }
}

Deno.serve(handle);
