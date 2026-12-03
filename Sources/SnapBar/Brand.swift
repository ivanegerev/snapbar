import SwiftUI
import AppKit

/// "Chisel" — see BRAND.md. Everything else in the app uses system colours.
enum Brand {
    /// Live recording only: the menu bar while recording, and Stop Recording.
    static let recording = Color(nsColor: .systemRed)
    static let nsRecording = NSColor.systemRed
    /// Found text: search hits and private info.
    static let found = Color(nsColor: .findHighlightColor)
    static let nsFound = NSColor.findHighlightColor
    /// Redaction bars only.
    static let bar = Color.black
    static let nsBar = NSColor.black
}

/// The brand's one shape: a found box with its left end cut like a chisel-tip marker.
/// `slant` 1 is the found swipe, 0 is the square-ended bar; Redact animates between them.
struct Chisel: Shape {
    var slant: CGFloat

    var animatableData: CGFloat {
        get { slant }
        set { slant = newValue }
    }

    func path(in r: CGRect) -> Path {
        // Half the height (about 63°), never more than half the width so tiny boxes stay boxes.
        let s = min(r.height / 2, r.width / 2) * max(0, min(1, slant))
        var p = Path()
        p.move(to: CGPoint(x: r.minX + s, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}
