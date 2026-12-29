// يبني تنسيق تطبيق المشرف (index.html) مسبقًا في assets/supervisor-app.css، بدل أن يولّده المتصفح عند كل فتح.
// يُشغَّل بعد كل تعديل في index.html:  cd tools && npm install && npm run build
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { createHash } from 'node:crypto';
import postcss from 'postcss';
import tailwind from 'tailwindcss';
import config from './tailwind.config.js';

const root = new URL('../', import.meta.url), page = new URL('index.html', root);
const html = readFileSync(page, 'utf8');
const { css } = await postcss([tailwind({ ...config, content: [{ raw: html, extension: 'html' }] })])
    .process('@tailwind base;@tailwind components;@tailwind utilities;', { from: undefined });
mkdirSync(new URL('assets/', root), { recursive: true });
writeFileSync(new URL('assets/supervisor-app.css', root), css);
// الرقم في آخر الرابط يتغيّر مع المحتوى، فلا يعرض المتصفح تنسيقًا قديمًا مع صفحة جديدة
const version = createHash('sha256').update(css).digest('hex').slice(0, 8);
const next = html.replace(/assets\/supervisor-app\.css(\?v=\w+)?/, `assets/supervisor-app.css?v=${version}`);
if (!next.includes(`?v=${version}`)) throw new Error('رابط assets/supervisor-app.css غير موجود في index.html');
writeFileSync(page, next);
console.log('assets/supervisor-app.css', css.length, version);
