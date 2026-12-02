import AppKit
import Vision

/// "Copy Text from Screen": select an area, Vision reads it, and the result goes on
/// the clipboard. A QR code or barcode wins over text; links are never opened on
/// their own. The capture goes to a temp file and is deleted immediately.
enum OCRManager {
    static func captureAndCopyText() {
        guard ScreenPermission.granted else {
            PermissionWindowController.shared.show()
            return
        }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapbar-ocr-\(UUID().uuidString).png")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-i", "-x", "-t", "png", tmp.path]
        proc.terminationHandler = { _ in
            DispatchQueue.main.async {
                // Restoring mid-recording would put the thumbnails into the video.
                if !AppServices.shared.capture.isRecording { ThumbnailPanel.restoreAfterCapture() }
                recognize(tmp)
            }
        }
        ThumbnailPanel.hideAllForCapture()
        Toast.hide()
        do { try proc.run() } catch { if !AppServices.shared.capture.isRecording { ThumbnailPanel.restoreAfterCapture() } }
    }

    private static func recognize(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path),
              let image = NSImage(contentsOf: url),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return }
        try? FileManager.default.removeItem(at: url)

        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = true
        // Default is English-only; CJK otherwise comes back empty.
        textRequest.automaticallyDetectsLanguage = true
        let codeRequest = VNDetectBarcodesRequest()

        DispatchQueue.global(qos: .userInitiated).async {
            try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([textRequest, codeRequest])
            let payload = codeRequest.results?.compactMap(\.payloadStringValue).first
            let lines = textRequest.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
            DispatchQueue.main.async {
                if let payload {
                    copy(payload)
                    if let link = URL(string: payload),
                       let scheme = link.scheme?.lowercased(),
                       ["http", "https"].contains(scheme) {
                        Toast.show("Link copied", symbol: "qrcode", action: Toast.Action(title: "Open") {
                            NSWorkspace.shared.open(link)
                        })
                    } else {
                        Toast.show("Code contents copied", symbol: "qrcode")
                    }
                } else if !lines.isEmpty {
                    let text = lines.joined(separator: "\n")
                    copy(text)
                    Toast.show("Copied \(text.count) characters", symbol: "text.viewfinder")
                } else {
                    Toast.show("No text or code found in the selection", symbol: "eye.slash", style: .warning)
                }
            }
        }
    }

    private static func copy(_ string: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
    }
}
