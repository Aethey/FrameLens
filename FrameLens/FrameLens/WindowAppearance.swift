import AppKit
import SwiftUI

enum WindowGlass {
    static let background = Color(white: 0.075)
    static let panel = Color.white.opacity(0.055)
    static let panelRaised = Color.white.opacity(0.10)
    static let edge = Color.white.opacity(0.15)
    static let highlight = Color(red: 0.84, green: 0.89, blue: 0.93)
    static let muted = Color.white.opacity(0.68)

    static var finish: LinearGradient {
        LinearGradient(colors: [panelRaised, panel], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static var rim: LinearGradient {
        LinearGradient(colors: [.white.opacity(0.23), .white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct WindowGlassBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                WindowGlass.background
            } else {
                WindowHUDMaterial()
            }
            LinearGradient(
                colors: [Color(white: 0.035).opacity(0.91), Color(white: 0.14).opacity(0.87)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct WindowHUDMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct WindowPage<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 26)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct WindowSurface<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WindowGlass.finish, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(WindowGlass.rim, lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}

