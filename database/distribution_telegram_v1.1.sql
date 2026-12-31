-- ============================================================
-- لوحة توزيع الفرق: تيليجرام  |  distribution_telegram  |  الإصدار v1.1  |  2026-12-30
-- يحل محل distribution_telegram_v1.0.sql ويشمله كاملًا، ويصح تشغيله سواء شُغّل v1.0 أم لا.
-- يُشغّل بعد distribution_v3.1.sql، وبعد نشر الدالة distribution-bot v1.1 وحفظ السر TELEGRAM_BOT_TOKEN في Supabase.
-- لا يوضع رمز البوت في هذا الملف ولا في أي ملف آخر.
--
-- ما الذي يضيفه:
--   * ربط حساب مدير المشرفين بتيليجرام برابط يصلح مرة واحدة لمدة 15 دقيقة.
--   * سؤال كل يوم الساعة 8 صباحًا بتوقيت الرياض: هل الخطة كما هي أم حصل تعديل؟ وإن تعذر الإرسال تُعاد المحاولة كل 10 دقائق إلى 8:50.
--   * الاعتماد النهائي من الرسالة نفسها. ولا يُقبل إلا من الحساب المربوط ما دام له دور مدير المشرفين.
--   * من لا يجيب لا تُعتمد خطته تلقائيًا.
-- الجديد في v1.1: ربط حساب تيليجرام لكل مشرف ومدخل وعامل برقمه الوظيفي:
--   * برابط أو رمز QR خاص بكل شخص، يصلح مرة واحدة لمدة 24 ساعة. ينشئه مدير المشرفين لأي شخص، والمشرف لعمال فرقه فقط.
--   * أو بمشاركة رقم الجوال من تيليجرام، ثم تأكيد الشخص لاسمه.
--   * ومن لم يُعرف رقمه أو تكرر يظهر في «حسابات غير مربوطة» ليختار مدير المشرفين صاحبه.
-- * يمكن تشغيل الملف أكثر من مرة دون فقد الربط، وإن حدث خطأ أُلغيت كل التعديلات.
-- * لإيقاف السؤال اليومي: select cron.unschedule('distribution-morning');
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('public.distribution_stages(date)') is null or to_regclass('public.data_entry_staff') is null then
    raise exception 'شغّل distribution_v3.0.sql ثم distribution_v3.1.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
end $$;

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- 1) الجداول
create table if not exists private.telegram_links (
  user_id   uuid primary key references auth.users (id) on delete cascade,
  chat_id   bigint not null unique,
  linked_at timestamptz not null default now()
);
create table if not exists private.telegram_codes (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  code       text not null unique,
  expires_at timestamptz not null
);
create table if not exists private.telegram_asked (
  work_date date not null,
  chat_id   bigint not null,
  asked_at  timestamptz not null default now(),
  primary key (work_date, chat_id)
);
alter table private.telegram_links enable row level security;
alter table private.telegram_codes enable row level security;
alter table private.telegram_asked enable row level security;
revoke all on private.telegram_links, private.telegram_codes, private.telegram_asked from public, anon, authenticated;

-- 2) الربط من اللوحة
create or replace function private.require_supervisors_manager() returns void
language plpgsql stable set search_path = '' as $$
begin
  if not private.has_role('supervisors_manager') then
    raise exception 'سؤال الصباح لحساب مدير المشرفين فقط.' using errcode = '42501';
  end if;
end $$;

create or replace function public.distribution_telegram_status() returns boolean
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_supervisors_manager();
  return exists (select 1 from private.telegram_links l where l.user_id = auth.uid());
end $$;

create or replace function public.distribution_telegram_code() returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_code text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  perform private.require_supervisors_manager();
  insert into private.telegram_codes as c (user_id, code, expires_at) values (auth.uid(), v_code, now() + interval '15 minutes')
  on conflict (user_id) do update set code = excluded.code, expires_at = excluded.expires_at;
  return v_code;
end $$;

create or replace function public.distribution_telegram_unlink() returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_supervisors_manager();
  delete from private.telegram_links l where l.user_id = auth.uid();
  delete from private.telegram_codes c where c.user_id = auth.uid();
end $$;

-- 3) أوامر البوت (service_role فقط)
-- صاحب المحادثة إن كان دوره مدير المشرفين الآن
create or replace function private.telegram_manager(p_chat bigint) returns uuid
language sql stable set search_path = '' as $$
  select l.user_id from private.telegram_links l join private.staff_roles r on r.user_id = l.user_id and r.role = 'supervisors_manager' where l.chat_id = p_chat;
$$;

-- حالة اليوم كما تظهر في الرسالة
create or replace function private.telegram_day(p_date date) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('date', p_date, 'approved', x.v ->> 'approved_at' is not null, 'final', x.v ->> 'final_at' is not null,
    'teams', jsonb_array_length(x.v -> 'teams'), 'workers', (select count(*) from jsonb_array_elements(x.v -> 'teams') t, jsonb_array_elements_text(t -> 'workers')),
    'changed', (select count(*) from public.distribution_days d, private.distribution_diff(d.plan, x.v -> 'teams') where d.work_date = p_date and d.plan is not null),
    'stamp', left(md5(x.v::text), 16))
  from (select private.distribution_day(p_date) as v) x;
$$;

create or replace function public.distribution_bot_link(p_code text, p_chat bigint) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid;
begin
  delete from private.telegram_codes c where c.code = p_code and c.expires_at > now()
    and exists (select 1 from private.staff_roles r where r.user_id = c.user_id and r.role = 'supervisors_manager') returning c.user_id into v_user;
  if v_user is null then return false; end if;
  delete from private.telegram_links l where l.chat_id = p_chat or l.user_id = v_user;
  insert into private.telegram_links (user_id, chat_id) values (v_user, p_chat);
  return true;
end $$;

-- من يُسأل الآن. كل محادثة مرة واحدة في اليوم، وبين 8 و9 صباحًا فقط، فلا يفيد استدعاء الدالة من الخارج في تكرار الرسائل
create or replace function public.distribution_bot_ask() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_now timestamp := now() at time zone 'Asia/Riyadh';
  v_day jsonb;
  v_chats jsonb;
begin
  if extract(hour from v_now) <> 8 then return null; end if;
  v_day := private.telegram_day(v_now::date);
  -- يوم بلا فرق (إجازة مثلًا) أو معتمد نهائيًا: لا سؤال
  if (v_day ->> 'teams')::int = 0 or (v_day ->> 'final')::boolean then return null; end if;
  with asked as (
    insert into private.telegram_asked (work_date, chat_id)
    select v_now::date, l.chat_id from private.telegram_links l where private.telegram_manager(l.chat_id) is not null
    on conflict do nothing returning chat_id)
  select jsonb_agg(chat_id::text) into v_chats from asked;
  if v_chats is null then return null; end if;
  return v_day || jsonb_build_object('chats', v_chats);
end $$;

-- لم تصل الرسالة: يُعاد إرسالها في المحاولة التالية
create or replace function public.distribution_bot_unsent(p_date date, p_chat bigint) returns void
language sql security definer set search_path = '' as $$
  delete from private.telegram_asked a where a.work_date = p_date and a.chat_id = p_chat;
$$;

-- الجواب «كما هي». status: denied | old | changed | draft | final
create or replace function public.distribution_bot_confirm(p_chat bigint, p_date date, p_stamp text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := private.telegram_manager(p_chat);
  v_day  jsonb;
begin
  if v_user is null then return jsonb_build_object('status', 'denied'); end if;
  if p_date is distinct from (now() at time zone 'Asia/Riyadh')::date then return jsonb_build_object('status', 'old'); end if;
  perform pg_advisory_xact_lock(hashtext('distribution'), p_date - date '2000-01-01');
  v_day := private.telegram_day(p_date);
  if (v_day ->> 'final')::boolean then return v_day || jsonb_build_object('status', 'final'); end if;
  if not (v_day ->> 'approved')::boolean then return v_day || jsonb_build_object('status', 'draft'); end if;
  -- عُدّل التوزيع بعد إرسال الرسالة: يُعرض عليه من جديد ولا يُعتمد ما لم يره
  if v_day ->> 'stamp' is distinct from p_stamp then return v_day || jsonb_build_object('status', 'changed'); end if;
  update public.distribution_days d set final_at = now(), final_by = v_user, final_via = 'telegram' where d.work_date = p_date;
  return v_day || jsonb_build_object('status', 'final');
end $$;

create or replace function public.distribution_bot_day(p_chat bigint) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.telegram_manager(p_chat) is not null then private.telegram_day((now() at time zone 'Asia/Riyadh')::date) end;
$$;

revoke all on function public.distribution_telegram_status(), public.distribution_telegram_code(), public.distribution_telegram_unlink(),
  public.distribution_bot_link(text, bigint), public.distribution_bot_ask(), public.distribution_bot_unsent(date, bigint),
  public.distribution_bot_confirm(bigint, date, text), public.distribution_bot_day(bigint) from public, anon, authenticated;
grant execute on function public.distribution_telegram_status(), public.distribution_telegram_code(), public.distribution_telegram_unlink() to authenticated;
grant execute on function public.distribution_bot_link(text, bigint), public.distribution_bot_ask(), public.distribution_bot_unsent(date, bigint),
  public.distribution_bot_confirm(bigint, date, text), public.distribution_bot_day(bigint) to service_role;

-- 4) ربط المشرفين والمدخلين والعمال
create table if not exists private.telegram_workers (
  worker_code text primary key,
  chat_id     bigint not null unique,
  via         text not null check (via in ('link', 'phone', 'manager')),
  linked_at   timestamptz not null default now()
);
create table if not exists private.telegram_worker_codes (
  worker_code text primary key,
  code        text not null unique,
  expires_at  timestamptz not null
);
-- من شارك رقمه ولم يُربط بعد. reason: ask بانتظار تأكيده | none | many | taken | denied
create table if not exists private.telegram_unlinked (
  chat_id    bigint primary key,
  name       text not null default '',
  username   text not null default '',
  phone      text not null default '',
  reason     text not null check (reason in ('ask', 'none', 'many', 'taken', 'denied')),
  updated_at timestamptz not null default now()
);
create table if not exists private.telegram_langs (
  chat_id bigint primary key,
  lang    text not null check (lang in ('ar', 'en', 'ur', 'bn'))
);
alter table private.telegram_workers      enable row level security;
alter table private.telegram_worker_codes enable row level security;
alter table private.telegram_unlinked     enable row level security;
alter table private.telegram_langs        enable row level security;
revoke all on private.telegram_workers, private.telegram_worker_codes, private.telegram_unlinked, private.telegram_langs from public, anon, authenticated;

-- الربط يتبع العامل: يتغير مع رقمه الوظيفي ويُحذف مع سجله، فلا يرثه عامل آخر يأخذ الرقم نفسه.
-- وليس مفتاحًا أجنبيًا حتى لا يمنع وجوده حذف طلب أو تراجعًا عن استيراد
create or replace function private.telegram_follow_worker() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from private.telegram_worker_codes c where c.worker_code = old.code;
  if tg_op = 'DELETE' then
    delete from private.telegram_workers t where t.worker_code = old.code;
  elsif new.code is distinct from old.code then
    update private.telegram_workers t set worker_code = new.code where t.worker_code = old.code;
  end if;
  return null;
end $$;
drop trigger if exists telegram_follow_worker on public.workers;
create trigger telegram_follow_worker after delete or update of code on public.workers
  for each row execute function private.telegram_follow_worker();

-- الرقم بصيغة واحدة: 0512345678 و966512345678 و+966 51 234 5678 كلها 512345678
create or replace function private.telegram_phone(p text) returns text
language sql immutable set search_path = '' as $$
  select case when d ~ '^(9660?|0)?5[0-9]{8}$' then right(d, 9) when char_length(d) >= 9 then d else '' end
    from (select regexp_replace(regexp_replace(translate(coalesce(p, ''), '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789'), '[^0-9]', '', 'g'), '^00', '') as d) x;
$$;

create or replace function private.telegram_worker(p_code text) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('code', w.code, 'name', private.distribution_worker_name(w.name, w.name_en), 'name_en', coalesce(nullif(btrim(w.name_en), ''), private.distribution_worker_name(w.name, w.name_en)))
    from public.workers w where w.code = p_code and w.active is not false;
$$;
-- العامل صاحب المحادثة. الموقوف كأنه غير مربوط
create or replace function private.telegram_chat_worker(p_chat bigint) returns jsonb
language sql stable set search_path = '' as $$
  select private.telegram_worker(t.worker_code) from private.telegram_workers t where t.chat_id = p_chat;
$$;
create or replace function private.telegram_chat_supervisor(p_chat bigint) returns text
language sql stable set search_path = '' as $$
  select s.code from public.supervisors s where s.active is not false and s.worker_code = private.telegram_chat_worker(p_chat) ->> 'code';
$$;

-- الربط نفسه. status: linked | taken (للعامل حساب آخر) | other (الحساب لعامل آخر) | gone
create or replace function private.telegram_link_worker(p_chat bigint, p_worker text, p_via text) returns jsonb
language plpgsql set search_path = '' as $$
declare
  v_worker jsonb := private.telegram_worker(p_worker);
  v_now    jsonb := private.telegram_chat_worker(p_chat);
begin
  if v_worker is null then return jsonb_build_object('status', 'gone'); end if;
  perform pg_advisory_xact_lock(hashtext('telegram_workers'));
  if v_now ->> 'code' <> p_worker then return v_now || jsonb_build_object('status', 'other'); end if;
  if exists (select 1 from private.telegram_workers t where t.worker_code = p_worker and t.chat_id <> p_chat) then
    return v_worker || jsonb_build_object('status', 'taken');
  end if;
  if v_now is null then
    delete from private.telegram_workers t where t.chat_id = p_chat; -- ربط قديم بعامل موقوف
    insert into private.telegram_workers (worker_code, chat_id, via) values (p_worker, p_chat, p_via);
  end if;
  delete from private.telegram_worker_codes c where c.worker_code = p_worker;
  delete from private.telegram_unlinked u where u.chat_id = p_chat;
  return v_worker || jsonb_build_object('status', 'linked');
end $$;

create or replace function private.telegram_new_code(p_worker text) returns text
language plpgsql set search_path = '' as $$
declare
  v_code text := 'w' || replace(gen_random_uuid()::text, '-', '');
begin
  if private.telegram_worker(p_worker) is null then
    raise exception 'هذا العامل غير موجود أو موقوف. أعد تحميل الصفحة.';
  end if;
  if exists (select 1 from private.telegram_workers t where t.worker_code = p_worker) then
    raise exception 'هذا العامل مربوط بحساب تيليجرام. ألغِ الربط أولًا لإنشاء رمز جديد.';
  end if;
  insert into private.telegram_worker_codes as c (worker_code, code, expires_at) values (p_worker, v_code, now() + interval '24 hours')
  on conflict (worker_code) do update set code = excluded.code, expires_at = excluded.expires_at;
  return v_code;
end $$;

-- 4-أ) أوامر اللوحة (مدير المشرفين والمدير)
create or replace function public.distribution_telegram_workers() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_distribution();
  return jsonb_build_object(
    'workers', (select coalesce(jsonb_agg(jsonb_build_object('code', w.code, 'name', private.distribution_worker_name(w.name, w.name_en), 'name_en', coalesce(w.name_en, ''),
          'group', case when exists (select 1 from public.supervisors s where s.worker_code = w.code and s.active is not false) then 'supervisor'
                        when exists (select 1 from public.data_entry_staff e where e.worker_code = w.code and e.active) then 'entry' else 'worker' end,
          'linked_at', t.linked_at, 'via', t.via) order by private.distribution_worker_name(w.name, w.name_en), w.code), '[]')
        from public.workers w left join private.telegram_workers t on t.worker_code = w.code where w.active is not false),
    -- آخر أربعة أرقام فقط من الجوال
    'unlinked', (select coalesce(jsonb_agg(jsonb_build_object('chat', u.chat_id::text, 'name', u.name, 'username', u.username, 'phone_end', right(u.phone, 4), 'reason', u.reason, 'at', u.updated_at,
          'near', (select coalesce(jsonb_agg(w.code order by w.code), '[]') from public.workers w
                    where w.active is not false and u.phone <> '' and right(private.telegram_phone(w.phone::text), 9) = right(u.phone, 9))) order by u.updated_at desc), '[]')
        from private.telegram_unlinked u));
end $$;

create or replace function public.distribution_telegram_worker_code(p_worker text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_distribution();
  return private.telegram_worker(p_worker) || jsonb_build_object('token', private.telegram_new_code(p_worker));
end $$;

create or replace function public.distribution_telegram_worker_unlink(p_worker text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_distribution();
  delete from private.telegram_workers t where t.worker_code = p_worker;
  delete from private.telegram_worker_codes c where c.worker_code = p_worker;
end $$;

create or replace function public.distribution_telegram_assign(p_chat text, p_worker text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v jsonb;
begin
  perform private.require_distribution();
  if not exists (select 1 from private.telegram_unlinked u where u.chat_id::text = p_chat) then
    raise exception 'هذا الحساب لم يعد في القائمة. حدّث القائمة.';
  end if;
  v := private.telegram_link_worker(p_chat::bigint, p_worker, 'manager');
  if v ->> 'status' = 'taken' then raise exception 'هذا العامل مربوط بحساب آخر. ألغِ ربطه أولًا.'; end if;
  if v ->> 'status' <> 'linked' then raise exception 'تعذر الربط. حدّث القائمة ثم أعد المحاولة.'; end if;
  return v || jsonb_build_object('lang', (select l.lang from private.telegram_langs l where l.chat_id::text = p_chat));
end $$;

create or replace function public.distribution_telegram_dismiss(p_chat text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_can boolean;
begin
  perform private.require_distribution();
  -- دور «مدير اطلاع وتعديل» لا يحذف أي سجل (staff_editor_v1.0.sql إن شُغّل). أما إلغاء الربط فتعديل يمكن إعادته
  if to_regprocedure('public.can_delete()') is not null then
    execute 'select public.can_delete()' into v_can;
    if not v_can then raise exception 'صلاحية هذا الحساب هي الاطلاع والتعديل دون الحذف. لم يتغيّر شيء.' using errcode = '42501'; end if;
  end if;
  delete from private.telegram_unlinked u where u.chat_id::text = p_chat;
end $$;

-- 4-ب) أوامر البوت (service_role فقط)
create or replace function public.distribution_bot_me(p_chat bigint) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('worker', private.telegram_chat_worker(p_chat), 'supervisor', private.telegram_chat_supervisor(p_chat) is not null,
    'lang', (select l.lang from private.telegram_langs l where l.chat_id = p_chat),
    'waiting', exists (select 1 from private.telegram_unlinked u where u.chat_id = p_chat and u.reason <> 'ask'));
$$;

create or replace function public.distribution_bot_lang(p_chat bigint, p_lang text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if (select count(*) from private.telegram_langs) > 5000 then return; end if; -- البوت مفتوح للعامة، فلا تكبر الجداول بلا حد
  insert into private.telegram_langs as l (chat_id, lang) values (p_chat, p_lang) on conflict (chat_id) do update set lang = excluded.lang;
end $$;

-- فتح الرابط أو رمز QR. status: linked | other | taken | expired
create or replace function public.distribution_bot_worker_start(p_chat bigint, p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_worker text;
  v        jsonb;
begin
  select c.worker_code into v_worker from private.telegram_worker_codes c where c.code = p_code and c.expires_at > now() for update;
  if v_worker is not null then v := private.telegram_link_worker(p_chat, v_worker, 'link'); end if;
  if v ->> 'status' in ('linked', 'other', 'taken') then return v; end if;
  -- أُعيد إرسال الطلب نفسه بعد نجاحه
  v := private.telegram_chat_worker(p_chat);
  return case when v is null then jsonb_build_object('status', 'expired') else v || jsonb_build_object('status', 'linked') end;
end $$;

-- من يطابق الرقم؟ لا يُقبل إلا عامل واحد غير مربوط
create or replace function private.telegram_match(p_phone text) returns jsonb
language sql stable set search_path = '' as $$
  select case count(*) when 0 then '{"reason": "none"}'::jsonb
    when 1 then case when bool_or(exists (select 1 from private.telegram_workers t where t.worker_code = w.code)) then '{"reason": "taken"}'::jsonb
                     else jsonb_build_object('reason', 'ask', 'code', min(w.code)) end
    else '{"reason": "many"}'::jsonb end
    from public.workers w where w.active is not false and p_phone <> '' and private.telegram_phone(w.phone::text) = p_phone;
$$;

-- مشاركة الرقم. status: linked | ask | waiting
create or replace function public.distribution_bot_phone(p_chat bigint, p_phone text, p_name text, p_username text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_phone text := private.telegram_phone(p_phone);
  v_match jsonb := private.telegram_match(v_phone);
  v_now   jsonb := private.telegram_chat_worker(p_chat);
begin
  if v_now is not null then return v_now || jsonb_build_object('status', 'linked'); end if;
  delete from private.telegram_unlinked u where u.updated_at < now() - interval '60 days';
  if (select count(*) from private.telegram_unlinked) >= 1000 and not exists (select 1 from private.telegram_unlinked u where u.chat_id = p_chat) then
    raise exception 'قائمة الحسابات غير المربوطة ممتلئة.';
  end if;
  insert into private.telegram_unlinked as u (chat_id, name, username, phone, reason)
  values (p_chat, left(coalesce(p_name, ''), 130), left(coalesce(p_username, ''), 40), v_phone, v_match ->> 'reason')
  on conflict (chat_id) do update set name = excluded.name, username = excluded.username, phone = excluded.phone, reason = excluded.reason, updated_at = now();
  if v_match ->> 'reason' = 'ask' then return private.telegram_worker(v_match ->> 'code') || jsonb_build_object('status', 'ask'); end if;
  return jsonb_build_object('status', 'waiting');
end $$;

-- جوابه عن «هل هذا أنت؟». يُعاد البحث بالرقم المحفوظ، ولا يُعتمد على ما يرسله الزر
create or replace function public.distribution_bot_phone_answer(p_chat bigint, p_worker text, p_yes boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_now   jsonb := private.telegram_chat_worker(p_chat);
  v_match jsonb;
  v       jsonb;
begin
  if v_now is not null then return v_now || jsonb_build_object('status', 'linked'); end if;
  select private.telegram_match(u.phone) into v_match from private.telegram_unlinked u where u.chat_id = p_chat and u.reason = 'ask' for update;
  if v_match is null then
    return jsonb_build_object('status', case when exists (select 1 from private.telegram_unlinked u where u.chat_id = p_chat) then 'waiting' else 'expired' end);
  end if;
  if p_yes and v_match ->> 'code' = p_worker then
    v := private.telegram_link_worker(p_chat, p_worker, 'phone');
    if v ->> 'status' = 'linked' then return v; end if;
  end if;
  update private.telegram_unlinked u set updated_at = now(),
    reason = case when p_yes and v_match ->> 'reason' <> 'ask' then v_match ->> 'reason' else 'denied' end where u.chat_id = p_chat;
  return jsonb_build_object('status', 'waiting');
end $$;

-- «لست أنا» بعد الربط: يُلغى الربط بهذا العامل وحده، ويظهر الحساب لمدير المشرفين
create or replace function public.distribution_bot_not_me(p_chat bigint, p_worker text, p_name text, p_username text) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  delete from private.telegram_workers t where t.chat_id = p_chat and t.worker_code = p_worker;
  if not found then return false; end if;
  insert into private.telegram_unlinked as u (chat_id, name, username, reason) values (p_chat, left(coalesce(p_name, ''), 130), left(coalesce(p_username, ''), 40), 'denied')
  on conflict (chat_id) do update set reason = 'denied', updated_at = now();
  return true;
end $$;

-- عمال فرق المشرف من اليوم فصاعدًا
create or replace function private.telegram_team(p_chat bigint) returns table (code text, linked boolean)
language sql stable set search_path = '' as $$
  select distinct w.code, exists (select 1 from private.telegram_workers t where t.worker_code = w.code)
    from public.daily_assignments a join public.workers w on w.code = a.worker_code and w.active is not false
   where a.supervisor_code = private.telegram_chat_supervisor(p_chat) and a.work_date >= (now() at time zone 'Asia/Riyadh')::date;
$$;

create or replace function public.distribution_bot_team(p_chat bigint) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.telegram_chat_supervisor(p_chat) is not null then
    (select jsonb_build_object('total', count(*), 'linked', count(*) filter (where t.linked),
       'workers', coalesce(jsonb_agg(private.telegram_worker(t.code) order by private.telegram_worker(t.code) ->> 'name', t.code) filter (where not t.linked), '[]'))
       from private.telegram_team(p_chat) t) end;
$$;

-- status: ok | denied | linked
create or replace function public.distribution_bot_team_code(p_chat bigint, p_worker text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_linked boolean;
begin
  select t.linked into v_linked from private.telegram_team(p_chat) t where t.code = p_worker;
  if v_linked is null then return jsonb_build_object('status', 'denied'); end if;
  if v_linked then return private.telegram_worker(p_worker) || jsonb_build_object('status', 'linked'); end if;
  return private.telegram_worker(p_worker) || jsonb_build_object('status', 'ok', 'token', private.telegram_new_code(p_worker));
end $$;

revoke all on function public.distribution_telegram_workers(), public.distribution_telegram_worker_code(text), public.distribution_telegram_worker_unlink(text),
  public.distribution_telegram_assign(text, text), public.distribution_telegram_dismiss(text),
  public.distribution_bot_me(bigint), public.distribution_bot_lang(bigint, text), public.distribution_bot_worker_start(bigint, text),
  public.distribution_bot_phone(bigint, text, text, text), public.distribution_bot_phone_answer(bigint, text, boolean), public.distribution_bot_not_me(bigint, text, text, text),
  public.distribution_bot_team(bigint), public.distribution_bot_team_code(bigint, text), private.telegram_follow_worker() from public, anon, authenticated;
grant execute on function public.distribution_telegram_workers(), public.distribution_telegram_worker_code(text), public.distribution_telegram_worker_unlink(text),
  public.distribution_telegram_assign(text, text), public.distribution_telegram_dismiss(text) to authenticated;
grant execute on function public.distribution_bot_me(bigint), public.distribution_bot_lang(bigint, text), public.distribution_bot_worker_start(bigint, text),
  public.distribution_bot_phone(bigint, text, text, text), public.distribution_bot_phone_answer(bigint, text, boolean), public.distribution_bot_not_me(bigint, text, text, text),
  public.distribution_bot_team(bigint), public.distribution_bot_team_code(bigint, text) to service_role;

-- 5) الموعد: الساعة 5 بتوقيت غرينتش هي 8 صباحًا في الرياض طوال السنة. ولا يحمل الطلب أي مفتاح
select cron.schedule('distribution-morning', '*/10 5 * * *', $job$
  select net.http_post(url := 'https://wgiojybhlswfokksllqh.supabase.co/functions/v1/distribution-bot',
    headers := '{"Content-Type": "application/json"}'::jsonb, body := '{"action": "ask"}'::jsonb, timeout_milliseconds := 20000);
$job$);

commit;

notify pgrst, 'reload schema';

-- 6) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'أوامر البوت مغلقة أمام الرابط العام وحسابات الموظفين' as "البند",
         case when exists (select 1 from pg_proc p, unnest(array['anon', 'authenticated']) r where p.pronamespace = 'public'::regnamespace and p.proname like 'distribution\_bot\_%' and has_function_privilege(r, p.oid, 'execute')) then 'راجع' else 'سليم' end as "الحالة"
  union all
  select 2, 'موعد السؤال اليومي (8 صباحًا بتوقيت الرياض)', case when exists (select 1 from cron.job where jobname = 'distribution-morning' and active) then 'سليم' else 'راجع' end
  union all
  select 3, 'حسابات لها دور مدير المشرفين', count(*)::text from private.staff_roles where role = 'supervisors_manager'
  union all
  select 4, 'مديرو مشرفين مربوطون بتيليجرام', count(*)::text from private.telegram_links
  union all
  select 5, 'أوامر ربط العمال مغلقة أمام الرابط العام', case when exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname like 'distribution\_telegram\_%' and has_function_privilege('anon', p.oid, 'execute')) then 'راجع' else 'سليم' end
  union all
  select 6, 'جداول الربط مغلقة أمام القراءة المباشرة', case when exists (select 1 from pg_class c, unnest(array['anon', 'authenticated']) r where c.relnamespace = 'private'::regnamespace and c.relkind = 'r' and c.relname like 'telegram\_%' and has_table_privilege(r, c.oid, 'select')) then 'راجع' else 'سليم' end
  union all
  select 7, 'عمال ومشرفون ومدخلون مربوطون', count(*)::text from private.telegram_workers
  union all
  select 8, 'عمال نشطون لهم رقم جوال مسجل', count(*) filter (where private.telegram_phone(w.phone::text) <> '') || ' من ' || count(*) from public.workers w where w.active is not false
  union all
  select 9, 'أرقام جوال مسجلة لأكثر من عامل', count(*)::text from (select 1 from public.workers w where w.active is not false and private.telegram_phone(w.phone::text) <> '' group by private.telegram_phone(w.phone::text) having count(*) > 1) d
) report
order by 1;
