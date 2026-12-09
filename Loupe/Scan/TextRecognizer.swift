import Foundation
import Vision
import CoreGraphics

/// On-device text recognition (Apple Vision). Uses every language the system offers from a
/// preferred list (Persian/Arabic first when available), and lets Vision detect the language.
enum TextRecognizer {
    static let preferred = ["fa-IR", "ar-SA", "en-US", "de-DE", "fr-FR", "es-ES", "it-IT", "pt-BR", "tr-TR",
                            "ru-RU", "uk-UA", "zh-Hans", "zh-Hant", "ja-JP", "ko-KR", "vi-VT", "th-TH"]

    static func supportedLanguages() -> [String] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        return (try? req.supportedRecognitionLanguages()) ?? []
    }

    static func recognize(_ images: [CGImage]) -> String {
        join(images.map { lines(in: $0).map(\.text).joined(separator: "\n") })
    }

    /// Page texts joined, with page headings when there is more than one page.
    static func join(_ pages: [String]) -> String {
        pages.enumerated().map { pages.count > 1 ? "— Page \($0.offset + 1) —\n\($0.element)" : $0.element }
            .joined(separator: "\n\n")
    }

    /// Text lines with their boxes (normalized, origin bottom-left, as Vision gives them).
    static func lines(in img: CGImage) -> [OCRLine] {
        let supported = Set(supportedLanguages())
        let langs = preferred.filter { supported.contains($0) }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        if !langs.isEmpty { req.recognitionLanguages = langs }
        try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
        return (req.results ?? []).compactMap { o in
            guard let t = o.topCandidates(1).first?.string, !t.isEmpty else { return nil }
            let b = o.boundingBox
            return OCRLine(text: t, x: b.minX, y: b.minY, w: b.width, h: b.height)
        }
    }
}

struct OCRLine: Codable, Hashable, Sendable {
    var text: String
    var x: Double, y: Double, w: Double, h: Double
}
