import AppKit
import SwiftUI

/// Small HUD notification shown top-center of the screen ("Copied 214 characters").
enum Toast {
    private static var panel: NSPanel?
    private static var timer: Timer?
    private static var duration: TimeInterval = 2.2

    enum Style { case info, warning }

    struct Action {
        let title: String
        let handler: () -> Void
    }

    static func show(_ message: String, symbol: String = "checkmark.circle.fill", style: Style = .info, action: Action? = nil) {
        hide()
        duration = action != nil ? 6 : style == .warning ? 4 : 2.2

        func root(_ radius: CGFloat) -> ToastView {
            ToastView(message: message, symbol: symbol, style: style, action: action, cornerRadius: radius,
                      onAction: { action?.handler(); fadeOut() }, onHover: hover)
        }
        let view = NSHostingView(rootView: root(0))
        var size = view.fittingSize
        // fittingSize proposes no width, so a long message reports one overlong line; measure it at 420pt to wrap.
        if size.width > 420 {
            size = NSHostingController(rootView: root(0)).sizeThatFits(in: NSSize(width: 420, height: 400))
        }
        // A capsule while the message fits on one line; a rounded rectangle once it wraps.
        let radius = size.height > 40 ? 10 : size.height / 2
        view.rootView = root(radius)
        view.frame.size = size

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = NSRect(
            x: visible.midX - size.width / 2,
            y: visible.maxY - size.height - 24,
            width: size.width,
            height: size.height
        )

        let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = FloatingMaterial.wrap(view, material: .hudWindow, cornerRadius: radius)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            p.animator().alphaValue = 1
        }
        panel = p
        schedule()
    }

    /// Removes the toast at once, no fade, so a capture starting now can't catch it.
    static func hide() {
        timer?.invalidate()
        panel?.close()
        panel = nil
    }

    private static func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { _ in fadeOut() }
    }

    /// Hover pauses the toast; leaving it starts the full duration again.
    private static func hover(_ inside: Bool) {
        guard panel != nil else { return }
        if inside { timer?.invalidate() } else { schedule() }
    }

    private static func fadeOut() {
        timer?.invalidate()
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            p.animator().alphaValue = 0
        }, completionHandler: {
            p.close()
        })
    }
}

/// System material behind a floating panel's content: Liquid Glass on macOS 26,
/// a visual effect view before that. Both handle Reduce Transparency themselves.
enum FloatingMaterial {
    static func wrap(_ content: NSView, material: NSVisualEffectView.Material, cornerRadius: CGFloat) -> NSView {
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: content.frame)
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            return glass
        }
        let effect = NSVisualEffectView(frame: content.frame)
        effect.material = material
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = mask(cornerRadius)
        content.frame = effect.bounds
        content.autoresizingMask = [.width, .height]
        effect.addSubview(content)
        return effect
    }

    private static func mask(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

private struct ToastView: View {
    let message: String
    let symbol: String
    let style: Toast.Style
    let action: Toast.Action?
    let cornerRadius: CGFloat
    let onAction: () -> Void
    let onHover: (Bool) -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 8) {
            if style == .warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(nsColor: .systemOrange))
            } else {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
            }
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(action.title, action: onAction)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 420)
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            }
        }
        .onHover(perform: onHover)
    }
}
