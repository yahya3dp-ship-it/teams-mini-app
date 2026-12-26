-- ============================================================
-- حد قراءة صورة الإقامة  |  iqama_reading  |  الإصدار v1.0  |  2026-12-26
-- يُشغَّل قبل نشر الدالة read-iqama. يمكن تشغيله أكثر من مرة، ولا يمس أي جدول موجود.
-- ============================================================
begin;
create schema if not exists private;
revoke all on schema private from public;

-- حد قراءة صورة الإقامة: يبقي الاستخدام داخل الحصة المجانية (500 صورة شهريًا)، ويمنع من يملك رابط النموذج من استهلاكها.
-- الحد: 10 قراءات في الساعة للاتصال الواحد، و50 في اليوم و450 في الشهر للجميع. لتغيير الحد اليومي:
--     update private.iqama_read_limits set per_day = 80;
create table if not exists private.iqama_read_limits (
  id       int primary key default 1 check (id = 1),
  per_hour int not null default 10,
  per_day  int not null default 50,
  per_month int not null default 450
);
insert into private.iqama_read_limits default values on conflict do nothing;
create table if not exists private.iqama_reads (
  caller  text not null, -- بصمة عنوان الاتصال، وليس العنوان نفسه
  read_at timestamptz not null default now()
);
create index if not exists iqama_reads_time_idx on private.iqama_reads (read_at);

create or replace function public.take_iqama_read(p_caller text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  l private.iqama_read_limits;
begin
  -- القفل يجعل العدّ دقيقًا حتى مع طلبات في اللحظة نفسها
  select * into l from private.iqama_read_limits where id = 1 for update;
  delete from private.iqama_reads where read_at < now() - interval '31 days';
  if (select count(*) from private.iqama_reads) >= l.per_month
     or (select count(*) from private.iqama_reads r where r.read_at > now() - interval '1 day') >= l.per_day
     or (select count(*) from private.iqama_reads r
          where r.caller = p_caller and r.read_at > now() - interval '1 hour') >= l.per_hour then
    return false;
  end if;
  insert into private.iqama_reads (caller) values (left(p_caller, 64));
  return true;
end $$;
revoke all on function public.take_iqama_read(text) from public, anon, authenticated;
grant execute on function public.take_iqama_read(text) to service_role;

commit;
notify pgrst, 'reload schema';
