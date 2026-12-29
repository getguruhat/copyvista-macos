import AppKit
import ImageIO

/// What CopyVista remembers about a saved screenshot, so AI tools can search it by content.
struct IndexEntry: Codable, Equatable {
    var id: String
    var path: String
    var name: String
    var category: String
    var app: String?
    var date: Date
    var width: Int
    var height: Int
    var text: String
    var labels: [String]
}

/// A JSON index of saved screenshots in `~/Library/Application Support/CopyVista/index.json`.
/// The app adds to it on every save; `CopyVista --mcp` reads it (and catches up on screenshots
/// that were never indexed) without the app having to be running.
enum ScreenshotIndex {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CopyVista", isDirectory: true)
    }
    static var fileURL: URL { folder.appendingPathComponent("index.json") }

    static func load() -> [IndexEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([IndexEntry].self, from: data)) ?? []
    }

    static func save(_ entries: [IndexEntry]) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(entries) { try? data.write(to: fileURL, options: .atomic) }
    }

    static func newID() -> String { String(UUID().uuidString.lowercased().prefix(8)) }

    /// Records a screenshot the app just saved.
    @discardableResult
    static func add(url: URL, name: String, category: String?, app: String?, size: CGSize, reading: Reading) -> IndexEntry {
        var entries = load()
        entries.removeAll { $0.path == url.path }
        let entry = IndexEntry(id: newID(), path: url.path, name: name, category: category ?? "", app: app, date: Date(),
                               width: Int(size.width), height: Int(size.height), text: reading.text, labels: reading.labels)
        entries.append(entry)
        save(entries)
        return entry
    }

    /// Drops entries whose files are gone and reads screenshots in the save folder that were never
    /// indexed (older ones, or ones you added by hand). At most `limit` new files per call.
    static func sync(saveFolder: URL, limit: Int = 25) -> [IndexEntry] {
        var entries = load()
        var changed = false
        let before = entries.count
        entries.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
        if entries.count != before { changed = true }

        let known = Set(entries.map(\.path))
        var added = 0
        if let walker = FileManager.default.enumerator(at: saveFolder, includingPropertiesForKeys: [.creationDateKey, .isRegularFileKey],
                                                       options: [.skipsHiddenFiles]) {
            for case let url as URL in walker where url.pathExtension.lowercased() == "png" && !known.contains(url.path) {
                guard added < limit else { break }
                guard let image = loadImage(url) else { continue }
                let (text, labels) = AINamer.vision(image)
                let reading = Reading(text: text, labels: labels)
                let parent = url.deletingLastPathComponent()
                let category = parent.standardizedFileURL == saveFolder.standardizedFileURL ? "" : parent.lastPathComponent
                let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
                entries.append(IndexEntry(id: newID(), path: url.path, name: url.deletingPathExtension().lastPathComponent,
                                          category: category, app: nil, date: created, width: image.width, height: image.height,
                                          text: reading.text, labels: reading.labels))
                added += 1
                changed = true
            }
        }
        if changed { save(entries) }
        return entries
    }

    static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: Search

    struct Hit {
        var entry: IndexEntry
        var score: Int
        var snippet: String?
    }

    /// Every word of `query` must appear somewhere in the name, folder, app, objects or text.
    /// An empty query returns the newest screenshots.
    static func search(_ entries: [IndexEntry], query: String, app: String?, category: String?, days: Int?, limit: Int) -> [Hit] {
        let words = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let cutoff = days.map { Date().addingTimeInterval(-Double($0) * 86_400) }
        var hits: [Hit] = []
        for e in entries {
            if let app, e.app?.localizedCaseInsensitiveContains(app) != true { continue }
            if let category, !e.category.localizedCaseInsensitiveContains(category) { continue }
            if let cutoff, e.date < cutoff { continue }
            var score = 0
            var matched = true
            let name = e.name.lowercased(), meta = "\(e.category) \(e.app ?? "") \(e.labels.joined(separator: " "))".lowercased(), text = e.text.lowercased()
            for w in words {
                var s = 0
                if name.contains(w) { s += 5 }
                if meta.contains(w) { s += 3 }
                if text.contains(w) { s += 1 }
                if s == 0 { matched = false; break }
                score += s
            }
            guard matched else { continue }
            hits.append(Hit(entry: e, score: score, snippet: snippet(in: e.text, words: words)))
        }
        hits.sort { $0.score != $1.score ? $0.score > $1.score : $0.entry.date > $1.entry.date }
        return Array(hits.prefix(limit))
    }

    private static func snippet(in text: String, words: [String]) -> String? {
        guard let first = words.first, let range = text.range(of: first, options: .caseInsensitive) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
        return text[start..<end].replacingOccurrences(of: "\n", with: " ")
    }

    /// Transparent areas become white, so an AI tool doesn't see them as black.
    static func flattenedOnWhite(_ image: CGImage) -> CGImage {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }

    // MARK: Image for an AI tool

    /// PNG (or JPEG if the PNG is large) no bigger than `maxSide` pixels, as base64.
    static func encodedImage(_ url: URL, maxSide: Int = 1568) -> (base64: String, mime: String)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
                kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: flattenedOnWhite(image))
        if let png = rep.representation(using: .png, properties: [:]), png.count < 1_500_000 {
            return (png.base64EncodedString(), "image/png")
        }
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return nil }
        return (jpeg.base64EncodedString(), "image/jpeg")
    }
}

/// How the MCP process and the running app hand a "please take a screenshot" request to each other:
/// a small JSON file per request in `requests/`, plus a distributed notification to wake the app.
enum CaptureRequest {
    static let notification = Notification.Name("com.guruhat.CopyVista.captureRequest")
    static var folder: URL { ScreenshotIndex.folder.appendingPathComponent("requests", isDirectory: true) }
    static func requestURL(_ id: String) -> URL { folder.appendingPathComponent("\(id).request.json") }
    static func responseURL(_ id: String) -> URL { folder.appendingPathComponent("\(id).response.json") }

    static func write(_ object: [String: Any], to url: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: object) { try? data.write(to: url, options: .atomic) }
    }

    static func read(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
