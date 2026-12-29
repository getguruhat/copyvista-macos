import AppKit
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

struct ScreenshotInfo {
    var name: String
    var category: String
    var usedAppleIntelligence: Bool
}

/// What Vision found in a screenshot: its text and the objects it recognised.
struct Reading {
    var text: String
    var labels: [String]
}

/// Works out what a screenshot shows, using only on-device Apple frameworks:
/// Vision (text recognition + image classification) and, when available, the
/// Apple Intelligence on-device language model (FoundationModels) to turn that
/// into a short file name and a folder category.
enum AINamer {
    static let categories = ["Code", "Design", "Web", "Chat", "Documents", "Photos", "Video", "Games", "Finance", "Errors", "Other"]

    static var modelStatus: String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return "Apple Intelligence ready"
            case .unavailable(let reason): return "Apple Intelligence unavailable (\(reason)) - using Vision"
            }
        }
        #endif
        return "Apple Intelligence needs macOS 26 - using Vision"
    }

    static func read(_ image: CGImage) async -> Reading {
        let (text, labels) = await Task.detached(priority: .userInitiated) { vision(image) }.value
        return Reading(text: text, labels: labels)
    }

    static func analyze(_ image: CGImage, appName: String?) async -> ScreenshotInfo {
        await analyze(reading: await read(image), appName: appName)
    }

    static func analyze(reading: Reading, appName: String?) async -> ScreenshotInfo {
        let text = String(reading.text.prefix(1500)), labels = reading.labels

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), let info = await askModel(text: text, labels: labels, appName: appName) {
            return info
        }
        #endif
        return heuristic(text: text, labels: labels, appName: appName)
    }

    // MARK: Vision

    static func vision(_ image: CGImage) -> (text: String, labels: [String]) {
        let ocr = VNRecognizeTextRequest()
        ocr.recognitionLevel = .accurate
        ocr.usesLanguageCorrection = true
        let classify = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([ocr, classify])

        var lines: [String] = []
        for obs in ocr.results ?? [] {
            if let top = obs.topCandidates(1).first, top.confidence > 0.4 { lines.append(top.string) }
        }
        let text = String(lines.joined(separator: "\n").prefix(4000))

        let labels = (classify.results ?? [])
            .filter { $0.confidence > 0.2 }
            .sorted { $0.confidence > $1.confidence }
            .prefix(5)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
        return (text, Array(labels))
    }

    // MARK: Apple Intelligence

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func askModel(text: String, labels: [String], appName: String?) async -> ScreenshotInfo? {
        guard case .available = SystemLanguageModel.default.availability else { return nil }

        let session = LanguageModelSession(instructions: """
            You name screenshot files. Given the text found in a screenshot, the objects detected in it \
            and the app it was taken in, reply with exactly two lines and nothing else:
            NAME: <a specific, descriptive file name of 3 to 6 words, no extension, no punctuation>
            CATEGORY: <exactly one of: \(categories.joined(separator: ", "))>
            Build the name from concrete details in the text: titles, names, numbers, error messages, \
            topics. Use the detected objects only when there is little text. Never use generic words \
            such as screenshot, image, page, picture or printed. \
            Example: NAME: Xcode build error missing module Alamofire
            """)
        let prompt = """
            App: \(appName ?? "unknown")
            Detected in image: \(labels.isEmpty ? "nothing notable" : labels.joined(separator: ", "))
            Text in screenshot:
            \(text.isEmpty ? "(no text)" : text)
            """
        guard let reply = try? await session.respond(to: prompt).content else { return nil }

        var name: String?, category: String?
        for line in reply.split(whereSeparator: \.isNewline) {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.uppercased().hasPrefix("NAME:") { name = String(l.dropFirst(5)) }
            if l.uppercased().hasPrefix("CATEGORY:") { category = String(l.dropFirst(9)) }
        }
        guard let n = name?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return nil }
        let cat = categories.first { $0.caseInsensitiveCompare(category?.trimmingCharacters(in: .whitespaces) ?? "") == .orderedSame }
            ?? appName ?? "Other"
        return ScreenshotInfo(name: n, category: cat, usedAppleIntelligence: true)
    }
    #endif

    // MARK: Fallback

    /// Used when the on-device language model isn't available.
    static func heuristic(text: String, labels: [String], appName: String?) -> ScreenshotInfo {
        let candidates = text.split(whereSeparator: \.isNewline).map { String($0) }.filter { line in
            let letters = line.filter(\.isLetter).count
            return letters >= 6 && letters * 2 >= line.count
        }
        var base: String
        if let best = candidates.max(by: { $0.count < $1.count }) {
            base = best.split(separator: " ").prefix(6).joined(separator: " ")
        } else if let label = labels.first {
            base = label.capitalized
        } else {
            base = "Screenshot"
        }
        if let app = appName, !base.localizedCaseInsensitiveContains(app) { base = "\(app) - \(base)" }
        return ScreenshotInfo(name: base, category: appName ?? labels.first?.capitalized ?? "Other", usedAppleIntelligence: false)
    }
}
