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
        let supported = Set(supportedLanguages())
        let langs = preferred.filter { supported.contains($0) }
        var pages = [String]()
        for img in images {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.automaticallyDetectsLanguage = true
            if !langs.isEmpty { req.recognitionLanguages = langs }
            try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
            let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            pages.append(lines.joined(separator: "\n"))
        }
        return pages.enumerated().map { pages.count > 1 ? "— Page \($0.offset + 1) —\n\($0.element)" : $0.element }
            .joined(separator: "\n\n")
    }
}
