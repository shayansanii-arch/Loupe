import SwiftUI

enum Brand {
    static let teal = Color(red: 0.05, green: 0.74, blue: 0.62)
    static let blue = Color(red: 0.16, green: 0.47, blue: 0.98)
    static let purple = Color(red: 0.52, green: 0.34, blue: 0.96)
    static let pink = Color(red: 0.96, green: 0.36, blue: 0.62)
    static let gradient = LinearGradient(colors: [teal, blue, purple], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let warm = LinearGradient(colors: [Color.orange, pink], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let cool = LinearGradient(colors: [teal, blue], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let violet = LinearGradient(colors: [purple, pink], startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension View {
    /// Liquid Glass on iOS 26, material blur before.
    @ViewBuilder
    func glass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .overlay(shape.fill((tint ?? .clear).opacity(0.25)).allowsHitTesting(false))
        }
    }

    func glassCapsule(tint: Color? = nil) -> some View { glass(Capsule(), tint: tint, interactive: true) }
}

/// Round glass icon button.
struct GlassIconButton: View {
    let icon: String
    var tint: Color? = nil
    var size: CGFloat = 44
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .glass(Circle(), tint: tint, interactive: true)
        }
        .buttonStyle(.plain)
    }
}

/// Back (left) and Cancel (right) on every screen.
struct TopBar: View {
    let title: String
    var subtitle: String? = nil
    var onBack: () -> Void
    var onCancel: () -> Void
    var dark = true

    var body: some View {
        HStack {
            Button(action: onBack) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.headline)
                    Text("Back").font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(dark ? .white : .primary)
                .padding(.horizontal, 14).frame(height: 40)
                .glassCapsule()
            }
            .buttonStyle(.plain)
            Spacer()
            VStack(spacing: 0) {
                Text(title).font(.headline)
                if let s = subtitle { Text(s).font(.caption2).opacity(0.8) }
            }
            .foregroundStyle(dark ? .white : .primary)
            .shadow(color: dark ? .black.opacity(0.5) : .clear, radius: 3)
            Spacer()
            Button(action: onCancel) {
                Image(systemName: "xmark").font(.headline)
                    .foregroundStyle(dark ? .white : .primary)
                    .frame(width: 40, height: 40)
                    .glass(Circle(), interactive: true)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }
}

/// Big round shutter in brand colors.
struct ShutterButton: View {
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(Brand.gradient, lineWidth: 5).frame(width: 82, height: 82)
                Circle().fill(.white).frame(width: 66, height: 66)
            }
            .opacity(disabled ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

struct HintPill: View {
    let text: String
    var icon: String? = nil
    var color: Color = Brand.blue
    var body: some View {
        HStack(spacing: 8) {
            if let i = icon { Image(systemName: i).font(.headline) }
            Text(text).font(.headline)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18).padding(.vertical, 11)
        .glass(Capsule(), tint: color.opacity(0.75))
        .animation(.easeInOut(duration: 0.2), value: text)
    }
}

struct PrimaryButton: View {
    let title: String
    var icon: String? = nil
    var gradient: LinearGradient = Brand.gradient
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack {
                if let i = icon { Image(systemName: i) }
                Text(title)
            }
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 22).frame(height: 50)
            .frame(maxWidth: .infinity)
            .background(gradient, in: Capsule())
            .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}
