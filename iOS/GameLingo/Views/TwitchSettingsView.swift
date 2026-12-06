import SwiftUI

struct TwitchStatusRow: View {
    @ObservedObject var output: TwitchOutput
    var body: some View { Text(output.status).font(.footnote).foregroundColor(.secondary) }
}

struct TwitchSettingsView: View {
    @ObservedObject var output: TwitchOutput
    var body: some View {
        Form {
            Section("حساب وقناة البث") {
                TextField("Client ID العام",text:$output.clientID).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(output.busy || output.linked)
                Text("سجّل GameLingo في Twitch Developer Console بنوع Public، وأضف رابط الرد أدناه حرفيًا. لا تُدخل Client Secret.").font(.footnote)
                Text(TwitchAuthorization.redirect).font(.footnote).textSelection(.enabled).environment(\.layoutDirection,.leftToRight)
                Link("فتح Twitch Developer Console",destination:URL(string:"https://dev.twitch.tv/console/apps")!)
                Button(output.linked ? "تبديل الحساب" : "ربط حساب Twitch") { output.connect() }.disabled(output.busy)
                if output.busy { ProgressView(); Button("إلغاء تسجيل الدخول") { output.disconnect() } }
                if output.linked { Text("قناة الإرسال: "+output.account); Button("إلغاء الربط",role:.destructive) { output.disconnect() } }
                Button("إعادة التحقق من الاتصال والتفويض") { output.revalidate() }.disabled(output.busy)
                Text(output.status).font(.footnote).accessibilityIdentifier("twitch.status")
            }
            Section("طريقة العرض") {
                Text("اربط حساب القناة نفسها التي يبث إليها PS5. فعّل Display Chat من خيارات البث على PS5. يلزم بث مباشر في هذا النموذج، وقد تكون الدردشة عامة. النص العربي واسم المتحدث يمران عبر Twitch؛ تبقى قراءة الصورة والترجمة على الآيفون.")
                Text("PS5 يتحكم في موضع الدردشة وحجمها وخلفيتها ومدة بقائها. إعدادات مستقبل TV وتغطية النص الأصلي لا تؤثر على Twitch. لا يمكن لهذا المسار مسح الرسائل أو تطبيق مؤقتات GameLingo. إن كانت القناة ضمن Shared Chat فقد تظهر الرسائل في القنوات المشاركة أيضًا.").font(.footnote)
                Text("قبول Twitch للإرسال لا يؤكد ظهوره فوق HDMI. جرّب أولًا رسالة اصطناعية أثناء البث، ثم تحقق بصريًا من العربية والمتحدث وعلامات الترقيم.").font(.footnote)
                Button("إرسال رسالة اختبار اصطناعية أثناء الجلسة") {
                    output.observe(["type":"subtitle_show","id":"synthetic-"+UUID().uuidString,"translated":"هذه رسالة اختبار عربية جديدة: هل تظهر فوق اللعبة؟","speaker":["arabic":"اختبار"],"observed_uptime":ProcessInfo.processInfo.systemUptime])
                }.disabled(!output.canSendTest)
            }
            Section("قياسات الجلسة") {
                LabeledContent("قبلها Twitch · الظهور غير مؤكد",value:String(output.accepted))
                LabeledContent("رفضها Twitch",value:String(output.rejected))
                LabeledContent("إرسال غير مؤكد · لا يُعاد",value:String(output.uncertain))
                Text("أحدث جملة فقط تنتظر الإرسال، وتُسقط بعد 8 ثوانٍ من ملاحظة المصدر. الحوار الطويل جدًا يُسقط كاملًا بدل تقسيمه. إيقاف الجلسة يلغي الانتظار؛ لا يمكن سحب طلب وصل بالفعل إلى Twitch.").font(.footnote)
            }
        }.navigationTitle("Twitch · دردشة PS5")
    }
}
