import AppKit
import SwiftUI

@main
struct AgySwapMenuBarApp: App {
    @StateObject private var viewModel = MenuBarViewModel()

    init() {
        // Keep agent strictly in the menu bar without Dock icon even when launched outside .app bundle.
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverContentView(viewModel: viewModel)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: viewModel.menuBarSymbolName)
                    .symbolRenderingMode(.hierarchical)
                Text(viewModel.menuBarTitle)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }
        }
        .menuBarExtraStyle(.window)
    }
}
