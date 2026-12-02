import SwiftUI
import AppKit

/// "The Bar" — see BRAND.md. Everything else in the app uses system colours.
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
