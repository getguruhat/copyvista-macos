import AppKit
import Vision

/// Blacks out sensitive text in a screenshot before it is saved or indexed, so published docs don't
/// leak emails, keys or card numbers. It reads the image with Vision (on-device), finds matches, paints
/// solid boxes over them (not a blur, which can be undone), then reads the result again to confirm the
/// matches are gone.
enum Redactor {
    enum Kind: String, CaseIterable { case email, secrets, cards, phone }

    static let defaultKinds: Set<Kind> = [.email, .secrets, .cards]

    struct Outcome {
        var image: CGImage
        /// How many boxes were painted, by kind ("text" for strings the caller asked for).
        var counts: [String: Int]
        /// Matches still readable after painting. Should be 0.
        var remaining: Int
        var total: Int { counts.values.reduce(0, +) }
    }

    /// `true` = email, secrets and cards. A list picks kinds by name; "all" adds phone numbers.
    static func kinds(from value: Any?) -> Set<Kind> {
        if let text = value as? String { return kinds(from: [text]) }
        if let flag = value as? Bool { return flag ? defaultKinds : [] }
        guard let list = value as? [Any] else { return [] }
        var out = Set<Kind>()
        for item in list.compactMap({ $0 as? String }) {
            let t = item.lowercased().trimmingCharacters(in: .whitespaces)
            switch t {
            case "all": return Set(Kind.allCases)
            case "true", "default": out.formUnion(defaultKinds)
            case "secret", "key", "keys", "token", "tokens": out.insert(.secrets)
            case "card": out.insert(.cards)
            default: if let k = Kind(rawValue: t) { out.insert(k) }
            }
        }
        return out
    }

    static func redact(_ image: CGImage, kinds: Set<Kind>, literals: [String] = []) -> Outcome {
        let extra = literals.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 3 }
        guard !kinds.isEmpty || !extra.isEmpty else { return Outcome(image: image, counts: [:], remaining: 0) }

        let found = scan(image, kinds: kinds, literals: extra)
        guard !found.isEmpty,
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return Outcome(image: image, counts: [:], remaining: 0) }

        let w = CGFloat(image.width), h = CGFloat(image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1))
        var counts: [String: Int] = [:]
        for hit in found {
            // Vision's boxes are normalised with the origin at the bottom left, like this context.
            let box = CGRect(x: hit.box.minX * w, y: hit.box.minY * h, width: hit.box.width * w, height: hit.box.height * h)
                .insetBy(dx: -max(4, h * 0.003), dy: -max(3, h * 0.002))
            ctx.fill(box)
            counts[hit.kind, default: 0] += 1
        }
        guard let painted = ctx.makeImage() else { return Outcome(image: image, counts: [:], remaining: 0) }
        return Outcome(image: painted, counts: counts, remaining: scan(painted, kinds: kinds, literals: extra).count)
    }

    // MARK: Finding matches

    private struct Hit { var box: CGRect; var kind: String }

    private static func scan(_ image: CGImage, kinds: Set<Kind>, literals: [String]) -> [Hit] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Correction would "fix" keys and addresses into words, so it stays off.
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

        let literalREs = literals.compactMap { try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: $0), options: [.caseInsensitive]) }
        var hits: [Hit] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            for match in matches(in: candidate.string, kinds: kinds, literals: literalREs) {
                let box = (try? candidate.boundingBox(for: match.range))?.boundingBox ?? observation.boundingBox
                hits.append(Hit(box: box, kind: match.kind))
            }
        }
        return hits
    }

    /// Every sensitive range in one line of text, longest first, never overlapping.
    static func matches(in text: String, kinds: Set<Kind>, literals: [NSRegularExpression] = []) -> [(range: Range<String.Index>, kind: String)] {
        var found: [(Range<String.Index>, String)] = []
        let whole = NSRange(text.startIndex..., in: text)
        func collect(_ re: NSRegularExpression, _ kind: String, accept: (String) -> Bool = { _ in true }) {
            for m in re.matches(in: text, range: whole) {
                guard let r = Range(m.range, in: text), accept(String(text[r])) else { continue }
                found.append((r, kind))
            }
        }
        if kinds.contains(.email) { collect(emailRE, "email") }
        if kinds.contains(.secrets) {
            secretREs.forEach { collect($0, "secrets") }
            collect(genericTokenRE, "secrets") { token in
                token.contains { $0.isLetter } && token.contains { $0.isNumber }
            }
        }
        if kinds.contains(.cards) {
            collect(cardRE, "cards") { s in
                let digits = s.filter(\.isNumber)
                return (13...19).contains(digits.count) && luhn(digits)
            }
        }
        if kinds.contains(.phone) {
            collect(phoneRE, "phone") { (10...15).contains($0.filter(\.isNumber).count) }
        }
        literals.forEach { collect($0, "text") }

        found.sort { a, b in
            a.0.lowerBound != b.0.lowerBound ? a.0.lowerBound < b.0.lowerBound
                : text.distance(from: a.0.lowerBound, to: a.0.upperBound) > text.distance(from: b.0.lowerBound, to: b.0.upperBound)
        }
        var kept: [(range: Range<String.Index>, kind: String)] = []
        for item in found {
            if let last = kept.last, item.0.lowerBound < last.range.upperBound { continue }
            kept.append((item.0, item.1))
        }
        return kept
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (i, ch) in digits.reversed().enumerated() {
            guard var d = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }

    private static let emailRE = try! NSRegularExpression(pattern: #"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#, options: [.caseInsensitive])
    private static let cardRE = try! NSRegularExpression(pattern: #"(?<!\d)(?:\d[ \-]?){12,18}\d(?!\d)"#)
    private static let phoneRE = try! NSRegularExpression(pattern: #"(?<!\d)\+?\d[\d ().\-]{8,}\d(?!\d)"#)
    private static let genericTokenRE = try! NSRegularExpression(pattern: #"[A-Za-z0-9_\-]{32,}"#)
    private static let secretREs: [NSRegularExpression] = [
        #"sk-[A-Za-z0-9_\-]{16,}"#,
        #"gh[pousr]_[A-Za-z0-9]{20,}"#,
        #"github_pat_[A-Za-z0-9_]{20,}"#,
        #"AKIA[0-9A-Z]{16}"#,
        #"xox[abprs]-[A-Za-z0-9\-]{10,}"#,
        #"AIza[0-9A-Za-z_\-]{30,}"#,
        #"eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{4,}"#,
        #"(?i)bearer\s+[A-Za-z0-9._~+/=\-]{16,}"#,
        #"(?i)(?:api[_-]?key|secret|token|password|passwd)\s*[:=]\s*\S{6,}"#,
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
    ].map { try! NSRegularExpression(pattern: $0) }
}
