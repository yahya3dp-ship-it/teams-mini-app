-- ============================================================
-- التوظيف: عامل لم تصدر إقامته بعد  |  recruitment  |  الإصدار v2.8  |  2026-12-27
-- إضافة صغيرة تُشغَّل بعد recruitment_v2.5.sql، سواء شُغّل documents_v1.0.sql قبلها أم بعدها أم لم يُشغَّل.
-- لا تغيّر الأدوار ولا الصلاحيات، ولا بيانات أي طلب أو عامل حالي، ولا تحذف شيئًا.
--
-- الجديد:
--   * يقبل الطلب دون رقم الإقامة وصورتها وتاريخ انتهائها ومهنتها. رقم الإقامة الفارغ معناه: لم تصدر بعد.
--     إما أن تُرسل بيانات الإقامة ومعها صورتها، أو لا يُرسل منها شيء.
--   * يضيف المدير الرقم والتاريخ والمهنة بعد صدور الإقامة من «تعديل البيانات»، وتصل إلى جدول العمال أيضًا.
--   * إذا أُضيف الرقم أو التاريخ في جدول العمال مباشرة (من برنامج الوثائق مثلًا) وصل إلى الطلب، فلا يبقى «لم تصدر بعد».
--
-- * يُشغَّل قبل نشر نموذج الموظفين v2.2 وشاشة التوظيف v2.8. والنموذج المنشور حاليًا يظل يعمل بعده.
-- * يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- * لا تُعد تشغيل worker_requests_v1.1.sql أو recruitment_v2.5.sql بعده. وإن حدث ذلك فأعد تشغيل هذا الملف بعدهما.
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('public.update_worker_request(uuid, jsonb)') is null then
    raise exception 'شغّل recruitment_v2.5.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
end $$;

-- 1) الحقول والقواعد
alter table public.worker_requests alter column iqama_no drop not null;
alter table public.worker_requests drop constraint if exists worker_requests_format;
alter table public.worker_requests add constraint worker_requests_format check (
  char_length(btrim(name)) between 3 and 120
  and name_en is not null and name_en ~ '^[A-Za-z][A-Za-z .''-]{2,119}$'
  and iqama_no ~ '^[0-9]{10}$'
  and phone ~ '^[+]?[0-9]{9,15}$'
  and is_driver in ('نعم', 'لا')
  and has_license in ('نعم', 'لا')
  and least(iqama_end, passport_end, arrival_date) >= date '2000-01-01'
  and greatest(iqama_end, passport_end, arrival_date) <= date '2100-12-31'
  and iqama_photo ~ '^[0-9a-f-]{36}[.]jpg$'
  and passport_photo is not null and passport_photo ~ '^[0-9a-f-]{36}[.]jpg$'
  and iqama_photo <> passport_photo) not valid;
comment on column public.worker_requests.iqama_no    is 'رقم الإقامة (فارغ = لم تصدر بعد)';
comment on column public.worker_requests.iqama_photo is 'ملف صورة الإقامة في worker-documents (فارغ إن لم تكن صدرت وقت الإرسال)';

-- 2) شروط الإرسال من النموذج: كما في v2.5، ومعها شرط بيانات الإقامة
drop policy if exists worker_requests_submit_only on public.worker_requests;
create policy worker_requests_submit_only on public.worker_requests
  for insert to anon
  with check (
    employee_code is null and accepted_at is null
    and case when iqama_no is null then iqama_photo is null and iqama_end is null and iqama_profession is null
             else iqama_photo is not null end
    and case
      when qualification is null or qualification = 'لا يوجد' then qualification_photo is null
      else qualification in ('Matric', 'FA', 'FSC', 'I Com', 'B Com', 'DAE', 'BS', 'SSC', 'HSC', 'Diploma')
           and qualification_photo is not null and qualification_photo <> passport_photo
           and qualification_photo is distinct from iqama_photo
    end
    and (license_photo is null
         or (has_license is not distinct from 'نعم' and license_photo <> passport_photo
             and license_photo is distinct from iqama_photo
             and license_photo is distinct from qualification_photo))
    and (electrical_experience is null or electrical_experience in ('نعم', 'لا'))
    and (crafts is null
         or crafts = array['لا يوجد']
         or (cardinality(crafts) between 1 and 8
             and crafts <@ array['حداد لحام', 'حداد مسلح', 'نجار مسلح', 'نجار أبواب', 'بناء', 'مبلط', 'دهان', 'غير ذلك']))
    and case when 'غير ذلك' = any (crafts) then coalesce(char_length(btrim(craft_other)), 0) between 2 and 100
             else craft_other is null end);

-- 3) تعديل المدير: كما في v2.5، مع منع مسح رقم إقامة مسجّل
create or replace function public.update_worker_request(p_id uuid, p_data jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  o public.worker_requests;
  n public.worker_requests;
begin
  perform private.require_role('manager');
  select * into o from public.worker_requests where id = p_id for update;
  if not found then
    raise exception 'هذا الطلب غير موجود. حدّث الصفحة.';
  end if;
  begin
    n := jsonb_populate_record(o, (select coalesce(jsonb_object_agg(d.key, d.value), '{}'::jsonb) from jsonb_each(p_data) d
      where d.key in ('name', 'name_en', 'nationality', 'phone', 'email', 'qualification', 'iqama_no', 'iqama_end', 'iqama_profession', 'passport_end', 'arrival_date', 'is_driver', 'has_license', 'electrical_experience', 'crafts', 'craft_other', 'shoe_size', 'uniform_size')));
    if not coalesce(n.electrical_experience in ('نعم', 'لا'), true)
       or not coalesce(n.crafts = array['لا يوجد'] or (cardinality(n.crafts) between 1 and 8
            and n.crafts <@ array['حداد لحام', 'حداد مسلح', 'نجار مسلح', 'نجار أبواب', 'بناء', 'مبلط', 'دهان', 'غير ذلك']), true)
       or coalesce('غير ذلك' = any (n.crafts), false) <> (n.craft_other is not null)
       or coalesce(char_length(n.craft_other), 2) not between 2 and 100 then
      raise check_violation;
    end if;
    if o.iqama_no is not null and n.iqama_no is null then
      raise not_null_violation; -- الرقم المسجّل يُعدَّل ولا يُمسح
    end if;
    if o.status = 'accepted' and exists (select 1 from public.workers w
         where w.iqama_no = n.iqama_no and w.code is distinct from o.employee_code) then
      raise exception 'رقم الإقامة هذا مسجّل لعامل آخر. لم يُحفظ التعديل.';
    end if;
    update public.worker_requests set name = n.name, name_en = n.name_en, nationality = n.nationality, phone = n.phone, email = n.email, qualification = n.qualification, iqama_no = n.iqama_no, iqama_end = n.iqama_end, iqama_profession = n.iqama_profession, passport_end = n.passport_end, arrival_date = n.arrival_date, is_driver = n.is_driver, has_license = n.has_license, electrical_experience = n.electrical_experience, crafts = n.crafts, craft_other = n.craft_other, shoe_size = n.shoe_size, uniform_size = n.uniform_size
     where id = p_id;
    update public.workers w set
         name = case when w.name is not distinct from o.name then n.name else w.name end,
         name_en = case when w.name_en is not distinct from o.name_en then n.name_en else w.name_en end,
         nationality = case when w.nationality is not distinct from o.nationality then n.nationality else w.nationality end,
         phone = case when w.phone is not distinct from o.phone then n.phone else w.phone end,
         email = case when w.email is not distinct from o.email then n.email else w.email end,
         qualification = case when w.qualification is not distinct from o.qualification then n.qualification else w.qualification end,
         iqama_no = case when w.iqama_no is not distinct from o.iqama_no then n.iqama_no else w.iqama_no end,
         iqama_end = case when w.iqama_end is not distinct from o.iqama_end then n.iqama_end else w.iqama_end end,
         iqama_profession = case when w.iqama_profession is not distinct from o.iqama_profession then n.iqama_profession else w.iqama_profession end,
         passport_end = case when w.passport_end is not distinct from o.passport_end then n.passport_end else w.passport_end end,
         arrival_date = case when w.arrival_date is not distinct from o.arrival_date then n.arrival_date else w.arrival_date end,
         is_driver = case when w.is_driver is not distinct from o.is_driver then n.is_driver else w.is_driver end,
         has_license = case when w.has_license is not distinct from o.has_license then n.has_license else w.has_license end,
         electrical_experience = case when w.electrical_experience is not distinct from o.electrical_experience then n.electrical_experience else w.electrical_experience end,
         crafts = case when w.crafts is not distinct from o.crafts then n.crafts else w.crafts end,
         craft_other = case when w.craft_other is not distinct from o.craft_other then n.craft_other else w.craft_other end,
         shoe_size = case when w.shoe_size is not distinct from o.shoe_size then n.shoe_size else w.shoe_size end,
         uniform_size = case when w.uniform_size is not distinct from o.uniform_size then n.uniform_size else w.uniform_size end
     where w.code = o.employee_code;
  exception when check_violation or not_null_violation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'بعض البيانات ناقصة أو صيغتها غير صحيحة. لم يُحفظ التعديل.';
  end;
end $$;

-- 4) ما يُضاف في جدول العمال يصل إلى الطلب إن كان فارغًا فيه
create or replace function private.copy_iqama_to_request() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.worker_requests r
     set iqama_no  = coalesce(r.iqama_no, case when new.iqama_no ~ '^[0-9]{10}$' then new.iqama_no end),
         iqama_end = coalesce(r.iqama_end, case when new.iqama_end between date '2000-01-01' and date '2100-12-31' then new.iqama_end end)
   where r.employee_code = new.code and (r.iqama_no is null or r.iqama_end is null);
  return null;
end $$;
revoke all on function private.copy_iqama_to_request() from public, anon, authenticated;
drop trigger if exists copy_iqama_to_request on public.workers;
create trigger copy_iqama_to_request after update of iqama_no, iqama_end on public.workers
  for each row when (new.iqama_no is distinct from old.iqama_no or new.iqama_end is distinct from old.iqama_end)
  execute function private.copy_iqama_to_request();

commit;

notify pgrst, 'reload schema';

-- 5) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'يقبل الطلب دون إقامة' as "البند",
         case when not attnotnull then 'سليم' else 'راجع' end as "الحالة"
    from pg_attribute where attrelid = 'public.worker_requests'::regclass and attname = 'iqama_no'
  union all
  select 2, 'الرابط العام يرسل فقط ولا يقرأ',
         case when has_any_column_privilege('anon', 'public.worker_requests', 'select')
                or has_any_column_privilege('anon', 'public.worker_requests', 'update')
                or not has_column_privilege('anon', 'public.worker_requests', 'iqama_no', 'insert')
                or not (select relrowsecurity from pg_class where oid = 'public.worker_requests'::regclass)
              then 'راجع' else 'سليم' end
  union all
  select 3, 'تعديل البيانات للموظفين فقط',
         case when has_function_privilege('anon', 'public.update_worker_request(uuid, jsonb)', 'execute')
                or not has_function_privilege('authenticated', 'public.update_worker_request(uuid, jsonb)', 'execute')
              then 'راجع' else 'سليم' end
) report
order by 1;
