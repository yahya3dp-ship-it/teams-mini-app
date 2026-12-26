// قراءة بيانات الإقامة من الصورة | read-iqama-azure | الإصدار v1.0 | نسخة احتياطية غير منشورة
// تستقبل صورة JPEG من نموذج الموظف الجديد، وتعيد الاسمين والجنسية والمهنة وتاريخ نهاية الإقامة.
// تقرأ خدمة Azure Document Intelligence (الشريحة المجانية F0) الكتابة، ثم تُستخرج البيانات هنا بقواعد ثابتة.
// لا تحفظ الصورة ولا البيانات، ولا تكتبهما في السجلات، وتطلب من Azure حذفهما فور القراءة.
// ما لا يُقرأ بوضوح يعود فارغًا (null).
//
// الإعداد في Supabase:
//   1) تشغيل iqama_reading_v1.1.sql (حد القراءات)، ثم: update private.iqama_read_limits set per_month = 450;.
//   2) إضافة السرّين AZURE_DI_ENDPOINT وAZURE_DI_KEY في Edge Functions > Secrets. لا يوضع المفتاح في أي ملف.
//   3) إيقاف "Verify JWT" لهذه الدالة: النموذج عام، والحماية هنا بحد القراءات.
const MAX_BYTES = 3 * 1024 * 1024;
const MIN_CONFIDENCE = 0.75; // الكلمة الأقل وضوحًا من هذا الحد تُفرغ خانتها
const ORIGIN = Deno.env.get("ALLOWED_ORIGIN") ?? "https://yahya3dp-ship-it.github.io";

const DAY = 86400000;
function parts(value: unknown): number[] | null {
  const m = typeof value === "string" && value.match(/^(\d{4})-(\d{2})-(\d{2})$/);
  return m ? [Number(m[1]), Number(m[2]), Number(m[3])] : null;
}
function fromGregorian(value: unknown): number | null {
  const p = parts(value);
  if (!p || p[0] < 2000 || p[0] > 2100) return null;
  const time = Date.UTC(p[0], p[1] - 1, p[2]);
  return new Date(time).toISOString().slice(0, 10) === value ? time : null;
}
// التحويل بتقويم أم القرى: يبحث عن اليوم الميلادي الذي يقابل التاريخ الهجري تمامًا
const hijri = new Intl.DateTimeFormat("en-u-ca-islamic-umalqura-nu-latn", { year: "numeric", month: "numeric", day: "numeric", timeZone: "UTC" });
function fromHijri(value: unknown): number | null {
  const p = parts(value);
  if (!p || p[0] < 1420 || p[0] > 1500 || hijri.resolvedOptions().calendar !== "islamic-umalqura") return null;
  const guess = Date.UTC(1999, 3, 17) + Math.round((p[0] - 1420) * 354.367 + (p[1] - 1) * 29.53 + p[2] - 1) * DAY;
  for (let i = -5; i <= 5; i++) {
    const found = Object.fromEntries(hijri.formatToParts(guess + i * DAY).map((x) => [x.type, parseInt(x.value)]));
    if (found.year === p[0] && found.month === p[1] && found.day === p[2]) return guess + i * DAY;
  }
  return null;
}

// ===== استخراج البيانات من الأسطر =====
type Line = { text: string; key: string; sure: boolean; x0: number; x1: number; y0: number; y1: number };

const tidy = (s: string) => s
  .replace(/[\u200e\u200f\u202a-\u202e\u2066-\u2069\u0640\u064b-\u0652]/g, "")
  .replace(/[\u0660-\u0669\u06f0-\u06f9]/g, (d) => String(d.charCodeAt(0) & 15))
  .replace(/\s+/g, " ").trim();
// صيغة موحدة للمقارنة فقط: لا تُسجَّل
const plain = (s: string) => s.toLowerCase().replace(/[أإآ]/g, "ا").replace(/ة/g, "ه").replace(/[ىی]/g, "ي").replace(/ک/g, "ك");

const LABELS: Record<string, RegExp> = {
  name_en: /^(الاسم (بالانجليزيه|بالانجليزي|الانجليزي|باللغه الانجليزيه|اللاتيني)|english name|name \(?english\)?)/,
  name: /^(الاسم( (بالعربيه|بالعربي|العربي|الكامل|باللغه العربيه))?(?![\u0621-\u064a])|اسم المقيم|(full )?name\b)/,
  end: /^((تاريخ )?(ال)?انتهاء( صلاحيه)?( (الهويه|الاقامه|هويه مقيم|رخصه الاقامه))?(?![\u0621-\u064a])|تاريخ انتهاء|صالحه? (حتي|الي)|(iqama |id )?expiry( date)?|(date of )?expiry|expires)/,
  profession: /^(المهنه|مهنه الاقامه|occupation|profession|job title)/,
  nationality: /^(الجنسيه|nationality)/,
  other: /^(رقم|الرقم|صاحب العمل|اسم صاحب العمل|تاريخ|الديانه|مكان|الجنس(?!ي)|الحاله|نوع|الميلاد|الاصدار|(id|iqama|passport|border) ?(number|no)|employer|sponsor|birth|date of birth|gender|sex|issue|place|status|religion)/,
};
// عناوين البطاقة والتطبيق، وليست أسماء
const TITLES = /المملكه|السعوديه|وزاره|الداخليه|هويه|مقيم|اقامه|ابشر|رخصه|الجوازات|نموذج|kingdom|saudi|arabia|ministry|interior|resident|identity|absher|iqama|permit|passport|digital|card/;
const labelOf = (l: Line) => Object.keys(LABELS).find((k) => LABELS[k].test(l.key));

// الدولة أو الجنسية كما تُكتب في الإقامة، والقيمة المسجلة في قائمة النموذج
const COUNTRIES: [RegExp, string][] = [
  [/باكستان|pakistan/, "باكستاني"], [/بنغلاديش|بنجلاديش|بنقلاديش|bangladesh/, "بنغلاديشي"], [/نيبال|nepal/, "نيبالي"],
  [/سريلانك|سيريلانك|سري لانك|sri ?lanka/, "سريلانكي"], [/افغان|afghan/, "أفغاني"], [/فلبين|فليبين|philippin|filipin/, "فلبيني"],
  [/اندونيس|indonesia/, "إندونيسي"], [/^(ال)?هند(ي|يه)?$|^indian?$/, "هندي"], [/^(مصر(ي|يه)?|egypt(ian)?|جمهوريه مصر العربيه)$/, "مصري"],
  [/^(ال)?سودان(ي|يه)?$|^sudan(ese)?$/, "سوداني"], [/^(ال)?يمن(ي|يه)?$|^yemeni?$/, "يمني"], [/^سوري(ا|ه)?$|^syrian?$/, "سوري"],
  [/^(ال)?اردن(ي|يه)?$|^jordan(ian)?$/, "أردني"], [/اثيوبي|ethiopia/, "إثيوبي"], [/ا?ريتري|eritrea/, "إريتري"], [/^كيني(ا|ه)?$|^kenyan?$/, "كيني"],
  [/اوغند|uganda/, "أوغندي"],
];
const nationality = (s: string) => {
  const found = COUNTRIES.filter(([p]) => p.test(plain(s)));
  return found.length === 1 ? found[0][1] : null;
};

// تاريخ السطر بالتقويمين. غير المفهوم أو المتعارض يعود null
function expiry(lines: Line[]): number | null {
  const found: number[] = [];
  let printed: number | null = null;
  for (const l of lines) {
    for (const m of l.text.matchAll(/(?<!\d)(?:(\d{4})\s*[\/.-]\s*(\d{1,2})\s*[\/.-]\s*(\d{1,2})|(\d{1,2})\s*[\/.-]\s*(\d{1,2})\s*[\/.-]\s*(\d{4}))(?!\d)/g)) {
      const [y, mo, d] = m[1] ? [m[1], m[2], m[3]] : [m[6], m[5], m[4]];
      const value = `${y}-${mo.padStart(2, "0")}-${d.padStart(2, "0")}`;
      const time = Number(y) < 1900 ? fromHijri(value) : fromGregorian(value);
      if (time === null || !l.sure) return null;
      if (Number(y) >= 1900) printed ??= time; // المطبوع بالميلادي أولى من المحوَّل
      found.push(time);
    }
  }
  if (!found.length || Math.max(...found) - Math.min(...found) > DAY) return null;
  return printed ?? found[0];
}

const ARABIC_NAME = /^(?=.*[\u0621-\u064a])[\u0621-\u064a\u0671-\u06d3 .'-]{3,120}$/;
const ENGLISH_NAME = /^[A-Za-z][A-Za-z .,'-]{2,119}$/;

function extract(lines: Line[]) {
  const height = (l: Line) => l.y1 - l.y0;
  const overlap = (a0: number, a1: number, b0: number, b1: number) => Math.min(a1, b1) - Math.max(a0, b0);
  const sameRow = (a: Line, b: Line) => overlap(a.y0, a.y1, b.y0, b.y1) > 0.5 * Math.min(height(a), height(b));
  const under = (a: Line, b: Line) => b.y0 + b.y1 > a.y0 + a.y1 && !sameRow(a, b) &&
    b.y0 - a.y1 < 1.6 * height(a) && overlap(a.x0, a.x1, b.x0, b.x1) > 0;

  // القيمة: بعد العنوان في السطر نفسه، ثم أقرب سطر على الصف نفسه، ثم السطر الذي تحته
  function values(field: string): Line[] {
    for (const l of lines.filter((l) => labelOf(l) === field)) {
      const label = l.key.match(LABELS[field])![0];
      const rest = l.text.slice(label.length).replace(/^[\s:：\-–|\/.)]+/, "");
      if (/[\p{L}\d]/u.test(rest) && !Object.values(LABELS).some((p) => p.test(plain(rest)))) return [{ ...l, text: rest, key: plain(rest) }];
      const others = lines.filter((o) => o !== l);
      const row = others.filter((o) => sameRow(l, o)).sort((a, b) => gap(l, a) - gap(l, b))[0];
      if (row && !labelOf(row)) return [row];
      const below = others.filter((o) => under(l, o)).sort((a, b) => a.y0 - b.y0)[0];
      if (below && !labelOf(below)) return [below, ...others.filter((o) => o !== below && sameRow(below, o) && !labelOf(o))];
    }
    return [];
  }
  const gap = (a: Line, b: Line) => Math.max(b.x0 - a.x1, a.x0 - b.x1, 0);

  const isName = (l: Line, p: RegExp) => p.test(l.text) && l.text.includes(" ") && !labelOf(l) && !TITLES.test(l.key) && !nationality(l.text);
  // الاسم الطويل قد يُكتب على سطرين متقاربين
  function whole(first: Line, p: RegExp): Line {
    const next = lines.find((o) => o !== first && under(first, o) && p.test(o.text) && !labelOf(o) && !TITLES.test(o.key) && !nationality(o.text)
      && Math.abs(height(o) - height(first)) < 0.5 * height(first));
    return next ? { ...first, text: first.text + " " + next.text, sure: first.sure && next.sure, x0: Math.min(first.x0, next.x0), x1: Math.max(first.x1, next.x1), y1: next.y1 } : first;
  }

  const labelled = [...values("name_en"), ...values("name")];
  let english = labelled.find((l) => ENGLISH_NAME.test(l.text) && !TITLES.test(l.key));
  if (!english) {
    // من غير عنوان: يُقبل فقط إذا كان السطر الوحيد الذي يصلح اسمًا
    const all = lines.filter((l) => isName(l, ENGLISH_NAME) && l.text === l.text.toUpperCase());
    const starts = all.filter((l) => !all.some((o) => o !== l && whole(o, ENGLISH_NAME).text === o.text + " " + l.text));
    if (starts.length === 1) english = starts[0];
  }
  if (english) english = whole(english, ENGLISH_NAME);
  let arabic = labelled.find((l) => ARABIC_NAME.test(l.text) && !TITLES.test(l.key));
  if (arabic) arabic = whole(arabic, ARABIC_NAME);
  else if (english) {
    // على البطاقة يقع الاسم العربي فوق الإنجليزي مباشرة
    const e = english;
    arabic = lines.filter((l) => under(l, e) && isName(l, ARABIC_NAME)).sort((a, b) => b.y0 - a.y0)[0];
  }

  const job = values("profession")[0], country = values("nationality")[0], end = expiry(values("end"));
  const text = (l: Line | undefined, p: RegExp) => l && l.sure && p.test(l.text) ? l.text.replace(/\s+/g, " ").trim() : null;
  return {
    name: text(arabic, ARABIC_NAME),
    name_en: text(english, /^[A-Za-z][A-Za-z .'-]{2,119}$/),
    nationality: country?.sure ? nationality(country.text) : null,
    iqama_profession: text(job, /^(?!.*[a-z].*[\u0621-\u064a]|.*[\u0621-\u064a].*[a-z])[\p{L}][\p{L} .()\/،,-]{1,99}$/iu),
    iqama_end: end === null ? null : new Date(end).toISOString().slice(0, 10),
  };
}

// ===== القراءة في Azure =====
type Span = { offset: number; length: number };
type Page = { angle?: number; words?: { confidence: number; span: Span }[]; lines?: { content: string; polygon: number[]; spans: Span[] }[] };

function toLines(page: Page | undefined): Line[] {
  const a = -(page?.angle ?? 0) * Math.PI / 180, cos = Math.cos(a), sin = Math.sin(a); // إعادة الصورة المائلة إلى الاستقامة
  return (page?.lines ?? []).map((l) => {
    const xs: number[] = [], ys: number[] = [];
    for (let i = 0; i + 1 < l.polygon.length; i += 2) {
      xs.push(l.polygon[i] * cos - l.polygon[i + 1] * sin);
      ys.push(l.polygon[i] * sin + l.polygon[i + 1] * cos);
    }
    const words = (page?.words ?? []).filter((w) => l.spans.some((s) => w.span.offset >= s.offset && w.span.offset < s.offset + s.length));
    const text = tidy(l.content);
    return { text, key: plain(text), sure: words.length > 0 && words.every((w) => w.confidence >= MIN_CONFIDENCE),
      x0: Math.min(...xs), x1: Math.max(...xs), y0: Math.min(...ys), y1: Math.max(...ys) };
  }).filter((l) => l.text);
}

async function readText(bytes: Uint8Array): Promise<Line[]> {
  const base = new URL(Deno.env.get("AZURE_DI_ENDPOINT") ?? "");
  const headers = { "Ocp-Apim-Subscription-Key": Deno.env.get("AZURE_DI_KEY") ?? "" };
  const wait = (ms: number) => new Promise((done) => setTimeout(done, ms));
  const deadline = Date.now() + 45000;
  // الشريحة المجانية تسمح بطلب واحد في الثانية: 429 تعني الانتظار ثم المحاولة
  async function call(url: URL, init: RequestInit = {}): Promise<Response> {
    for (;;) {
      const res = await fetch(url, { ...init, headers: { ...headers, ...init.headers }, signal: AbortSignal.timeout(20000) });
      if (res.status !== 429 || Date.now() > deadline - 5000) return res;
      await res.body?.cancel();
      await wait(1500);
    }
  }
  const started = await call(new URL("/documentintelligence/documentModels/prebuilt-read:analyze?_overload=analyzeDocument&api-version=2024-11-30", base), {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ base64Source: base64(bytes) }),
  });
  await started.body?.cancel();
  const where = started.headers.get("operation-location");
  if (started.status !== 202 || !where) throw new Error("Azure " + started.status);
  const result = new URL(where);
  if (result.host !== base.host) throw new Error("Azure host"); // المفتاح لا يُرسل إلا إلى عنوان الخدمة نفسه
  try {
    while (Date.now() < deadline) {
      await wait(1200);
      const res = await call(result);
      if (!res.ok) { await res.body?.cancel(); throw new Error("Azure result " + res.status); }
      const body = await res.json();
      if (body.status === "succeeded") return toLines(body.analyzeResult?.pages?.[0]);
      if (body.status === "failed") throw new Error("Azure failed");
    }
    throw new Error("Azure timeout");
  } finally {
    // حذف الصورة والنتيجة من Azure فورًا بدل الانتظار 24 ساعة
    await wait(300);
    const gone = await call(result, { method: "DELETE" }).catch(() => null);
    await gone?.body?.cancel();
    if (!gone?.ok) console.error("read-iqama: Azure delete", gone?.status ?? "network");
  }
}

const reply = (status: number, body: unknown) => Response.json(body, {
  status,
  headers: { "Access-Control-Allow-Origin": ORIGIN, "Access-Control-Allow-Headers": "apikey, content-type", "Cache-Control": "no-store", Vary: "Origin" },
});

function secretKey(): string {
  try {
    const keys = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    if (keys.default) return keys.default;
  } catch { /* المشاريع التي لا تحتوي إلا على المفتاح القديم */ }
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
}
// true إذا كان الحد يسمح. أي عطل هنا يوقف القراءة ولا يفتحها بلا حد
async function allowed(req: Request): Promise<boolean> {
  const key = secretKey();
  const ip = req.headers.get("x-forwarded-for")?.split(",")[0].trim() ?? "";
  // العنوان لا يُحفظ كما هو، بل بصمة لا تُعكس من غير المفتاح
  const hmac = await crypto.subtle.importKey("raw", new TextEncoder().encode(key || "-"), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mark = new Uint8Array(await crypto.subtle.sign("HMAC", hmac, new TextEncoder().encode(ip)));
  const res = await fetch(Deno.env.get("SUPABASE_URL") + "/rest/v1/rpc/take_iqama_read", {
    method: "POST",
    headers: { apikey: key, "Content-Type": "application/json", ...(key.startsWith("sb_") ? {} : { Authorization: "Bearer " + key }) },
    body: JSON.stringify({ p_caller: Array.from(mark.slice(0, 16), (b) => b.toString(16).padStart(2, "0")).join("") }),
  });
  if (!res.ok) throw new Error("limit check " + res.status);
  return (await res.json()) === true;
}

function base64(bytes: Uint8Array): string {
  let s = "";
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s);
}

async function handle(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return reply(200, {});
  if (req.method !== "POST") return reply(405, { error: "method" });
  if (req.headers.get("origin") !== ORIGIN) return reply(403, { error: "origin" });
  if (Number(req.headers.get("content-length") ?? 0) > MAX_BYTES) return reply(413, { error: "image" });
  try {
    const bytes = new Uint8Array(await req.arrayBuffer());
    if (bytes.length > MAX_BYTES || bytes[0] !== 0xff || bytes[1] !== 0xd8 || bytes[2] !== 0xff) return reply(400, { error: "image" });
    if (!await allowed(req)) return reply(429, { error: "limit" });
    const lines = await readText(bytes);
    // صورة لا تحمل أي عنوان من عناوين الإقامة ليست إقامة
    if (!lines.some((l) => ["end", "profession", "nationality"].includes(labelOf(l) ?? "") || /هويه مقيم|resident identity|iqama/.test(l.key))) return reply(200, { found: false });
    const fields = extract(lines);
    return reply(200, { found: Object.values(fields).some(Boolean), fields });
  } catch (e) {
    // نوع العطل فقط، من غير أي بيانات من الصورة
    console.error("read-iqama:", e instanceof SyntaxError ? "bad JSON" : (e as Error).message);
    return reply(502, { error: "read" });
  }
}

Deno.serve(handle);
