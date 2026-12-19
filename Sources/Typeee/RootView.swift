import AppKit
import SwiftUI
import TypeeeCore

@MainActor
func artwork(_ name: String, size: CGFloat) -> NSImage {
    let image = typeeeImage(name)
    image.size = NSSize(width: size, height: size)
    return image
}

struct Tile: View {
    var body: some View {
        Image(nsImage: artwork("AppIcon40", size: 40))
            .resizable().frame(width: 40, height: 40)
            .shadow(color: .black.opacity(0.18), radius: 0.8, y: 0.6)
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1.5)
            .accessibilityHidden(true)
    }
}

struct Row<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        HStack(spacing: 8) {
            Text(title).fixedSize()
            Spacer(minLength: 5)
            content
        }.padding(.horizontal, 10).frame(height: 37)
    }
}

extension View {
    @ViewBuilder func primaryActionStyle() -> some View {
        if #available(macOS 27, *) {
            buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder func secondaryActionStyle() -> some View {
        if #available(macOS 27, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            self
        }
    }
}

struct MainButton: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 14, weight: .semibold, design: .rounded))
                // Test, Testing… and Continue change in place.
                .contentTransition(.opacity).animation(.setup(0.14), value: label)
                .frame(maxWidth: .infinity, minHeight: 24)
        }
        .primaryActionStyle()
        .controlSize(.large).frame(width: 260).keyboardShortcut(.defaultAction)
    }
}

struct RootView: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.stage == .settings { SettingsPage(model: model) }
            else { SetupPage(model: model) }
        }
        .font(.system(size: 13, design: .rounded))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .ignoresSafeArea()
    }
}
