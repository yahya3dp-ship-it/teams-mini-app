-- ============================================================
-- دور «مدير اطلاع وتعديل» | الإصدار v1.0 | 2026-12-31
-- يرى كل ما يراه المدير، ويعدّل ويضيف ويقبل ويستورد ويعتمد، ولا يحذف أي سجل.
-- يُشغَّل مرة واحدة من SQL Editor في قاعدة نظام الفرق، ولا يغيّر أي بيانات، ويمكن إعادة تشغيله.
-- يُشغَّل بعد distribution_v3.1.sql. لا يُعاد بعده تشغيل recruitment_v2.5.sql ولا documents_v1.2.sql
-- ولا distribution_v2.0.sql، لأنها تعيد تعريف الأدوار. إن حدث ذلك فأعد تشغيل هذا الملف.
--
-- إضافة الحساب، بعد إنشائه من Authentication ثم Users:
--   select private.add_staff('email@example.com', 'مدير اطلاع وتعديل');
-- إلغاء الدور:
--   select private.remove_staff('email@example.com', 'مدير اطلاع وتعديل');
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('private.require_distribution()') is null or to_regprocedure('public.documents_fields_undo(bigint)') is null
     or to_regprocedure('public.distribution_appoint_entry(text)') is null then
    raise exception 'شغّل ملفات نظام الفرق السابقة أولًا (آخرها distribution_v3.1.sql). لم يُجرَ أي تعديل.';
  end if;
end $$;

-- 1) الدور
alter table private.staff_roles drop constraint if exists staff_roles_role_check;
alter table private.staff_roles add constraint staff_roles_role_check
  check (role in ('accountant', 'housing', 'manager', 'documents', 'supervisors_manager', 'manager_editor'));

-- كل أمر يسأل عن دور المدير يقبل هذا الدور أيضًا، والحذف وحده ممنوع (القسم 2)
create or replace function private.has_role(p_role text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.staff_roles s where s.user_id = (select auth.uid())
    and (s.role = p_role or p_role = 'manager' and s.role = 'manager_editor'));
$$;

-- تعرض الصفحات شاشة المدير لهذا الدور، وتعرف من can_delete هل تُظهر أزرار الحذف
create or replace function public.my_roles() returns text[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(r.role order by r.role = 'manager' desc, r.role), '{}') from (
    select distinct case s.role when 'manager_editor' then 'manager' else s.role end as role
      from private.staff_roles s where s.user_id = (select auth.uid())) r;
$$;

-- من يملك دور «مدير» الكامل مع هذا الدور يبقى له الحذف
create or replace function public.can_delete() returns boolean
language sql stable security definer set search_path = '' as $$
  select not exists (select 1 from private.staff_roles s where s.user_id = (select auth.uid()) and s.role = 'manager_editor')
      or exists (select 1 from private.staff_roles s where s.user_id = (select auth.uid()) and s.role = 'manager');
$$;
revoke all on function public.can_delete() from public, anon, authenticated;
grant execute on function public.can_delete() to authenticated;

-- 2) منع الحذف من الجداول نفسها، فيشمل كل شاشة وكل أمر
create or replace function private.refuse_delete() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not public.can_delete() then
    raise exception 'صلاحية هذا الحساب هي الاطلاع والتعديل دون الحذف، وهذه العملية تحذف سجلات. لم يتغيّر شيء.' using errcode = '42501';
  end if;
  return old;
end $$;
revoke all on function private.refuse_delete() from public, anon, authenticated;

-- يُستثنى ما يُعاد كتابته عند كل حفظ: جداول التوزيع اليومي (daily_*)، وأسماء المعلومات التي أضافها استيراد جرى التراجع عنه
do $$
declare
  t regclass;
begin
  for t in select c.oid::regclass from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') and not c.relispartition
            and c.relname not like 'daily\_%' and c.relname <> 'documents_fields'
  loop
    execute format('drop trigger if exists a_refuse_delete on %s', t);
    execute format('create trigger a_refuse_delete before delete on %s for each row execute function private.refuse_delete()', t);
  end loop;
end $$;

-- صور الطلبات المحذوفة يحذفها المدير وحده
create or replace function private.can_delete_photo(p_file text) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.has_role('manager') and public.can_delete() and exists (select 1 from private.pending_photo_deletions p where p.file = p_file);
$$;

-- 3) أوامر الإعداد (من SQL Editor فقط)
create or replace function private.role_key(p_role text) returns text
language plpgsql immutable set search_path = '' as $$
begin
  return case btrim(p_role) when 'محاسب' then 'accountant' when 'مسؤول تسكين' then 'housing' when 'مدير' then 'manager'
    when 'مسؤول الوثائق' then 'documents' when 'مسؤول وثائق' then 'documents'
    when 'مدير المشرفين' then 'supervisors_manager' when 'مدير مشرفين' then 'supervisors_manager'
    when 'مدير اطلاع وتعديل' then 'manager_editor' end;
end $$;

create or replace function private.add_staff(p_email text, p_role text) returns text
language plpgsql set search_path = '' as $$
declare
  v_id   uuid;
  v_role text := private.role_key(p_role);
  v_old  text := case v_role when 'manager' then 'manager_editor' when 'manager_editor' then 'manager' end;
begin
  if v_role is null then
    raise exception 'يجب أن يكون الدور: مدير، أو: مدير اطلاع وتعديل، أو: محاسب، أو: مسؤول تسكين، أو: مسؤول الوثائق، أو: مدير المشرفين.';
  end if;
  select u.id into v_id from auth.users u where lower(u.email) = lower(btrim(p_email));
  if v_id is null then
    raise exception 'لا يوجد حساب بهذا البريد الإلكتروني. أنشئه أولًا من Authentication ثم Users.';
  end if;
  if v_role = 'manager_editor' and exists (select 1 from private.staff_roles s where s.user_id = v_id and s.role = 'manager')
     and not exists (select 1 from private.staff_roles s where s.user_id <> v_id and s.role = 'manager') then
    raise exception 'هذا هو حساب المدير الوحيد. أضف مديرًا آخر بصلاحية كاملة أولًا. لم يتغيّر شيء.';
  end if;
  insert into private.staff_roles (user_id, role) values (v_id, v_role) on conflict do nothing;
  -- الدوران لا يجتمعان: الأخير يحل محل السابق
  delete from private.staff_roles s where s.user_id = v_id and s.role = v_old;
  return 'تم. أصبح دور الحساب: ' || btrim(p_role) || case when found then '، بدلًا من دوره السابق' else '' end;
end $$;

commit;

notify pgrst, 'reload schema';

-- 4) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'الحذف ممنوع على الدور الجديد في كل الجداول' as "البند",
         case when count(*) > 0 and bool_and(exists (select 1 from pg_trigger t where t.tgrelid = c.oid and t.tgname = 'a_refuse_delete' and t.tgenabled <> 'D'))
              then 'سليم' else 'راجع' end as "الحالة"
    from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') and not c.relispartition
     and c.relname not like 'daily\_%' and c.relname <> 'documents_fields'
  union all
  select 2, 'الرابط العام لا يستطيع استخدام الأوامر الجديدة',
         case when has_function_privilege('anon', 'public.can_delete()', 'execute') or has_function_privilege('anon', 'public.my_roles()', 'execute')
                or has_function_privilege('authenticated', 'private.add_staff(text, text)', 'execute') then 'راجع' else 'سليم' end
  union all
  select 3, 'عدد حسابات «مدير» (صلاحية كاملة)', count(*)::text from private.staff_roles where role = 'manager'
  union all
  select 4, 'عدد حسابات «مدير اطلاع وتعديل»', count(*)::text from private.staff_roles where role = 'manager_editor'
) report
order by 1;
