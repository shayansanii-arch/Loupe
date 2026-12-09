import SwiftUI

/// Pages of the document being made: filters, crop, rotate, delete, add more pages, then save.
struct ReviewView: View {
    @Bindable var model: ScanModel
    let store: ScanStore
    let onCancel: () -> Void
    @State private var showSave = false
    @State private var showText = false
    @State private var showCustomPaper = false
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            pager
            Text("Page \(min(model.selectedPage + 1, model.pages.count)) of \(model.pages.count)")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.vertical, 6)
                .accessibilityIdentifier("pageIndicator")
            filterStrip
            Divider()
            HStack(spacing: 0) {
                ToolbarItemButton(icon: "plus.rectangle.on.rectangle", title: "Add Page", id: "addPage") { model.addAnotherPage() }
                    .disabled(model.kind == .idCard)
                Spacer(minLength: 0)
                ToolbarItemButton(icon: "crop", title: "Crop", id: "crop") {
                    if model.pages.indices.contains(model.selectedPage) { model.cropPage(model.pages[model.selectedPage].id) }
                }
                .disabled(!model.pages.indices.contains(model.selectedPage) || model.pages[model.selectedPage].capture == nil)
                Spacer(minLength: 0)
                ToolbarItemButton(icon: "rotate.left", title: "Rotate", id: "rotate") { model.rotateSelected() }
                Spacer(minLength: 0)
                ToolbarItemButton(icon: "text.viewfinder", title: "Text", id: "reviewText") { showText = true }
                Spacer(minLength: 0)
                ToolbarItemButton(icon: "trash", title: "Delete", id: "deletePage") { confirmDelete = true }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
        .background(Color(.systemGroupedBackground))
        .overlay { if model.busy { ProgressView().controlSize(.large) } }
        .sheet(isPresented: $showSave) { SaveSheet(model: model, store: store) }
        .sheet(isPresented: $showCustomPaper) { CustomPaperSheet(model: model) }
        .sheet(isPresented: $showText) {
            let images = model.pages.map { model.edited($0, maxSide: 3000) }
            let ci = model.ci
            TextSheet(title: "Text") {
                await Task.detached {
                    TextRecognizer.recognize(images.compactMap { ci.createCGImage($0, from: $0.extent) })
                }.value
            }
        }
        .confirmationDialog(model.pages.count == 1 ? "Delete the only page? The scan will be discarded." : "Delete this page?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Page", role: .destructive) { model.deleteSelected() }.accessibilityIdentifier("confirmDeletePage")
        }
        .onAppear { model.renderPreviews() }
    }

    private var topBar: some View {
        HStack {
            Button("Cancel", action: onCancel)
                .frame(minWidth: 60, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityIdentifier("close")
            Spacer()
            Text("\(model.pages.count) Page\(model.pages.count == 1 ? "" : "s")").font(.headline)
                .accessibilityIdentifier("reviewTitle")
            Spacer()
            Menu {
                Section("Paper Size") {
                    Picker("Paper Size", selection: Binding(get: { model.paper }, set: { p in Task { await model.setPaper(p) } })) {
                        ForEach(model.allPapers) { p in Text(p.name).tag(p) }
                    }
                    .pickerStyle(.inline)
                    Button("Custom Size…") { showCustomPaper = true }
                }
                .disabled(model.kind == .idCard)
                if model.pages.count > 1, model.pages.indices.contains(model.selectedPage) {
                    Button {
                        model.setFilter(model.pages[model.selectedPage].filter, allPages: true)
                    } label: { Label("Use This Filter on All Pages", systemImage: "square.stack") }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("reviewMore")
            Button { showSave = true } label: {
                Text("Save").font(.headline)
                    .foregroundStyle(Color(.systemBackground))
                    .padding(.horizontal, 18).frame(height: 36)
                    .background(Capsule().fill(Color.primary))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.pages.isEmpty || model.busy)
            .accessibilityIdentifier("save")
        }
        .padding(.horizontal, 16)
    }

    private var pager: some View {
        TabView(selection: Binding(get: { model.selectedPage }, set: { model.selectPage($0) })) {
            ForEach(Array(model.pages.enumerated()), id: \.element.id) { i, p in
                Group {
                    if let img = model.previews[p.id] {
                        Image(decorative: img, scale: 1).resizable().scaledToFit()
                            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    } else {
                        ProgressView()
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 8)
                .tag(i)
                .accessibilityIdentifier("reviewPage")
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(maxHeight: .infinity)
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(ScanFilter.allCases) { f in
                    let on = model.pages.indices.contains(model.selectedPage) && model.pages[model.selectedPage].filter == f
                    Button { model.setFilter(f) } label: {
                        VStack(spacing: 5) {
                            Group {
                                if let t = model.filterThumbs[f] {
                                    Image(decorative: t, scale: 1).resizable().scaledToFill()
                                } else {
                                    Color(.tertiarySystemFill)
                                }
                            }
                            .frame(width: 52, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? Color.accentColor : Color(.separator), lineWidth: on ? 2 : 0.5))
                            Text(f.rawValue).font(.caption2.weight(on ? .semibold : .regular))
                                .foregroundStyle(on ? Color.accentColor : .secondary)
                                .lineLimit(1)
                        }
                        .frame(width: 64)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("filter.\(f.rawValue)")
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
    }
}

struct SaveSheet: View {
    @Bindable var model: ScanModel
    let store: ScanStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Name", text: $model.title)
                        .accessibilityIdentifier("titleField")
                }
                Section {
                    Picker("Category", selection: $model.category) {
                        ForEach(ScanCategory.allCases) { c in Label(c.rawValue, systemImage: c.icon).tag(c) }
                    }
                    LabeledContent("Pages", value: "\(model.pages.count)")
                    LabeledContent("Paper", value: model.kind == .idCard ? "A4 (ID card)" : model.paper.name)
                } footer: {
                    Text("Saved as a PDF and JPEG pages in Files › On My iPhone › Loupe.")
                }
            }
            .navigationTitle("Save Scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("saveCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        dismiss()
                        Task { await model.save(store: store) }
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("confirmSave")
                }
            }
        }
        .presentationDetents([.medium])
    }
}

struct CustomPaperSheet: View {
    @Bindable var model: ScanModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var w = 210.0
    @State private var h = 297.0

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                LabeledContent("Width (mm)") { TextField("mm", value: $w, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                LabeledContent("Height (mm)") { TextField("mm", value: $h, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
            }
            .navigationTitle("Custom Size")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        model.addCustomPaper(name: name, w: w, h: h)
                        let p = model.paper
                        dismiss()
                        Task { await model.setPaper(p) }
                    }
                    .disabled(w < 10 || h < 10)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
