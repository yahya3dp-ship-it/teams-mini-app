// إعدادات الاتصال المشتركة بين صفحات المشروع
// المفتاح هنا هو المفتاح العام (sb_publishable_...) المخصص للصفحات العامة.
// ممنوع نهائياً وضع المفتاح السري (sb_secret_... أو service_role) في الملف ده.
const SUPABASE_URL = '';
const SUPABASE_PUBLISHABLE_KEY = '';
const TEST_MODE = true; // true = يظهر تنبيه "بيانات وهمية فقط"

const connected = /^https:\/\/[a-z0-9]+\.supabase\.co$/.test(SUPABASE_URL)
    && SUPABASE_PUBLISHABLE_KEY.startsWith('sb_publishable_');
