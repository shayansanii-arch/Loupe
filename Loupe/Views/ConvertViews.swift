import SwiftUI
import Translation
import NaturalLanguage

enum ConvertTarget: Hashable { case word, excel }

/// Shows a recognized document laid out as text, with headings and tables.
struct BlocksView: View {
    let blocks: [DocBlock]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                switch b {
                case .heading(let t):
                    text(t).font(.title3.weight(.semibold))
                case .paragraph(let t):
                    text(t).font(.body)
                case .listItem(let t):
                    text("•  " + t).font(.body)
                case .table(let rows):
                    TableGrid(rows: rows)
                case .pageBreak:
                    HStack {
                        VStack { Divider() }
                        Text("Page \(blocks[...i].filter { $0 == .pageBreak }.count + 1)").font(.caption2).foregroundStyle(.tertiary)
                        VStack { Divider() }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func text(_ t: String) -> some View {
        let rtl = isRightToLeft(t)
        return Text(t)
            .multilineTextAlignment(rtl ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
    }
}

struct TableGrid: View {
    let rows: [[String]]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { ri, r in
                    GridRow {
                        ForEach(Array(r.enumerated()), id: \.offset) { _, c in
                            Text(c.isEmpty ? " " : c)
                                .font(.footnote.weight(ri == 0 ? .semibold : .regular))
                                .frame(minWidth: 60, maxWidth: 220, alignment: .leading)
                                .padding(6)
                                .border(Color(.separator), width: 0.5)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("tablePreview")
    }
}

// MARK: - Translate

/// Translates the scan's text on the device (Apple Translation). Languages are downloaded once by iOS.
struct TranslateView: View {
    let scan: SavedScan
    let store: ScanStore
    @State private var blocks: [DocBlock]?
    @State private var languages: [Locale.Language] = []
    @State private var target: Locale.Language?
    @State private var config: TranslationSession.Configuration?
    @State private var translated: [DocBlock]?
    @State private var working = false
    @State private var error: String?
    @State private var showOriginal = false
    @State private var file: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 4) {
                    Text("Translate to").font(.footnote).foregroundStyle(.secondary)
                    Menu {
                        Picker("Language", selection: $target) {
                            ForEach(languages, id: \.self) { l in Text(name(l)).tag(Optional(l)) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(target.map(name) ?? "Choose")
                                .font(.title3.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("targetLanguage")
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                Button {
                    guard let target else { return }
                    if let src = NLLanguageRecognizer.dominantLanguage(for: blocks?.plainText ?? ""),
                       Locale.Language(identifier: src.rawValue).languageCode == target.languageCode {
                        error = "The text is already in \(name(target)). Choose another language."
                        return
                    }
                    translated = nil
                    error = nil
                    working = true
                    if config?.target == target { config?.invalidate() } else { config = .init(source: nil, target: target) }
                } label: {
                    Text(working ? "Translating…" : "Translate")
                        .font(.headline).frame(maxWidth: .infinity).frame(height: 48)
                        .foregroundStyle(Color(.systemBackground))
                        .background(Color.primary, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(blocks == nil || target == nil || working)
                .accessibilityIdentifier("translateButton")

                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("translateError")
                }

                if let translated {
                    Picker("", selection: $showOriginal) {
                        Text("Translation").tag(false)
                        Text("Original").tag(true)
                    }
                    .pickerStyle(.segmented)
                    BlocksView(blocks: showOriginal ? (blocks ?? []) : translated)
                        .padding(20)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("translatedText")
                } else if let blocks {
                    Text("Original").font(.footnote).foregroundStyle(.secondary)
                    BlocksView(blocks: blocks)
                        .padding(20)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("originalText")
                } else {
                    ProgressView("Reading text…").frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Translate")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let translated {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { UIPasteboard.general.string = translated.plainText } label: { Label("Copy Text", systemImage: "doc.on.doc") }
                        ShareLink(item: translated.plainText) { Label("Share Text", systemImage: "text.alignleft") }
                        if let file { ShareLink(item: file) { Label("Export Word (.docx)", systemImage: "doc.richtext") } }
                    } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityIdentifier("translateShare")
                }
            }
        }
        .translationTask(config) { session in
            await run(session)
        }
        .task {
            async let b = store.blocks(scan)
            let langs = await LanguageAvailability().supportedLanguages
            let sorted = langs.sorted { Self.name($0) < Self.name($1) }
            languages = sorted
            let loaded = await b
            if target == nil {
                // The phone's language, unless the scan is already in it; then English, then Persian.
                let source = NLLanguageRecognizer.dominantLanguage(for: loaded.plainText).map { Locale.Language(identifier: $0.rawValue) }
                let candidates = [Locale.current.language, Locale.Language(identifier: "en"), Locale.Language(identifier: "fa")]
                let pick = candidates.first { c in
                    c.languageCode != source?.languageCode && sorted.contains { $0.languageCode == c.languageCode }
                }
                target = pick.flatMap { p in sorted.first { $0.languageCode == p.languageCode } } ?? sorted.first
            }
            blocks = loaded
        }
    }

    static func name(_ l: Locale.Language) -> String {
        Locale.current.localizedString(forIdentifier: l.minimalIdentifier) ?? l.minimalIdentifier
    }

    /// Short name: just the language, with the region only when two entries share a language.
    func name(_ l: Locale.Language) -> String {
        let code = l.languageCode?.identifier ?? l.minimalIdentifier
        let lang = Locale.current.localizedString(forLanguageCode: code) ?? Self.name(l)
        let same = languages.filter { $0.languageCode == l.languageCode }.count
        guard same > 1, let region = l.region, let r = Locale.current.localizedString(forRegionCode: region.identifier) else { return lang }
        return "\(lang) (\(r))"
    }

    private func run(_ session: TranslationSession) async {
        guard let blocks else { working = false; return }
        // Every piece of text, with an id so the answers can be put back in place.
        var requests = [TranslationSession.Request]()
        for (i, b) in blocks.enumerated() {
            switch b {
            case .heading(let t), .paragraph(let t), .listItem(let t):
                requests.append(.init(sourceText: t, clientIdentifier: "\(i)"))
            case .table(let rows):
                for (r, row) in rows.enumerated() {
                    for (c, cell) in row.enumerated() where !cell.isEmpty {
                        requests.append(.init(sourceText: cell, clientIdentifier: "\(i).\(r).\(c)"))
                    }
                }
            case .pageBreak: break
            }
        }
        do {
            let responses = try await session.translations(from: requests)
            var map = [String: String]()
            for r in responses { if let id = r.clientIdentifier { map[id] = r.targetText } }
            var out = blocks
            for (i, b) in blocks.enumerated() {
                switch b {
                case .heading(let t): out[i] = .heading(map["\(i)"] ?? t)
                case .paragraph(let t): out[i] = .paragraph(map["\(i)"] ?? t)
                case .listItem(let t): out[i] = .listItem(map["\(i)"] ?? t)
                case .table(let rows):
                    out[i] = .table(rows.enumerated().map { r, row in
                        row.enumerated().map { c, cell in map["\(i).\(r).\(c)"] ?? cell }
                    })
                case .pageBreak: break
                }
            }
            translated = out
            let title = scan.title + " (" + (target.map { name($0) } ?? "") + ")"
            file = ScanStore.exportFile(DocxWriter.make(out, title: title), name: title, ext: "docx")
        } catch {
            self.error = "Could not translate: \(error.localizedDescription)"
        }
        working = false
    }
}
