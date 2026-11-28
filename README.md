# GameLingo — Windows 0.5.2 / TV 0.5.1

ترجمة الحوار الإنجليزي المكتوب في الألعاب إلى العربية محليًا، عبر صورة ثانوية على Windows وطبقة على TCL. تقرير منع التكرار وتحسين مسار الصورة والقياسات في docs/VIDEO_PIPELINE_RESULTS_AR.md، وتفاصيل ميزات الحوار السابقة في docs/DIALOGUE_FOCUS_RESULTS_AR.md.

افتح GameLingo من «ابدأ»، واختر حساب البث ثم «فتح بث PS5». تبقى اليد على حساب اللعب المعتاد المختلف عن حساب البث. من «الترجمة» اضغط «بدء الترجمة». يجب أن تبقى نافذة بث chiaki مفتوحة؛ يمكن تغطيتها ببرنامج آخر.

«إعدادات عرض الترجمة» تضم المظهر والقراءة والتحريك بالبكسلات والأنماط والمعاينة. «الأداء واستهلاك الموارد» تضم الأوضاع والمراقبة والإدارة الآلية. ملفات الألعاب تحفظ منطقة الحوار والقاموس.

«قراءة الحوار والنص القريب» يحدد منطقة الحوار بصريًا لكل لعبة، ويحفظها. تركيز الحوار يعمل افتراضيًا. النص القريب اختياري ومعطل؛ يتطلب تحديد منطقته وحدود صورة 16:9 ومعايرة البث وتأكيد أن HDMI بلا قص. يُعرض كملصق صغير منفصل، وليس ضمن جمل الحوار. أوقف الترجمة عند فتح قوائم تشبه الحوار في الموضع نفسه.

الخلفية تحيط بالنص؛ أقصى عرض افتراضي 60% مع الحفاظ على قيم المظهر المحفوظة سابقًا. الجمل لها ساعات محلية مستقلة على التلفزيون، حد نهائي 8 ثوانٍ افتراضيًا، ومهلة اختفاء مصدر 1.5 ثانية، وتلاشي 200ms. توجد هذه القيم في إعدادات العرض. الاقتران المحفوظ يُستأنف تلقائيًا دون إعادة عرض جملة قديمة.

راجع BUILD.md للبناء من المصدر، وDEPENDENCIES.md وTHIRD_PARTY_LICENSES.md للتراخيص. تقارير evidence تميز اختبارات النافذة المولّدة عن القياسات على جهاز TCL.

## iPhone target

The native iPhone implementation lives in [iOS](iOS/README.md), alongside the existing Windows and Android TV applications. Start with its architecture, build-status and real-device verification notes. No unsigned IPA or Apple-device verification is claimed until an actual macOS build and acceptance run succeed.

iPhone and TV 0.6.0 (16) implementation and pending validation are documented in [the 0.6.0 report](validation/0.6.0-REPORT.md). This does not change the Windows release.
