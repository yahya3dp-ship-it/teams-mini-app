// إعدادات الاتصال المشتركة بين صفحات المشروع | الإصدار v1.1 | 2026-12-24 | متوصل بـ teams planning (قاعدة التجربة)
// المفتاح هنا هو المفتاح العام (sb_publishable_...) المخصص للصفحات العامة.
// ممنوع نهائياً وضع المفتاح السري (sb_secret_... أو service_role) في الملف ده.
const SUPABASE_URL = 'https://wgiojybhlswfokksllqh.supabase.co';
const SUPABASE_PUBLISHABLE_KEY = 'sb_publishable_80WrphDMO13fyIm1q3ohBw_1SOreFe3';
const TEST_MODE = true; // true = يظهر تنبيه "بيانات وهمية فقط"

const connected = /^https:\/\/[a-z0-9]+\.supabase\.co$/.test(SUPABASE_URL)
    && SUPABASE_PUBLISHABLE_KEY.startsWith('sb_publishable_');
