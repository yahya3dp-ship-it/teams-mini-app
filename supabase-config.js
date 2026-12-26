// إعدادات الاتصال المشتركة بين صفحات المشروع | الإصدار v1.2 | 2026-12-26 | متصل بـ teams planning
// المفتاح هنا هو المفتاح العام (sb_publishable_...) المخصص للصفحات العامة.
// يُمنع نهائيًا وضع المفتاح السري (sb_secret_... أو service_role) في هذا الملف.
const SUPABASE_URL = 'https://wgiojybhlswfokksllqh.supabase.co';
const SUPABASE_PUBLISHABLE_KEY = 'sb_publishable_80WrphDMO13fyIm1q3ohBw_1SOreFe3';

const connected = /^https:\/\/[a-z0-9]+\.supabase\.co$/.test(SUPABASE_URL)
    && SUPABASE_PUBLISHABLE_KEY.startsWith('sb_publishable_');
