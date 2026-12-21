import Foundation
import CoreVideo
import Vision
import ImageIO
import CoreImage

/// The lifecycle thread only changes this flag, never a VNRequest or CIContext.
final class BackgroundComputePolicy {
    private let lock = NSLock()
    private var value = false
    var background: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ background: Bool) { lock.lock(); value = background; lock.unlock() }
}

final class VisionDialogueOCR {
#if targetEnvironment(simulator)
    // The simulator shares its Vision/Metal service across independent OCR
    // owners. A serial FIFO gives the utility menu worker a turn even when
    // the dialogue worker keeps submitting reads. An unfair lock can starve
    // that worker. Physical iPhones retain their existing compute policy.
    private static let simulatorRequests = DispatchQueue(label:"dev.gamelingo.simulator.vision",qos:.userInitiated)
#endif
    private func perform(_ handler: VNImageRequestHandler, requests: [VNRequest]) throws {
        let probe = PipelineProbe.begin(.vision); defer { PipelineProbe.end(probe) }
#if targetEnvironment(simulator)
        try Self.simulatorRequests.sync { try handler.perform(requests) }
#else
        try handler.perform(requests)
#endif
    }
    private let request: VNRecognizeTextRequest = {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]; request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true; request.minimumTextHeight = 0.012
        return request
    }()
    var qualityTrace = false
    var captureLines = false
    var collectMenuEvidence = false { didSet { if !collectMenuEvidence { menuEvidenceLines = [] } } }
    private(set) var menuEvidenceLines: [OCRLine] = []
    var quality = QualitySettings()
    var strictRegion = false
    private var imageContext: CIContext
    private var background = false
    private let softwareImageContext: Bool
    private let backgroundPolicy: BackgroundComputePolicy
    init(softwareImageContext: Bool = false, backgroundPolicy: BackgroundComputePolicy = BackgroundComputePolicy()) {
        self.backgroundPolicy = backgroundPolicy
        self.softwareImageContext = softwareImageContext
#if targetEnvironment(simulator)
        imageContext = CIContext(options:[.cacheIntermediates:false,.useSoftwareRenderer:true])
        request.usesCPUOnly = true
#else
        imageContext = CIContext(options:[.cacheIntermediates:false,.useSoftwareRenderer:softwareImageContext])
        request.usesCPUOnly = softwareImageContext
#endif
    }
    /// Owner-queue cleanup only; recognition options/regions remain unchanged.
    func releaseImageCaches() { imageContext.clearCaches() }
    private func cropped(_ buffer: CVPixelBuffer, roi: SourceBox) throws -> CGImage {
        applyRequestedBackground()
        let width = Double(CVPixelBufferGetWidth(buffer)), height = Double(CVPixelBufferGetHeight(buffer))
        // Round inward: no pixel outside a manual selection reaches Vision.
        let left = ceil(roi.x*width), right = floor((roi.x+roi.w)*width)
        let bottom = ceil((1-roi.y-roi.h)*height), top = floor((1-roi.y)*height)
        let rect = CGRect(x:left,y:bottom,width:right-left,height:top-bottom)
        guard rect.width >= 2, rect.height >= 2, let image = imageContext.createCGImage(CIImage(cvPixelBuffer:buffer).cropped(to:rect),from:rect) else { throw LingoError.invalid("منطقة القراءة صغيرة جدًا") }
        return image
    }
    func menuLines(_ buffer: CVPixelBuffer, roi: SourceBox) throws -> [OCRLine] {
        guard roi.isValid else { return [] }
        return try menuLines(image:cropped(buffer,roi:roi),coordinateRegion:roi)
    }
    /// Automatic discovery uses the existing full pixel buffer, without an
    /// intermediate RGB image, copy, mask or reduced OCR region.
    func fullFrameMenuLines(_ buffer: CVPixelBuffer) throws -> [OCRLine] {
        applyRequestedBackground()
        let full = SourceBox(x:0,y:0,w:1,h:1)
        #if targetEnvironment(simulator)
        // Preserve the tested simulator workaround for its shared Metal service.
        return try menuLines(buffer,roi:full)
        #else
        if softwareImageContext { return try menuLines(buffer,roi:full) }
        let request = menuRequest()
        try perform(VNImageRequestHandler(cvPixelBuffer:buffer,orientation:.up,options:[:]),requests:[request])
        return menuReadings(request,roi:full)
        #endif
    }
    func menuLines(_ buffer: CVPixelBuffer, regions: [SourceBox]) throws -> [OCRLine] {
        guard !regions.isEmpty, regions.count <= 32, regions.allSatisfy(\.isValid) else { return [] }
        let image = CIImage(cvPixelBuffer:buffer), extent = image.extent
        var masked = CIImage(color:CIColor.black).cropped(to:extent)
        for region in regions {
            let left = ceil(region.x*extent.width), right = floor((region.x+region.w)*extent.width)
            let bottom = ceil((1-region.y-region.h)*extent.height), top = floor((1-region.y)*extent.height)
            let rect = CGRect(x:left,y:bottom,width:right-left,height:top-bottom)
            masked = image.cropped(to:rect).composited(over:masked)
        }
        guard let cg = imageContext.createCGImage(masked,from:extent) else { return [] }
        let lines = try menuLines(image:cg,coordinateRegion:SourceBox(x:0,y:0,w:1,h:1))
        return lines.filter { line in regions.contains{$0.contains(line.box,tolerance:0.002)} }
    }
    private func menuRequest() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]; request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false; request.minimumTextHeight = 0.008
        request.usesCPUOnly = self.request.usesCPUOnly
        return request
    }
    private func menuLines(image: CGImage, coordinateRegion roi: SourceBox) throws -> [OCRLine] {
        let request = menuRequest()
        try perform(VNImageRequestHandler(cgImage:image,orientation:.up,options:[:]),requests:[request])
        return menuReadings(request,roi:roi)
    }
    private func menuReadings(_ request: VNRecognizeTextRequest, roi: SourceBox) -> [OCRLine] {
        return Array((request.results ?? []).compactMap { observation -> OCRLine? in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.7 else { return nil }
            let box = project(observation.boundingBox,roi:roi)
            guard roi.contains(box,tolerance:0.002) else { return nil }
            return OCRLine(text:candidate.string,box:box,confidence:Double(candidate.confidence))
        }.prefix(64))
    }
    private(set) var nameConfidence = NameConfidenceCounts()
    private var dictionaryKey: String?
    var configuredCustomWords: [String] { request.customWords }
    var usesLanguageCorrection: Bool { request.usesLanguageCorrection }
    private var selector = DialogueSelection()
    private(set) var lastLines: [OCRLine] = []
    private(set) var lastSegments: [OCRLine] = []
    private(set) var confidence: Double = 0
    private(set) var sourceAbsent = false
    private(set) var separateSpeakerLabel = false
    private(set) var content = DialogueContent(text:"",speaker:nil)
    private(set) var sourceCoverage: SourceBox?
    private(set) var sourceParts: [DialogueSourcePart] = []
    /// Safe from the lifecycle thread even while the OCR owner is busy.
    func requestBackground(_ value: Bool) { backgroundPolicy.set(value) }
    private func applyRequestedBackground() {
        applyBackground(backgroundPolicy.background)
    }
    private(set) var punctuationTrace = ""
    private func project(_ b: CGRect, roi: SourceBox) -> SourceBox {
        SourceBox(x:roi.x+Double(b.minX)*roi.w,y:roi.y+Double(1-b.maxY)*roi.h,w:Double(b.width)*roi.w,h:Double(b.height)*roi.h)
    }
    /// Vision may merge a side label and dialogue into one observation. Split
    /// only when character boxes prove a gap much larger than a normal space.
    private func visualLines(_ candidate: VNRecognizedText, box: CGRect, roi: SourceBox, knownNames: String) -> [OCRLine] {
        let text = candidate.string, confidence = Double(candidate.confidence)
        let original = OCRLine(text:text,box:project(box,roi:roi),confidence:confidence)
        if DialogueContent.parse(text,knownNames:knownNames,confidence:confidence,quality:quality).speaker != nil { return [original] }
        let words = text.split(whereSeparator:\.isWhitespace)
        guard words.count >= 3 else { return [original] }
        for leading in [true,false] {
            for count in (1...min(3,words.count-2)).reversed() {
                let names = leading ? Array(words.prefix(count)) : Array(words.suffix(count))
                let body = leading ? Array(words.dropFirst(count)) : Array(words.dropLast(count))
                let nameRange = names.first!.startIndex..<names.last!.endIndex
                let label = String(text[nameRange])
                let classified = DialogueContent.isName(label,knownNames:knownNames,confidence:confidence,quality:quality)
                let possibleLabel = quality[.speakerClassification] && SpeakerEvidence.shape(label) && !SpeakerEvidence.excluded(label) && label.first?.isUppercase == true
                guard classified || possibleLabel else { continue }
                let bodyRange = body.first!.startIndex..<body.last!.endIndex
                guard let a = try? candidate.boundingBox(for:nameRange), let b = try? candidate.boundingBox(for:bodyRange) else { continue }
                let gap = max(a.boundingBox.minX-b.boundingBox.maxX,b.boundingBox.minX-a.boundingBox.maxX)
                guard gap > max(0.012,0.6*max(a.boundingBox.height,b.boundingBox.height)) else { continue }
                return [OCRLine(text:String(text[nameRange]),box:project(a.boundingBox,roi:roi),confidence:confidence),
                        OCRLine(text:String(text[bodyRange]),box:project(b.boundingBox,roi:roi),confidence:confidence)]
            }
        }
        return [original]
    }
    func setBackground(_ background: Bool) { requestBackground(background) }
    private func applyBackground(_ background: Bool) {
        guard self.background != background else { return }
        self.background = background
        SessionReportRecorder.shared.event("ocr.compute_policy",token:SessionReportRecorder.shared.token,fields:["background":String(background),"cpu_only":String(background || softwareImageContext)])
#if targetEnvironment(simulator)
        request.usesCPUOnly = true
#else
        request.usesCPUOnly = background || softwareImageContext
        // CPU Vision alone is insufficient when a manual ROI/menu mask still
        // asks Core Image to create a GPU image after the screen locks.
        imageContext.clearCaches()
        imageContext = CIContext(options:[.cacheIntermediates:false,.useSoftwareRenderer:softwareImageContext || background])
#endif
    }
    func document(_ buffer: CVPixelBuffer) throws -> [String] {
        applyRequestedBackground()
        let document = VNRecognizeTextRequest()
        document.recognitionLanguages = ["en-US"]; document.recognitionLevel = .accurate
        document.usesLanguageCorrection = true; document.minimumTextHeight = 0.008
        document.usesCPUOnly = request.usesCPUOnly
        try perform(VNImageRequestHandler(cvPixelBuffer:buffer,orientation:.up,options:[:]),requests:[document])
        guard (document.results?.count ?? 0) <= 150 else { throw LingoError.invalid("قسّم المستند إلى صفحات أصغر") }
        let lines = (document.results ?? []).compactMap { observation -> DocumentLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let b = observation.boundingBox
            return DocumentLine(text:candidate.string,box:SourceBox(x:Double(b.minX),y:Double(1-b.maxY),w:Double(b.width),h:Double(b.height)),confidence:Double(candidate.confidence))
        }
        return DocumentText.paragraphs(lines)
    }
    func recognize(_ buffer: CVPixelBuffer, roi: SourceBox, knownNames: String = "", dictionaryNames: String? = nil, diagnosticSession: String? = nil) throws -> (String,SourceBox) {
        applyRequestedBackground()
        let diagnostic = diagnosticSession
        let diagnosticStarted = ProcessInfo.processInfo.systemUptime
        guard roi.isValid else { throw LingoError.invalid("منطقة الحوار غير صالحة") }
        // Vision's ROI is lower-left origin. The shared TV protocol uses top-left origin.
        request.regionOfInterest = strictRegion ? CGRect(x:0,y:0,width:1,height:1) : CGRect(x:roi.x,y:1-roi.y-roi.h,width:roi.w,height:roi.h)
        let dictionary = quality[.visionNames] ? (dictionaryNames ?? knownNames) : nil
        if dictionary != dictionaryKey {
            request.customWords = dictionary.map { VisionNameDictionary.words([$0]) } ?? []; dictionaryKey = dictionary
        }
        // Match the actual inward-rounded pixels, not the unrounded manual ROI.
        let fw = Double(CVPixelBufferGetWidth(buffer)), fh = Double(CVPixelBufferGetHeight(buffer))
        let roundedRegion = SourceBox(x:ceil(roi.x*fw)/fw,y:ceil(roi.y*fh)/fh,w:(floor((roi.x+roi.w)*fw)-ceil(roi.x*fw))/fw,h:(floor((roi.y+roi.h)*fh)-ceil(roi.y*fh))/fh)
        if strictRegion { try perform(VNImageRequestHandler(cgImage:cropped(buffer,roi:roi),orientation:.up,options:[:]),requests:[request]) }
        else { try perform(VNImageRequestHandler(cvPixelBuffer:buffer,orientation:.up,options:[:]),requests:[request]) }
        sourceAbsent = (request.results ?? []).isEmpty
        var lines: [OCRLine] = [], raw: [OCRLine] = [], uncertainGeometry: [OCRLine] = []
        var diagnosticLowConfidence = 0
        for observation in request.results ?? [] {
            let b = observation.boundingBox
            guard let candidate = observation.topCandidates(1).first else {
                uncertainGeometry.append(OCRLine(text:"",box:project(b,roi:roi),confidence:0)); continue
            }
            if captureLines || qualityTrace || collectMenuEvidence {
                raw.append(OCRLine(text:candidate.string,box:project(b,roi:roi),confidence:Double(candidate.confidence)))
            }
            guard candidate.confidence >= 0.2 else {
                diagnosticLowConfidence += 1
                uncertainGeometry.append(OCRLine(text:"",box:project(b,roi:roi),confidence:Double(candidate.confidence))); continue
            }
            // Preserve the original eligibility and glyph-gap segmentation;
            // debug raw observations are recorded before those transformations.
            lines.append(contentsOf:visualLines(candidate,box:b,roi:roi,knownNames:knownNames))
        }
        lastLines = captureLines ? Array(raw.prefix(150)) : []
        menuEvidenceLines = collectMenuEvidence ? Array(raw.prefix(41)) : []
        lastSegments = captureLines ? Array(lines.prefix(150)) : []
        punctuationTrace = qualityTrace ? SubtitlePresentation.punctuation(raw.map(\.text).joined(separator:" ")) : ""
        if quality[.speakerClassification] || quality[.visionNames] { nameConfidence.observe(lines) }
        let reading = DialogueObservation.resolve(lines,roi:roi,knownNames:knownNames,selector:&selector,quality:quality)
        SessionReportRecorder.shared.event("ocr.normalized_segmented_selected",token:diagnostic,fields:["observations":String(request.results?.count ?? 0),"segments":String(lines.count),"low_confidence_filtered":String(diagnosticLowConfidence),"selected_characters":String(reading.content.text.count),"confidence":String(reading.confidence),"stage_ms":String((ProcessInfo.processInfo.systemUptime-diagnosticStarted)*1000),"result":reading.content.text.isEmpty ? "empty_or_rejected" : "selected","selected_raw_sample":SessionReportRecorder.safeText(reading.rawText)],every:16)
        confidence = reading.confidence; content = reading.content; separateSpeakerLabel = reading.separateSpeakerLabel
        sourceCoverage = reading.content.sourceCoverage.flatMap { selected in
            // Weak/unreadable neighbouring observations may be another source
            // line. They can veto a mask, never expand it or enter translation.
            guard DialogueObservation.completeCoverage(selected,lines:uncertainGeometry,selected:[]) != nil,
                  let box = DialogueSourceGeometry.coverage(selected,region:roi,actualRegion:strictRegion ? roundedRegion : nil),
                  DialogueSourceGeometry.isUnclipped(box,region:strictRegion ? roundedRegion : roi,frameWidth:fw,frameHeight:fh) else { return nil }
            return box
        }
        sourceParts = sourceCoverage == nil ? [] : reading.content.sourceParts.compactMap { part in
            DialogueSourceGeometry.coverage(part.box,region:roi,actualRegion:strictRegion ? roundedRegion : nil).map { DialogueSourcePart(box:$0,speaker:part.speaker) }
        }
        if sourceParts.count != reading.content.sourceParts.count { sourceCoverage = nil; sourceParts = [] }
        return (reading.rawText,reading.box)
    }
    func select(_ lines: [OCRLine], roi: SourceBox) -> [OCRLine] { selector.select(lines,roi:roi) }
}
