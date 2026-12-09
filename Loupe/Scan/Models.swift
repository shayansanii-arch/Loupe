import SwiftUI
import CoreImage

// MARK: - Paper

struct PaperSpec: Hashable, Codable, Identifiable {
    var name: String
    var widthMM: Double      // 0 = auto (take the detected shape)
    var heightMM: Double
    var id: String { "\(name)-\(widthMM)x\(heightMM)" }

    var isAuto: Bool { widthMM <= 0 || heightMM <= 0 }

    static let auto = PaperSpec(name: "Auto", widthMM: 0, heightMM: 0)
    static let a4 = PaperSpec(name: "A4", widthMM: 210, heightMM: 297)
    static let idCard = PaperSpec(name: "ID card", widthMM: 85.6, heightMM: 53.98)
    static let presets: [PaperSpec] = [
        .auto, .a4,
        PaperSpec(name: "Letter", widthMM: 215.9, heightMM: 279.4),
        PaperSpec(name: "Legal", widthMM: 215.9, heightMM: 355.6),
        PaperSpec(name: "A5", widthMM: 148, heightMM: 210),
        PaperSpec(name: "A3", widthMM: 297, heightMM: 420),
        PaperSpec(name: "B5", widthMM: 176, heightMM: 250),
        PaperSpec(name: "Receipt", widthMM: 80, heightMM: 200),
        PaperSpec(name: "Business card", widthMM: 85, heightMM: 55),
        .idCard,
        PaperSpec(name: "Photo 4×6", widthMM: 101.6, heightMM: 152.4),
    ]

    var label: String { isAuto ? "Auto (as detected)" : "\(name) · \(fmt(widthMM))×\(fmt(heightMM)) mm" }
    private func fmt(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v) }

    /// Page size in inches. For Auto, `aspect` (h/w) comes from the detected outline and A4 width is assumed.
    func inches(aspect: Double) -> CGSize {
        if isAuto { return CGSize(width: 8.27, height: 8.27 * aspect) }
        return CGSize(width: widthMM / 25.4, height: heightMM / 25.4)
    }
}

// MARK: - Categories

enum ScanCategory: String, CaseIterable, Codable, Identifiable {
    case document = "Documents", receipt = "Receipts", idCard = "ID Cards", note = "Notes",
         book = "Books", certificate = "Certificates", photo = "Photos", other = "Other"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .document: return "doc.text.fill"
        case .receipt: return "receipt.fill"
        case .idCard: return "person.text.rectangle.fill"
        case .note: return "note.text"
        case .book: return "book.fill"
        case .certificate: return "rosette"
        case .photo: return "photo.fill"
        case .other: return "folder.fill"
        }
    }
}

// MARK: - Filters

enum ScanFilter: String, CaseIterable, Identifiable {
    case original = "Original", enhance = "Enhance", magic = "Magic Color", noShadow = "No Shadow",
         lighten = "Lighten", grayscale = "Grayscale", bw = "B&W"
    var id: String { rawValue }

    func apply(_ img: CIImage) -> CIImage {
        let e = img.extent
        switch self {
        case .original:
            return img
        case .enhance:
            // Color restoration: neutralize the paper tint (paper -> white), then auto levels and a little punch.
            var out = Self.whiteBalanced(img)
            for f in out.autoAdjustmentFilters(options: [.redEye: false, .enhance: true, .level: false, .crop: false]) {
                f.setValue(out, forKey: kCIInputImageKey)
                if let o = f.outputImage { out = o }
            }
            return out.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.35])
                .applyingFilter("CIColorControls", parameters: ["inputContrast": 1.08])
                .cropped(to: e)
        case .magic:
            return Self.flattenBackground(img)
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.6])
                .applyingFilter("CIColorControls", parameters: ["inputContrast": 1.15, "inputSaturation": 1.15])
                .cropped(to: e)
        case .noShadow:
            return Self.flattenBackground(img).cropped(to: e)
        case .lighten:
            return img.applyingFilter("CIExposureAdjust", parameters: ["inputEV": 0.5])
                .applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": 0.6])
                .cropped(to: e)
        case .grayscale:
            return img.applyingFilter("CIPhotoEffectMono").cropped(to: e)
        case .bw:
            return Self.flattenBackground(img)
                .applyingFilter("CIPhotoEffectMono")
                .applyingFilter("CIColorControls", parameters: ["inputContrast": 2.2, "inputBrightness": 0.12])
                .cropped(to: e)
        }
    }

    /// Scales the channels so the paper color (bright background) becomes neutral white.
    static func whiteBalanced(_ img: CIImage) -> CIImage {
        let e = img.extent
        let paper = img.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": 6])
            .applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: e)])
        var px = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(paper, toBitmap: &px, rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let r = max(40, Double(px[0])), g = max(40, Double(px[1])), b = max(40, Double(px[2]))
        let m = max(r, g, b)
        return img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: m / r * 1.02, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: m / g * 1.02, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: m / b * 1.02, w: 0),
        ]).cropped(to: e)
    }

    /// Divides by a heavily blurred copy: removes shadows and uneven light, paper becomes white.
    static func flattenBackground(_ img: CIImage) -> CIImage {
        let e = img.extent
        let sigma = max(e.width, e.height) / 40
        let bg = img.clampedToExtent()
            .applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": sigma / 4])
            .applyingGaussianBlur(sigma: sigma)
            .cropped(to: e)
        return img.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: img, "inputImage": bg])
            .cropped(to: e)
    }
}

// MARK: - Capture

enum CameraPurpose: Hashable { case page, idFront, idBack }

enum ScanKind: String { case scan, idCard }

/// The modes in the camera's tool strip, like Photo / Video / Portrait in the Camera app.
enum CameraMode: String, CaseIterable, Identifiable {
    case idPhoto = "ID Photo", idCard = "ID Card", scan = "Scan", word = "To Word", excel = "To Excel",
         text = "Text", translate = "Translate"
    var id: String { rawValue }
    /// The tool that opens on the new scan once it is saved.
    var tool: ScanTool? {
        switch self {
        case .word: return .word
        case .excel: return .excel
        case .text: return .text
        case .translate: return .translate
        default: return nil
        }
    }
    var hint: String {
        switch self {
        case .word: return "Then it opens as an editable Word page"
        case .excel: return "Tables become an editable sheet"
        case .text: return "Then the text is ready to copy"
        case .translate: return "Then it is translated on this iPhone"
        default: return ""
        }
    }
}

enum Handoff: Equatable {
    case idPhoto
    case pick(ScanTool)
    case open(ScanTool, UUID)
}

enum FlashMode: String, CaseIterable, Identifiable {
    case off = "Off", on = "On", flash = "Flash"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .off: return "bolt.slash.fill"
        case .on: return "flashlight.on.fill"
        case .flash: return "bolt.fill"
        }
    }
    var detail: String {
        switch self {
        case .off: return "No light"
        case .on: return "Light stays on"
        case .flash: return "Flash when the photo is taken"
        }
    }
}

enum EdgeMode: String, CaseIterable, Identifiable {
    case auto = "Auto", manual = "Manual"
    var id: String { rawValue }
    var detail: String {
        self == .auto ? "Find the page edges automatically" : "Take the whole photo, then set the corners yourself"
    }
}

/// Where the corner editor writes to.
enum CornerTarget: Hashable { case new(CameraPurpose), page(UUID) }

enum FlowStep: Hashable { case camera(CameraPurpose), corners(CornerTarget), review }

/// One photo with its (editable) page corners.
struct Capture {
    var photo: CIImage
    var preview: CGImage
    var size: CGSize
    var quad: [CGPoint]
    var detected: [CGPoint]?
    var full: [CGPoint] {
        [CGPoint(x: 0, y: 0), CGPoint(x: size.width, y: 0), CGPoint(x: size.width, y: size.height), CGPoint(x: 0, y: size.height)]
    }
    /// Starting outline for manual mode: whole photo, slightly inset so the handles are easy to grab.
    var inset: [CGPoint] {
        let dx = size.width * 0.06, dy = size.height * 0.06
        return [CGPoint(x: dx, y: dy), CGPoint(x: size.width - dx, y: dy),
                CGPoint(x: size.width - dx, y: size.height - dy), CGPoint(x: dx, y: size.height - dy)]
    }
}

/// A page of the document being made.
struct ScanPage: Identifiable {
    let id = UUID()
    var capture: Capture?          // nil for pages that cannot be re-cropped (ID card sheet)
    var flat: CGImage              // flattened page, no filter
    var filter: ScanFilter = .enhance
    var turns = 0                  // quarter turns counter-clockwise
}
