import AppKit
import SwiftUI
import Carbon.HIToolbox

extension Notification.Name {
    static let journalFind = Notification.Name("LocalNote.find")
    static let journalBack = Notification.Name("LocalNote.back")
}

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
    private var keyMonitor: Any?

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
        model.quickCapture.start()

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
        if let old = keyMonitor { NSEvent.removeMonitor(old) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, let window = self.popover.contentViewController?.view.window,
                  event.window === window, window.isKeyWindow, !self.model.quickCapture.recording,
                  (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
            if event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command],
               event.charactersIgnoringModifiers?.lowercased() == "f", self.model.journalPage == nil {
                NotificationCenter.default.post(name: .journalFind, object: nil)
                return nil
            }
            if event.keyCode == 53 {
                if self.model.journalPage == .search, !self.model.journal.query.isEmpty {
                    self.model.journal.query = ""
                    self.model.journal.search(model: self.model)
                    return nil
                }
                if self.model.journalPage != nil || self.model.returningTo != nil || self.model.secondaryPage {
                    NotificationCenter.default.post(name: .journalBack, object: nil)
                    return nil
                }
            }
            return event
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.archiveSession.isBusy, !model.restoring else { return .terminateCancel }
        guard model.flushSave() else {
            if sender.isActive { showPopover() }
            return .terminateCancel
        }
        if model.quickCapture.hasDraft || model.journal.inProgress {
            guard sender.isActive else { return .terminateCancel }
            let alert = NSAlert()
            alert.messageText = "还有未完成的输入"
            alert.informativeText = "未提交的快记、续做选择和未复制的周报修改只在本次运行中保留。"
            alert.addButton(withTitle: "返回")
            alert.addButton(withTitle: "放弃并退出")
            if alert.runModal() != .alertSecondButtonReturn {
                if model.quickCapture.hasDraft { model.quickCapture.show() } else { showPopover() }
                return .terminateCancel
            }
        }
        return .terminateNow
    }

    func popoverDidClose(_ notification: Notification) {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor); keyMonitor = nil }
        OutlineCommandRouter.shared.outlineModel = nil
        model.outlineSession = UUID()
        model.closeJournal()
        model.discardSettingsDraft()
        model.endEditingSession()
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
            // Closing by clicking the status item can leave an active accessory
            // with no editor. Let AppKit select the next app, never reactivate a
            // remembered process after the user has already switched elsewhere.
            DispatchQueue.main.async { [weak self] in
                guard let self = self, NSApp.isActive, !self.popover.isShown,
                      !self.model.archiveSession.isBusy, !self.model.restoring,
                      !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeKey }) else { return }
                NSApp.hide(nil)
            }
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
