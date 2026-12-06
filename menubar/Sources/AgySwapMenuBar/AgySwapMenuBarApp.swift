import AppKit
import Combine
import SwiftUI

@main
struct AgySwapMenuBarMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = MenuBarAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class MenuBarAppDelegate: NSObject, NSApplicationDelegate {
    private let viewModel = MenuBarViewModel()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var cancellables: Set<AnyCancellable> = []

    private let statusItemAutosaveName = "AgySwapStatusItem"

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Seed a right-side preferred menu bar position (near Wi-Fi / Control Center)
        // when no user drag position exists yet, so macOS never drops the item behind
        // the MacBook notch or left of a menu bar manager's hidden section.
        let defaults = UserDefaults.standard
        let posKey = "NSStatusItem Preferred Position \(statusItemAutosaveName)"
        if defaults.object(forKey: posKey) == nil {
            defaults.set(240.0, forKey: posKey)
        }
        let visKey = "NSStatusItem Visible \(statusItemAutosaveName)"
        defaults.set(true, forKey: visKey)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = statusItemAutosaveName
        item.isVisible = true

        if let button = item.button {
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        let hosting = NSHostingController(rootView: PopoverContentView(viewModel: viewModel))
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        self.popover = popover

        updateStatusButton()

        viewModel.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.updateStatusButton()
                }
            }
            .store(in: &cancellables)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return true
    }

    private func updateStatusButton() {
        guard let button = statusItem?.button else { return }
        button.title = ""
        button.attributedTitle = NSAttributedString(string: "")
        button.imagePosition = .imageOnly
        button.image = renderConcreteStatusItemImage(
            symbolName: viewModel.menuBarSymbolName,
            text: viewModel.menuBarTitle
        )
        button.toolTip = "agy-swap"
    }

    /// Renders SF Symbol + monospaced-digit text into a concrete 2x Retina NSBitmapImageRep
    /// template NSImage so macOS 26/27 out-of-process MenuBarAgent renders it reliably while
    /// keeping AXTitle empty for stable Thaw identification.
    private func renderConcreteStatusItemImage(symbolName: String, text: String) -> NSImage {
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let symbolImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig)

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black
        ]
        let attrText = NSAttributedString(string: text, attributes: attrs)
        let textSize = attrText.size()
        let iconSize = symbolImage?.size ?? NSSize(width: 14, height: 14)

        let spacing: CGFloat = text.isEmpty ? 0 : 4
        let height: CGFloat = 18
        let width = max(18, ceil(iconSize.width + spacing + textSize.width + 4))
        let scale: CGFloat = 2.0

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * scale),
            pixelsHigh: Int(height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = symbolImage ?? NSImage()
            fallback.isTemplate = true
            return fallback
        }
        rep.size = NSSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.shouldAntialias = true
            ctx.imageInterpolation = .high

            if let sym = symbolImage {
                let iconY = (height - iconSize.height) / 2.0
                sym.draw(
                    in: NSRect(x: 2, y: iconY, width: iconSize.width, height: iconSize.height),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1.0
                )
            }
            if !text.isEmpty {
                let textX = 2 + iconSize.width + spacing
                let textY = (height - textSize.height) / 2.0 + 0.5
                attrText.draw(at: NSPoint(x: textX, y: textY))
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        image.isTemplate = true
        return image
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let popover, let button = statusItem?.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        Task { await viewModel.loadCachedState() }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
}
