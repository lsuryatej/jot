import AppKit
import SwiftUI

/// Draws `WhatsNew`'s releases in a small window of its own. The rules for when
/// it appears live in `WhatsNew`; this file is left out of the headless test
/// binary, like the other windows.
@MainActor
final class WhatsNewWindowController: NSObject, NSWindowDelegate {
    private static var current: WhatsNewWindowController?
    private let window: NSWindow

    /// What to show if this launch is the first of a new feature version,
    /// recorded as seen as it's decided.
    static func consume(defaults: UserDefaults) -> [WhatsNew.Release]? {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return WhatsNew.consume(defaults: defaults, appVersion: version)
    }

    static func show(_ releases: [WhatsNew.Release]) {
        current?.window.close()
        let controller = WhatsNewWindowController(releases)
        current = controller
        NSApp.activate(ignoringOtherApps: true)
        controller.window.center()
        controller.window.makeKeyAndOrderFront(nil)
    }

    private init(_ releases: [WhatsNew.Release]) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "What's New in Jot"
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        // Above the floating note panel, which would otherwise cover it.
        window.level = .floating
        window.delegate = self

        // More than one release can be taller than a small screen.
        let tallest = min(520, (NSScreen.main?.visibleFrame.height ?? 800) - 240)
        let height = NSHostingView(rootView: WhatsNewList(releases: releases)).fittingSize.height
        let root = WhatsNewView(releases: releases, scrollHeight: height > tallest ? tallest : nil) { [weak self] in
            self?.window.close()
        }
        let hosting = NSHostingView(rootView: root)
        let background = NSVisualEffectView()
        background.material = .windowBackground
        background.blendingMode = .behindWindow
        background.state = .active
        hosting.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: background.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        window.contentView = background
        window.setContentSize(hosting.fittingSize)
    }

    func windowWillClose(_ notification: Notification) {
        if Self.current === self { Self.current = nil }
    }
}

private struct WhatsNewView: View {
    let releases: [WhatsNew.Release]
    /// Nil when the whole list fits.
    let scrollHeight: CGFloat?
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New in Jot \(releases.first?.version ?? "")")
                    .font(.system(size: 22, weight: .semibold))
                Text("A quick look at what changed since your last version.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 22)

            if let scrollHeight {
                ScrollView { WhatsNewList(releases: releases).padding(.bottom, 36) }
                    .frame(height: scrollHeight)
                    // Cut off between two items, the list would look complete.
                    .mask(VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 36)
                    })
                    // The scroller sits in the margin, not over the text.
                    .padding(.trailing, -24)
            } else {
                WhatsNewList(releases: releases)
            }

            HStack {
                if scrollHeight != nil {
                    Text("Scroll for more")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Got It", action: dismiss)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
            .padding(.top, 26)
        }
        .padding(.horizontal, 32)
        .padding(.top, 40)
        .padding(.bottom, 24)
        .frame(width: 460)
    }
}

private struct WhatsNewList: View {
    let releases: [WhatsNew.Release]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(releases, id: \.version) { release in
                if release.version != releases.first?.version {
                    Text("From Jot \(release.version)")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.top, 10)
                }
                ForEach(release.items, id: \.title, content: row)
            }
        }
        .frame(width: 396, alignment: .leading)
    }

    private func row(_ item: WhatsNew.Item) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: item.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22, alignment: .center)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                Text(item.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
