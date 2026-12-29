import Foundation

/// Everything that can appear on the capture toolbar, so Settings can show a checkmark for each.
enum ToolbarItem: String, CaseIterable, Identifiable {
    case pointer, rectangle, ellipse, arrow, line, pen, marker, magnifier, pixelate, text, color, aspect
    case undo, cutOut, copy, save, close

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pointer: return "Pointer"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .pen: return "Pen"
        case .marker: return "Marker"
        case .magnifier: return "Magnifier"
        case .pixelate: return "Pixelate"
        case .text: return "Text"
        case .color: return "Colours"
        case .aspect: return "Aspect ratio"
        case .undo: return "Undo"
        case .cutOut: return "Cut out"
        case .copy: return "Copy"
        case .save: return "Save"
        case .close: return "Close"
        }
    }

    var symbol: String {
        switch self {
        case .pointer: return Tool.move.symbol
        case .rectangle: return Tool.rect.symbol
        case .ellipse: return Tool.ellipse.symbol
        case .arrow: return Tool.arrow.symbol
        case .line: return Tool.line.symbol
        case .pen: return Tool.pen.symbol
        case .marker: return Tool.marker.symbol
        case .magnifier: return Tool.magnifier.symbol
        case .pixelate: return Tool.pixelate.symbol
        case .text: return Tool.text.symbol
        case .color: return "paintpalette"
        case .aspect: return "aspectratio"
        case .undo: return "arrow.uturn.backward"
        case .cutOut: return "wand.and.stars"
        case .copy: return "doc.on.doc"
        case .save: return "square.and.arrow.down"
        case .close: return "xmark"
        }
    }

    /// The pointer is how you go back to moving the selection, so it always stays.
    var isRequired: Bool { self == .pointer }

    static let tools: [ToolbarItem] = [.pointer, .rectangle, .ellipse, .arrow, .line, .pen, .marker, .magnifier, .pixelate, .text, .color, .aspect]
    static let actions: [ToolbarItem] = [.undo, .cutOut, .copy, .save, .close]
}

/// Selection shapes for social posts. `custom` is the normal free-form selection.
enum AspectRatio: Int, CaseIterable {
    case custom, square, portrait45, portrait34, story, landscape

    var title: String {
        switch self {
        case .custom: return "Custom"
        case .square: return "1:1"
        case .portrait45: return "4:5"
        case .portrait34: return "3:4"
        case .story: return "9:16"
        case .landscape: return "16:9"
        }
    }

    /// Width divided by height, or nil for a free selection.
    var ratio: CGFloat? {
        switch self {
        case .custom: return nil
        case .square: return 1
        case .portrait45: return 4.0 / 5
        case .portrait34: return 3.0 / 4
        case .story: return 9.0 / 16
        case .landscape: return 16.0 / 9
        }
    }
}

extension Tool {
    var toolbarItem: ToolbarItem {
        switch self {
        case .move: return .pointer
        case .rect: return .rectangle
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .line: return .line
        case .pen: return .pen
        case .marker: return .marker
        case .magnifier: return .magnifier
        case .pixelate: return .pixelate
        case .text: return .text
        }
    }
}
