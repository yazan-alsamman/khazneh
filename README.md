# خزنتي

تطبيق Flutter لأجهزة iOS وAndroid لحفظ كلمات المرور ومفاتيح ENV وAPI ورموز الوصول. لكل سجل اسم ونوع وبريد أو اسم حساب اختياري. اضغط على القيمة المخفية ثم وافق على Face ID أو المصادقة البيومترية. يظهر زر النسخ بجانب القيمة. تختفي القيمة بعد 25 ثانية أو عند مغادرة التطبيق. استخدم «لصق القيمة كاملة» للقيم متعددة الأسطر مثل ملفات ENV.

## تشغيل الباك إند على الـVPS

تحتاج Docker Engine مع Docker Compose. يشغّل `compose.yaml` خدمة API وقاعدة البيانات داخل شبكة المشروع من دون نشر منافذ على السيرفر. أضف `compose.public-https.yaml` فقط إذا كان المنفذان TCP 80 و443 متاحَين على IPv4 وIPv6، وكان الوصول العام إليهما مسموحاً. يستخدم Caddy شهادة Let's Encrypt قصيرة الأجل لعنوان الـIP.

قبل إضافة Caddy، افحص مستمعي المنافذ والحاويات على السيرفر. إذا كانت المنافذ مستخدمة أو خاضعة لقيود وصول، توقّف قبل النشر العام ونسّق مسار HTTPS مع مدير السيرفر.

```bash
sudo ss -ltnp '( sport = :80 or sport = :443 )'
docker ps --format '{{.Names}}	{{.Ports}}'
docker compose ls
```

على السيرفر الجديد، استخدم اسم مشروع مستقل وثابت. إذا كان هناك نشر سابق للخزنة، تحقّق من اسم مشروعه ووحدة بياناته قبل اختيار اسم مشروع أو وحدة جديدة.

```bash
docker compose -p khaznati -f compose.yaml config --quiet
docker compose -p khaznati -f compose.yaml build api
docker compose -p khaznati -f compose.yaml run --rm --no-deps api python vps.py

export VAULT_HOST=187.127.76.76
docker compose -p khaznati -f compose.yaml -f compose.public-https.yaml config --quiet
docker compose -p khaznati -f compose.yaml -f compose.public-https.yaml up -d api https
docker compose -p khaznati -f compose.yaml -f compose.public-https.yaml logs --tail=80 https
```

أمر `python vps.py` ينشئ حساب الخزنة الشخصي مرة واحدة ويطلب البريد وكلمة مرور منفصلة. ينشئ Compose قاعدة SQLite داخل وحدة تخزين باسم `vault_data`، ويحتفظ Caddy بالشهادة في وحدة تخزين منفصلة ويجددها تلقائياً. احتفِظ بنسخة احتياطية من قاعدة البيانات عبر آلية النسخ الاحتياطي لـSQLite أو بعد إيقاف خدمة `api` مؤقتاً. لا تستخدم `docker compose down -v` عند تحديث التطبيق، لأن الخيار `-v` يحذف وحدات التخزين.

للتحقق من الشهادة والمسار بعد التشغيل، يجب أن يعيد الطلب التالي HTTP 401 عبر HTTPS، لأن قراءة العناصر تتطلب جلسة.

```bash
curl -sS -o /dev/null -w '%{http_code}\n' https://187.127.76.76/items
```

## النشر خلف nginx الموجود على السيرفر

على `187.127.76.76`، استخدم `vault.yazanalsamman.com` مع nginx الموجود. أضف سجل DNS من نوع A يشير إلى عنوان السيرفر. انشر سجل AAAA فقط إذا كان nginx سيخدم الموقع الجديد عبر IPv6 أيضاً. تأكد أن الدومين الفرعي والمنفذ المحلي `18080` متاحان قبل النشر.

```bash
docker compose -p khaznati -f compose.yaml -f compose.nginx.yaml config --quiet
docker compose -p khaznati -f compose.yaml -f compose.nginx.yaml up -d --build api
```

جهّز موقع HTTP مؤقتاً لهذا الدومين فقط يخدم مسار `/.well-known/acme-challenge/` من `/var/www/khaznati-acme` ويعيد 404 لباقي الطلبات. بعد فحص إعداد nginx وإعادة تحميله، أصدر الشهادة باستخدام `certbot certonly --webroot -w /var/www/khaznati-acme -d vault.yazanalsamman.com`. فعّل بعدها `deploy/nginx-vault.conf` ضمن إعدادات المواقع التي يقرأها nginx، وافحصه بـ `nginx -t` قبل إعادة التحميل. تحقّق من إعداد تجديد الشهادة وإعادة تحميل nginx بعدها. يجب أن يعيد `https://vault.yazanalsamman.com/items` حالة HTTP 401 من دون جلسة.

## تشغيل Flutter

استخدم Flutter 3.50.2 أو إصداراً متوافقاً. على Android يلزم JDK وAndroid SDK. على iPhone يلزم Mac عليه Xcode وإعداد توقيع لتطبيق Runner وجهاز مفعّل عليه Face ID.

```bash
flutter pub get
flutter run
```

عنوان السيرفر الافتراضي هو `https://vault.yazanalsamman.com`. استخدم `--dart-define=VAULT_API=https://your-server.example` عند تشغيل التطبيق على سيرفر آخر.

اربط الجهاز بالحساب الذي أنشأته على الـVPS مرة واحدة. استخدم عبارة التشفير الحالية إذا كانت الخزنة تحتوي على أسرار. عند إنشاء خزنة جديدة، اختر عبارة طويلة ومستقلة عن كلمة مرور الحساب. احتفظ بها لربط جهاز آخر أو استعادة الوصول بعد تغيير البصمات أو إعادة تثبيت التطبيق. يحفظ التطبيق بيانات الربط في تخزين الجهاز المحمي بالمصادقة البيومترية. بعد الربط، افتح الخزنة بالبصمة أو Face ID. تُقفل عند مغادرة التطبيق أو انتهاء مهلة الجلسة المحلية. يمكن اختيار «إعادة ربط الجهاز» إذا تغيرت بيانات الحساب أو تعذّر الوصول إلى الربط المخزّن. يتطلب الربط البيومتري Android 9 فأحدث أو iPhone ببصمة أو Face ID ورمز قفل مفعّل.

## مكان البيانات

- يشفّر Flutter القيم باستخدام AES-256-GCM ويشتق مفتاحها محلياً من عبارة الخزنة باستخدام PBKDF2-HMAC-SHA256 مع 600 ألف تكرار. يحفظ السيرفر القيمة المشفرة والاسم والنوع والبريد الاختياري. الحقول الثلاثة الأخيرة مرئية للسيرفر.
- يستخدم VPS تجزئة `scrypt` لحساب الدخول ويحدّ من معدل المحاولات. المصادقة البيومترية تتحكم بإظهار القيم في واجهة التطبيق.
- على iPhone تبقى القيمة المنسوخة محلياً لمدة دقيقة. على Android تُعلّم القيمة في الحافظة كبيانات حساسة، وتخضع مدة بقائها للنظام.

## الفحوص

```bash
flutter analyze
flutter test --dart-define=VAULT_API=https://vault.example.com
```

يتضمن مجلد `backend` أيضاً قالب AWS SAM لمن يختار نشر الباك إند على Cognito وLambda وDynamoDB. تشغيل المشروع على Hostinger يستخدم Docker Compose وSQLite.
