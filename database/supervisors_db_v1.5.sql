-- ============================================================
-- supervisors_db  |  الإصدار v1.5  |  2026-12-26
-- يضيف عمود "مشرف؟" (نعم / لا) إلى جدول العمال، بأسلوب عمودي القيادة والرخصة نفسه.
-- يُشغّل بعد supervisors_db_v1.4.sql، ولا يحل محله.
--
-- * لا تتغير بيانات العمال الحاليين: يبقى العمود فارغًا لديهم إلى أن تُحدَّد قيمته.
-- * لا علاقة له بجدول supervisors: قائمة اختيار المشرف في شاشة التسكين تبقى من ذلك الجدول وحده.
-- * يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- * آخر نتيجة تظهر هي تقرير المراجعة (قراءة فقط).
-- ============================================================

begin;

alter table public.workers add column if not exists is_supervisor text;
comment on column public.workers.is_supervisor is 'مشرف؟ (نعم / لا)';

-- نعم أو لا أو فارغ فقط
alter table public.workers drop constraint if exists workers_is_supervisor_yes_no;
alter table public.workers add constraint workers_is_supervisor_yes_no check (is_supervisor in ('نعم', 'لا', ''));

commit;

notify pgrst, 'reload schema';

-- تقرير المراجعة
select count(*)                                          as "عدد العمال",
       count(*) filter (where is_supervisor = 'نعم')     as "مشرف: نعم",
       count(*) filter (where is_supervisor = 'لا')      as "مشرف: لا",
       count(*) filter (where coalesce(is_supervisor, '') = '') as "لم يُحدَّد"
from public.workers;
