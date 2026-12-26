import AppKit
import SwiftUI
import Carbon.HIToolbox

enum LaunchPresentation {
    static func isInteractive(event: NSAppleEventDescriptor?, arguments: [String]) -> Bool {
        guard !arguments.contains("--background") else { return false }
        guard let event = event else { return true }
        let properties = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))
        for key in [keyAELaunchedAsLogInItem, keyAELaunchedAsServiceItem] {
            if properties?.enumCodeValue == AEKeyword(key) ||
                event.paramDescriptor(forKeyword: AEKeyword(key)) != nil ||
                properties?.forKeyword(AEKeyword(key)) != nil { return false }
        }
        let activation = AEKeyword(kAEApplicationActivationExpected)
        return (event.attributeDescriptor(forKeyword: activation)
            ?? event.paramDescriptor(forKeyword: activation))?.booleanValue ?? true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model: AppModel
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var backgroundLaunch = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        backgroundLaunch = !LaunchPresentation.isInteractive(
            event: NSAppleEventManager.shared().currentAppleEvent, arguments: CommandLine.arguments)
    }

    init(model: AppModel = AppModel()) {
        self.model = model
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.mainMenu = ApplicationMenu.make()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: "Local Note")
            button.toolTip = "Local Note · 工作日志"
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        statusItem = item

        popover.contentSize = NSSize(width: 440, height: 560)
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: ContentView(model: model))
        if !backgroundLaunch && model.needsIntroduction && LaunchPresentation.isInteractive(
            event: NSAppleEventManager.shared().currentAppleEvent, arguments: CommandLine.arguments
        ) {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.model.needsIntroduction else { return }
                self.showPopover()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if LaunchPresentation.isInteractive(event: NSAppleEventManager.shared().currentAppleEvent, arguments: []) {
            showPopover()
        }
        return false
    }

    func popoverDidShow(_ notification: Notification) {
        model.markPopoverSeen()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.flushSave() else { return .terminateNow }
        // Explain a blocked Quit without bringing a background app to the front.
        if sender.isActive { showPopover() }
        return .terminateCancel
    }

    func popoverDidClose(_ notification: Notification) {
        model.discardSettingsDraft()
        model.endEditingSession()
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        showPopover()
    }

    private func showPopover() {
        guard !popover.isShown, let button = statusItem?.button else { return }
        model.prepareForOpen()
        NSApplication.shared.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        model.syncNow()
    }
}
