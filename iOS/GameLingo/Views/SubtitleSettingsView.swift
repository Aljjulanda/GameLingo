import SwiftUI
import UniformTypeIdentifiers

struct SubtitleSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var step = 5.0
    @State private var importing = false
    private let type = ["font_size":"حجم الخط","font_weight":"وزن الخط","text_opacity":"شفافية النص","line_spacing":"تباعد الأسطر","max_width":"أقصى عرض من شاشة التلفزيون %"]
    private let outline = ["outline_width":"سمك الحدود"]
    private let shadow = ["shadow_opacity":"شفافية الظل","shadow_x":"إزاحة الظل أفقيًا","shadow_y":"إزاحة الظل رأسيًا","shadow_blur":"تمويه الظل"]
    private let background = ["background_opacity":"شفافية الخلفية","padding_x":"حشو أفقي px","padding_y":"حشو رأسي px","radius":"تدوير الزوايا px"]
    private let timing = ["reading_speed":"حروف في الثانية","min_seconds":"أقل مدة قراءة (ث)","max_seconds":"أقصى مدة قراءة (ث)","hard_seconds":"الحد النهائي (ث)","fixed_seconds":"المدة الثابتة (ث)","disappearance_grace":"مهلة اختفاء المصدر (ث)","fade_ms":"التلاشي ms","max_entries":"أقصى عدد جمل","spacing":"تباعد الجمل px","max_height":"أقصى ارتفاع %","older_opacity":"شفافية الجمل السابقة %"]
    var body: some View {
        Form {
            Section { NavigationLink("تغطية الحوار الأصلي بالترجمة") { DialogueCoverSettingsView() } }
            Section("استيراد المظهر") {
                Button("استيراد مظهر محفوظ من Windows") { importing = true }
                Text("تُحفظ الإعدادات على iPhone وتُرسل تلقائيًا إلى التلفزيون المتصل. يمكن استيراد ملف settings.json السابق لنقل مظهرك الحالي.").font(.footnote).foregroundColor(.secondary)
            }
            Section("الخط والنص") {
                Toggle("إظهار أسماء المتحدثين",isOn:$model.settings.advanced.showSpeakers)
                if model.tvConnected && !model.tvSpeakers { Text("حدّث تطبيق TV لدعم الأسماء داخل السطر.").font(.footnote).foregroundColor(.secondary) }
                if model.settings.advanced.showSpeakers {
                ColorPicker("لون اسم المتحدث",selection:Binding(get:{ Color(hex:model.settings.advanced.speakerColor) },set:{ model.settings.advanced.speakerColor = $0.hexRGB }),supportsOpacity:false)
                Button("استعادة لون المتحدث الافتراضي") { model.settings.advanced.speakerColor = "#A6C7D8" }
                }
                Picker("عائلة الخط",selection:string("font_family")) {
                    Text("افتراضي Android").tag("sans-serif")
                    Text("Serif").tag("serif")
                    Text("Monospace").tag("monospace")
                    Text("Sans Medium").tag("sans-serif-medium")
                }
                TextField("اسم عائلة خط مخصص على التلفزيون",text:string("font_family")).textInputAutocapitalization(.never).autocorrectionDisabled()
                Toggle("خط عريض",isOn:flag("bold"))
                numberRows(type)
                colorRow("لون النص","text_color")
                Picker("المحاذاة",selection:string("alignment")) { Text("يمين").tag("right"); Text("وسط").tag("center"); Text("يسار").tag("left") }
                Toggle("التفاف النص",isOn:flag("wrap"))
            }
            Section("الحدود والظل") {
                Toggle("حدود النص",isOn:flag("outline"))
                if model.settings.display.bool("outline") { colorRow("لون الحدود","outline_color"); numberRows(outline) }
                Toggle("ظل النص",isOn:flag("shadow"))
                if model.settings.display.bool("shadow") { colorRow("لون الظل","shadow_color"); numberRows(shadow) }
            }
            Section("الخلفية") {
                Toggle("عرض الخلفية",isOn:flag("background"))
                if model.settings.display.bool("background") {
                Toggle("الخلفية بحجم النص",isOn:flag("fit_background"))
                colorRow("لون الخلفية","background_color")
                numberRows(background)
                Toggle("إطار الخلفية",isOn:flag("border"))
                if model.settings.display.bool("border") { colorRow("لون إطار الخلفية","border_color"); numberRows(["border_width":"سمك إطار الخلفية"]) }
                }
            }
            Section("الموضع بالبكسل") {
                Picker("خطوة التحريك",selection:$step) {
                    Text("1 px").tag(1.0); Text("5 px").tag(5.0); Text("10 px").tag(10.0)
                    if ![1.0,5.0,10.0].contains(step) { Text("\(Int(step)) px").tag(step) }
                }.pickerStyle(.segmented)
                PreciseNumberControl(title:"خطوة مخصصة px",value:$step,range:1...1000,defaultValue:5,integer:true)
                VStack {
                    Button { move(0,-1) } label: { Label("أعلى",systemImage:"arrow.up") }
                    HStack {
                        Button { move(-1,0) } label: { Label("يسار",systemImage:"arrow.left") }
                        Spacer()
                        Button { move(1,0) } label: { Label("يمين",systemImage:"arrow.right") }
                    }.environment(\.layoutDirection,.leftToRight)
                    Button { move(0,1) } label: { Label("أسفل",systemImage:"arrow.down") }
                }.buttonStyle(.bordered)
                numberRows(["x":"إزاحة X px","y":"إزاحة Y px","margin":"هامش الشاشة px"])
                Button("توسيط أسفل الشاشة") { model.settings.display.set("x",.number(0)); model.settings.display.set("y",.number(0)) }
            }
            Section("الجمل الذكية والتوقيت") {
                Toggle("مدة قراءة تكيفية",isOn:flag("adaptive"))
                numberRows(timing.filter { key,_ in
                    if key == "reading_speed" { return model.settings.display.bool("adaptive") }
                    if key == "fixed_seconds" { return !model.settings.display.bool("adaptive") }
                    return true
                })
                Text("الجملة الأحدث ثابتة عند الموضع المختار، والسابقة تتكدس فوقها. تصحيح OCR لا يعيد مؤقت الجملة. التلفزيون يدير الاختفاء تلقائيًا.").font(.footnote).foregroundColor(.secondary)
            }
        }.navigationTitle("المظهر المتقدم")
                .onAppear { step = model.settings.advanced.movementStep }
                .onChange(of:step) { model.settings.advanced.movementStep = $0 }
                .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
                    do {
                        let url = try result.get(), access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        model.settings.display = try TVSettings.importWire(Data(contentsOf:url))
                    } catch { model.errorMessage = error.localizedDescription }
                }
    }
    private func move(_ x: Double,_ y: Double) { model.move(x:x,y:y,step:step.isFinite ? max(1,min(1000,step)) : 5) }
    private func flag(_ key: String) -> Binding<Bool> { Binding(get:{ model.settings.display.bool(key) },set:{ model.settings.display.set(key,.bool($0)) }) }
    private func string(_ key: String) -> Binding<String> { Binding(get:{ model.settings.display.string(key) },set:{ model.settings.display.set(key,.string($0)) }) }
    private func numberRows(_ labels: [String:String]) -> some View {
        ForEach(labels.keys.sorted(),id:\.self) { key in
            if let bounds = DisplaySchema.shared.bounds[key] {
                PreciseNumberControl(title:labels[key]!,value:Binding(get:{ model.settings.display.number(key) },set:{ model.settings.display.set(key,.number($0)) }),range:bounds[0]...bounds[1],step:key.contains("seconds") || key=="disappearance_grace" ? 0.1 : key=="font_weight" ? 100 : 1,defaultValue:TVSettings().number(key),integer:["max_entries","x","y"].contains(key))
            }
        }
    }
    private func colorRow(_ title: String,_ key: String) -> some View {
        ColorPicker(title,selection:Binding(get:{ Color(hex:model.settings.display.string(key)) },set:{ model.settings.display.set(key,.string($0.hexRGB)) }),supportsOpacity:false)
    }
}

struct DialogueCoverSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var sample = 0
    @State private var exitDemo: UUID?
    private func number(_ key: String,_ title: String) -> some View {
        PreciseNumberControl(title:title,value:Binding(get:{model.settings.sourceCover.number(key)},set:{model.settings.sourceCover.set(key,.number($0))}),range:SourceCoverSettings.bounds[key]!,step:key == "font_weight" ? 100 : 1,defaultValue:SourceCoverSettings().number(key),integer:true)
    }
    private func color(_ key: String,_ title: String) -> some View {
        ColorPicker(title,selection:Binding(get:{Color(hex:model.settings.sourceCover.string(key))},set:{model.settings.sourceCover.set(key,.string($0.hexRGB))}),supportsOpacity:false)
    }
    var body: some View {
        Form {
            Section("تغطية الحوار على TV — إعداد عام لكل الألعاب") {
                Toggle("تغطية الحوار الأصلي بالترجمة",isOn:$model.settings.sourceCover.enabled)
                Text("للحوارات فقط. تغطية بخلفية فوق النص وليست إزالة للنص من صورة اللعبة. إيقاف الخيار يعيد المظهر الحالي. لا تغيّر ملفات الألعاب هذه الإعدادات.").font(.footnote)
                if model.settings.sourceCover.enabled && (!model.tvConnected || !model.tvDialogueCover || !model.tvStableCues || !model.tvSourceLifetime) {
                    Text("يلزم تحديث تطبيق TV إلى نسخة تدعم مربعات الحوار المنفصلة. عند اتصال نسخة قديمة يستمر العرض الحالي.").foregroundColor(.orange).font(.footnote)
                }
                Text("على الآيفون: العرض المحلي الحالي يبقى كما هو. المعاينة أدناه تشرح سياسة TV؛ اختلاف خط Android وتنضيده قد يغيّر التفاف الأسطر. المعاينة الفعلية على TV هي المرجع.").font(.footnote).foregroundColor(.secondary)
            }
            if model.settings.sourceCover.enabled {
                Section("معاينة مباشرة — شاشة مرجعية 1920 × 1080") {
                    Text("حالة المصدر أمثلة للمعاينة فقط؛ لا تغيّر اكتشاف الحوار أثناء اللعب.").font(.footnote)
                    Picker("حالة المصدر",selection:$sample) {
                        Text("سطر قصير").tag(0);Text("أسطر ومتحدث").tag(1);Text("العربية أطول").tag(2);Text("حافة الشاشة").tag(3);Text("هندسة مفقودة").tag(4)
                    }
                    SourceCoverPreview(settings:model.settings.sourceCover,sample:sample,showSpeaker:model.settings.advanced.showSpeakers,exitDemo:exitDemo)
                        .aspectRatio(16/9,contentMode:.fit).environment(\.layoutDirection,.leftToRight)
                    Text("الأصفر يمثل الأصل تحت التغطية. خفض عتامة الخلفية يُظهره. أقصى العرض والارتفاع يحدّان تنضيد العربية؛ لا يصغّران حاجب المصدر. عند تعارض الحدود مع خط مقروء يرجع العرض الحالي كاملًا دون حاجب.").font(.footnote)
                    Button("اختبار المهلة والتلاشي بعد تأكد الغياب") { exitDemo = UUID() }
                    Button("إعادة إظهار العينة") { exitDemo = nil }
                    Button(model.previewActive ? "إيقاف معاينة TV الفعلية" : "معاينة فعلية على TV — عينة ثابتة متعددة الأسطر") { model.preview(!model.previewActive) }
                        .disabled(!model.tvConnected || !model.tvDialogueCover || !model.tvStableCues || !model.tvSourceLifetime || !model.gameOptions.destination.tvEnabled)
                }
                Section("الخط — بكسل عند ارتفاع 1080") {
                    number("font_size","الحجم المطلوب")
                    number("min_font_size","الحد الأدنى المقروء")
                    number("font_weight","السماكة 100–900")
                    color("text_color","لون العربية")
                }
                Section("التغطية — هوامش بكسل عند ارتفاع 1080") {
                    color("background_color","لون الخلفية")
                    number("background_opacity","عتامة الخلفية % — 100 تخفي الأصل")
                    number("padding_x","هامش أفقي لأطراف النص وظله")
                    number("padding_y","هامش رأسي لأطراف النص وظله")
                }
                Section("المحاذاة مع المصدر") {
                    number("offset_x","إزاحة أفقية % من عرض الإطار — موجب لليمين")
                    number("offset_y","إزاحة رأسية % من ارتفاع الإطار — موجب للأسفل")
                    Text("ابدأ بصفر. الإزاحة تصحّح اختلاف محاذاة البث وHDMI؛ زيادتها قد تكشف الأصل. التحويل يفترض عرض صورة HDMI كاملة مع الحفاظ على نسبتها، دون تكبير أو قص من TV.").font(.footnote)
                }
                Section("تمدد العربية والأسطر") {
                    number("max_width","أقصى عرض العربية % من إطار اللعبة")
                    number("max_height","أقصى ارتفاع العربية % من إطار اللعبة")
                    number("max_lines","أقصى أسطر العربية — حتى 16")
                    number("line_spacing","تباعد الأسطر — بكسل عند ارتفاع 1080")
                    Picker("المحاذاة",selection:Binding(get:{model.settings.sourceCover.string("alignment")},set:{model.settings.sourceCover.set("alignment",.string($0))})) {
                        Text("يمين").tag("right");Text("وسط").tag("center");Text("يسار").tag("left")
                    }
                    Text("للمصدر ذي السطر الواحد، يُجرّب سطر عربي واحد بتوسيع العرض ثم تصغير الخط حتى الحد المقروء، وبعدها الالتفاف عند الحاجة. قد تمنع حدود الشاشة بعض الخيارات. حد الثلاثة في العرض القديم يخص الجمل المتراكبة ويبقى كما هو.").font(.footnote)
                }
                Section("الظهور والاختفاء") {
                    number("fade_ms","مدة التلاشي عند الاختفاء — مللي ثانية")
                    number("absence_ms","مدة البقاء بعد غياب المصدر، تشمل التلاشي — مللي ثانية")
                    Text("تحديث الموضع لا يعيد حركة دخول. عند حوار جديد يُزال الحاجب السابق فورًا، وتُستبدل الترجمة ذريًا بعد جاهزيتها. غياب OCR مرة واحدة لا يمسح الحوار.").font(.footnote)
                }
                Section {
                    Button("استعادة افتراضي هذا القسم فقط") { model.settings.sourceCover.restoreAppearance() }
                }
            }
        }.navigationTitle("تغطية الحوار")
    }
}

/// Same fit/fallback policy as TV; native iOS font measurement is deliberately
/// labelled as illustrative. Real TV preview uses Android's actual StaticLayout.
struct SourceCoverPreview: UIViewRepresentable {
    var settings: SourceCoverSettings
    var sample: Int
    var showSpeaker: Bool
    var exitDemo: UUID?
    func makeUIView(context: Context) -> SourceCoverPreviewCanvas { SourceCoverPreviewCanvas() }
    func updateUIView(_ view: SourceCoverPreviewCanvas, context: Context) {
        view.settings = settings; view.sample = sample; view.showSpeaker = showSpeaker; view.setNeedsDisplay()
        view.exitDemo(exitDemo)
    }
}

final class SourceCoverPreviewCanvas: UIView {
    var settings = SourceCoverSettings(), sample = 0, showSpeaker = true
    private var exitToken: UUID?, exitStarted: Double?
    private var redraw: Timer?
    deinit { redraw?.invalidate() }
    func exitDemo(_ token: UUID?) {
        guard token != exitToken else { return }
        exitToken = token; exitStarted = token == nil ? nil : ProcessInfo.processInfo.systemUptime
        redraw?.invalidate(); redraw = nil
        if token != nil {
            let timer = Timer(timeInterval:1/30.0,repeats:true) { [weak self] timer in
                guard let self, let started = self.exitStarted else { timer.invalidate(); return }
                self.setNeedsDisplay()
                if ProcessInfo.processInfo.systemUptime-started > self.settings.number("absence_ms")/1000+0.1 { timer.invalidate() }
            }
            redraw = timer; RunLoop.main.add(timer,forMode:.common)
        }
        setNeedsDisplay()
    }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), bounds.width > 0 else { return }
        context.saveGState(); defer { context.restoreGState() }
        context.scaleBy(x:bounds.width/1920,y:bounds.height/1080)
        UIColor.darkGray.setFill(); context.fill(CGRect(x:0,y:0,width:1920,height:1080))
        let s = settings
        // These are synthetic source units, not a detector setting.
        let sources: [(String,CGRect,Bool)]
        switch sample {
        case 0: sources = [("Wait here.",CGRect(x:740,y:820,width:440,height:55),false)]
        case 3: sources = [("Alex",CGRect(x:12,y:900,width:100,height:40),true),("Keep close.",CGRect(x:12,y:965,width:800,height:40),false)]
        default: sources = [("Alex",CGRect(x:480,y:700,width:110,height:40),true),("We should leave before the guards return.",CGRect(x:480,y:775,width:960,height:40),false),("Keep close. There is another way through the gate.",CGRect(x:480,y:850,width:1050,height:40),false)]
        }
        for (original,r,_) in sources { (original as NSString).draw(in:r,withAttributes:[.font:UIFont.systemFont(ofSize:36),.foregroundColor:UIColor.yellow]) }
        let text = sample == 0 ? "انتظر هنا." : sample == 2 ? String(repeating:"يجب أن نغادر المكان قبل عودة الحراس، ونسلك الطريق الآخر عبر البوابة. ",count:6) : "هذه ترجمة عربية أطول قليلًا لاختبار تغطية جميع أسطر الحوار الأصلي دون قص الكلمات."
        let px = CGFloat(s.number("padding_x")), py = CGFloat(s.number("padding_y"))
        let screen = CGRect(x:0,y:0,width:1920,height:1080)
        let raw = sources.map { $0.1.offsetBy(dx:s.number("offset_x")*19.2,dy:s.number("offset_y")*10.8) }
        var masks = raw.map { $0.insetBy(dx:-px,dy:-py).intersection(screen) }
        for i in raw.indices { for j in raw.indices where j > i {
            if raw[i].maxY <= raw[j].minY {
                let mid = (raw[i].maxY+raw[j].minY)/2
                masks[i].size.height = min(masks[i].maxY,mid-1)-masks[i].minY
                let bottom = masks[j].maxY; masks[j].origin.y = max(masks[j].minY,mid+1); masks[j].size.height = bottom-masks[j].minY
            }
        } }
        let body = sources.indices.filter { !sources[$0].2 }
        let maxW = CGFloat(s.number("max_width")*19.2), maxH = CGFloat(s.number("max_height")*10.8)
        let para = NSMutableParagraphStyle(); para.baseWritingDirection = .rightToLeft
        para.alignment = s.string("alignment") == "right" ? .right : s.string("alignment") == "left" ? .left : .center
        para.lineSpacing = s.number("line_spacing"); para.lineBreakMode = .byWordWrapping
        typealias Slice = (NSTextStorage,NSLayoutManager,NSTextContainer,NSRange,CGRect,CGFloat,Int)
        var selected: [Slice]?
        let minimum = CGFloat(s.number("min_font_size")), base = CGFloat(s.number("font_size"))
        let limits = body.count == 1 ? Array(Set([1,Int(s.number("max_lines"))])).sorted() : [Int(s.number("max_lines"))]
        if sample != 4 {
            for limit in limits {
                var size = base
                while true {
                    let weight = UIFont.Weight(rawValue:CGFloat((s.number("font_weight")-400)/500)*0.6)
                    let attributes: [NSAttributedString.Key:Any] = [.font:UIFont.systemFont(ofSize:size,weight:weight),.foregroundColor:UIColor(Color(hex:s.string("text_color"))),.paragraphStyle:para]
                    var width = min(maxW,max(1,body.map { masks[$0].width }.max() ?? 1))
                    while true {
                        let storage = NSTextStorage(string:text,attributes:attributes), layout = NSLayoutManager()
                        let container = NSTextContainer(size:CGSize(width:max(1,width-2*px),height:.greatestFiniteMagnitude))
                        container.lineFragmentPadding = 0;layout.addTextContainer(container);storage.addLayoutManager(layout);layout.ensureLayout(for:container)
                        var lines: [(NSRange,CGRect)] = []
                        layout.enumerateLineFragments(forGlyphRange:NSRange(location:0,length:layout.numberOfGlyphs)) { r,_,_,range,_ in lines.append((range,r)) }
                        var slices: [Slice] = []; var line = 0
                        if !lines.isEmpty && lines.count <= limit && layout.usedRect(for:container).width <= container.size.width+1 {
                            for (slot,index) in body.enumerated() {
                                let count = (lines.count-line+body.count-slot-1)/(body.count-slot)
                                if count == 0 { continue }
                                let last = line+count-1, h = lines[last].1.maxY-lines[line].1.minY
                                let anchor = raw[index]
                                let target = CGRect(x:max(0,min(1920-width,anchor.midX-width/2)),y:max(0,min(1080-h,anchor.midY-h/2)),width:width,height:h)
                                let range = NSRange(location:lines[line].0.location,length:NSMaxRange(lines[last].0)-lines[line].0.location)
                                slices.append((storage,layout,container,range,target,lines[line].1.minY,index));line += count
                            }
                            if showSpeaker, let index = sources.indices.first(where:{sources[$0].2}) {
                                let label = NSTextStorage(string:"\u{2066}Alex\u{2069}",attributes:attributes), manager = NSLayoutManager()
                                let w = min(maxW,max(masks[index].width,label.size().width+2*px+2)), box = NSTextContainer(size:CGSize(width:max(1,w-2*px),height:.greatestFiniteMagnitude))
                                box.lineFragmentPadding = 0;manager.addTextContainer(box);label.addLayoutManager(manager);manager.ensureLayout(for:box)
                                let h = manager.usedRect(for:box).height, anchor = raw[index]
                                let target = CGRect(x:max(0,min(1920-w,anchor.midX-w/2)),y:max(0,min(1080-h,anchor.midY-h/2)),width:w,height:h)
                                slices.append((label,manager,box,NSRange(location:0,length:manager.numberOfGlyphs),target,0,index))
                            }
                            let overlaps = slices.indices.contains { i in slices.indices.contains { j in j > i && slices[i].4.intersects(slices[j].4) } } || slices.contains { slice in masks.indices.contains { $0 != slice.6 && slice.4.intersects(masks[$0]) } }
                            if !overlaps && slices.reduce(CGFloat(0),{$0+$1.4.height}) <= maxH { selected = slices; break }
                        }
                        if width >= maxW { break }; width = min(maxW,width+max(20,maxW*0.08))
                    }
                    if selected != nil || size <= minimum { break };size = max(minimum,size-2)
                }
                if selected != nil { break }
            }
        }
        if let slices = selected {
            if let started = exitStarted { context.setAlpha(SourceCoverTiming.alpha(elapsed:(ProcessInfo.processInfo.systemUptime-started)*1000,absence:s.number("absence_ms"),fade:s.number("fade_ms"))) }
            UIColor(Color(hex:s.string("background_color"))).withAlphaComponent(s.number("background_opacity")/100).setFill()
            let path = UIBezierPath();for mask in masks { path.append(UIBezierPath(rect:mask)) };for slice in slices { path.append(UIBezierPath(rect:slice.4)) };path.fill()
            for (storage,layout,_,range,target,y,_) in slices {
                context.saveGState();context.clip(to:target)
                withExtendedLifetime(storage) { layout.drawGlyphs(forGlyphRange:range,at:CGPoint(x:target.minX+px,y:target.minY-y)) };context.restoreGState()
            }
        } else {
            let fallback = CGRect(x:150,y:620,width:1620,height:390)
            UIColor.black.setFill();context.fill(fallback)
            let paragraph = NSMutableParagraphStyle();paragraph.alignment = .center;paragraph.baseWritingDirection = .rightToLeft
            ("عودة للعرض الحالي: "+(sample == 4 ? "الهندسة غير متاحة" : "الحدود لا تكفي لخط مقروء")+"\n"+text as NSString).draw(in:fallback.insetBy(dx:24,dy:20),withAttributes:[.font:UIFont.systemFont(ofSize:36),.foregroundColor:UIColor.white,.paragraphStyle:paragraph])
        }
    }
}

extension Color {
    init(hex: String) {
        let value = UInt64(hex.dropFirst(),radix:16) ?? 0xffffff
        self.init(.sRGB,red:Double((value >> 16)&255)/255,green:Double((value >> 8)&255)/255,blue:Double(value&255)/255,opacity:1)
    }
    var hexRGB: String {
        var r: CGFloat = 0,g: CGFloat = 0,b: CGFloat = 0,a: CGFloat = 0
        UIColor(self).getRed(&r,green:&g,blue:&b,alpha:&a)
        return String(format:"#%02X%02X%02X",Int(r*255),Int(g*255),Int(b*255))
    }
}
