import SwiftUI

/// Round icon button for dark camera screens. The whole 44 pt circle is tappable.
struct RoundButton: View {
    let icon: String
    let label: String
    let id: String
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundIcon(icon: icon, size: size)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

struct RoundIcon: View {
    let icon: String
    var size: CGFloat = 44
    var active = false
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.38, weight: .semibold))
            .foregroundStyle(active ? Color.yellow : .white)
            .frame(width: size, height: size)
            .background(Circle().fill(.black.opacity(0.45)))
            .overlay(Circle().stroke(.white.opacity(0.12), lineWidth: 0.5))
            .contentShape(Circle())
    }
}

/// Text button with an icon above, used in bottom tool rows.
struct ToolbarItemButton: View {
    let icon: String
    let title: String
    let id: String
    var tint: Color = .primary
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 19, weight: .regular))
                    .frame(height: 22)
                Text(title).font(.caption2)
            }
            .foregroundStyle(tint.opacity(enabled ? 1 : 0.35))
            .frame(minWidth: 56, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct Toast: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .accessibilityIdentifier("toast")
    }
}

/// Short help for the camera ("?"): what each control does, with a small looping illustration.
struct HelpSheet: View {
    let kind: ScanKind
    @Environment(\.dismiss) private var dismiss
    @State private var phase = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Spacer()
                        ZStack {
                            RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground))
                                .frame(width: 150, height: 110)
                            RoundedRectangle(cornerRadius: 2).fill(.white)
                                .frame(width: 62, height: 84)
                                .shadow(color: .black.opacity(0.15), radius: 2)
                                .rotationEffect(.degrees(phase ? -4 : 4))
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(Color.accentColor, lineWidth: 2)
                                .frame(width: phase ? 66 : 96, height: phase ? 88 : 104)
                                .rotationEffect(.degrees(phase ? -4 : 0))
                                .opacity(phase ? 1 : 0.3)
                        }
                        .onAppear {
                            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { phase = true }
                        }
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                Section(kind == .idCard ? "ID card" : "Taking a page") {
                    if kind == .idCard {
                        tip("person.text.rectangle", "Front, then back", "Take the front, check the corners, then turn the card over. Both sides go on one A4 page at real size.")
                    }
                    tip("viewfinder", "Hold the phone above the page", "Fit the whole page in the frame, on a darker surface if you can.")
                    tip("crop", "Auto or Manual edges", "Auto finds the page edges for you. Manual keeps the whole photo and lets you set the corners yourself, with a magnifier.")
                    tip("bolt", "Flash", "Off, On (the light stays on), or Flash (fires only when the photo is taken).")
                    tip("plus.rectangle.on.rectangle", "More pages", "After a page, tap Add Page to put more pages in the same PDF.")
                    tip("photo.on.rectangle", "Import", "Bring in photos from your library; the edges are found the same way.")
                }
            }
            .navigationTitle("How to scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("helpDone")
                }
            }
        }
        .presentationDetents([.large])
    }

    private func tip(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Color.accentColor).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Shows recognized text with Copy and Share.
struct TextSheet: View {
    let title: String
    let load: () async -> String
    @State private var text: String?
    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let text {
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView("No text found", systemImage: "text.viewfinder",
                                               description: Text("Try a sharper photo or a different filter."))
                    } else {
                        ScrollView {
                            Text(text)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                                .accessibilityIdentifier("ocrText")
                        }
                    }
                } else {
                    ProgressView("Reading text…")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("textDone")
                }
                if let text, !text.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button(copied ? "Copied" : "Copy") {
                            UIPasteboard.general.string = text
                            copied = true
                        }
                        .accessibilityIdentifier("copyText")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                    }
                }
            }
        }
        .task { if text == nil { text = await load() } }
    }
}
