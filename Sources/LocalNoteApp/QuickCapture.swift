import AppKit
import Carbon.HIToolbox
import SwiftUI
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

// A physical key plus Carbon modifiers. We never store typed text as part of a shortcut.
struct QuickShortcut: Codable, Equatable {
    let keyCode: UInt16
    let modifiers: UInt32

    private static let letters: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 25: "9", 26: "7", 28: "8", 29: "0", 31: "O", 32: "U",
        34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M"
    ]
    private static let flags: [(NSEvent.ModifierFlags, Int, String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
        (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
    ]

    init(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        modifiers = Self.flags.reduce(UInt32(0)) { $0 | (flags.contains($1.0) ? UInt32($1.1) : 0) }
    }

    var isValid: Bool {
        let flags = Int(modifiers)
        guard let key = Self.letters[keyCode], flags.nonzeroBitCount >= 2,
              flags & (cmdKey | controlKey) != 0,
              flags & ~(cmdKey | shiftKey | controlKey | optionKey) == 0 else { return false }
        // Keep editing, navigation, quit and the system screenshot shortcuts available.
        if flags == cmdKey | shiftKey && "ACFSVXZQW345".contains(key) { return false }
        if flags == cmdKey | optionKey && "CVW".contains(key) { return false }
        if flags == cmdKey | controlKey && "QF".contains(key) { return false }
        return true
    }

    var usesVoiceOverModifiers: Bool { modifiers == UInt32(controlKey | optionKey) }

    var label: String {
        let symbols = Self.flags.compactMap { (Int(modifiers) & $0.1) != 0 ? $0.2 : nil }
        return symbols.joined() + (Self.letters[keyCode] ?? "")
    }
}

protocol QuickShortcutRegistering: AnyObject {
    // Failure must leave the previous registration active.
    func replace(with shortcut: QuickShortcut?, action: @escaping () -> Void) -> Bool
}

private final class CarbonQuickShortcut: QuickShortcutRegistering {
    private static let signature: OSType = 0x4C4E5143  // LNQC
    private var handler: EventHandlerRef?
    private var active: EventHotKeyRef?
    private var generation: UInt32 = 0
    private var onPress: (() -> Void)?

    deinit { remove() }

    private func remove() {
        if let active = active { UnregisterEventHotKey(active) }
        if let handler = handler { RemoveEventHandler(handler) }
        active = nil
        handler = nil
        onPress = nil
    }

    private func isSystemShortcut(_ shortcut: QuickShortcut) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let keys = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return keys.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true &&
                $0[kHISymbolicHotKeyCode] as? UInt32 == UInt32(shortcut.keyCode) &&
                $0[kHISymbolicHotKeyModifiers] as? UInt32 == shortcut.modifiers
        }
    }

    private func installHandler() -> Bool {
        if handler != nil { return true }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var key = EventHotKeyID()
            guard let context = context, let event = event,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == CarbonQuickShortcut.signature else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<CarbonQuickShortcut>.fromOpaque(context).takeUnretainedValue()
            if key.id == owner.generation { owner.onPress?() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }

    func replace(with shortcut: QuickShortcut?, action: @escaping () -> Void) -> Bool {
        guard let shortcut = shortcut else { remove(); return true }
        guard !isSystemShortcut(shortcut), installHandler() else { return false }
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: generation &+ 1)
        let status = RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.modifiers, id,
                                         GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &next)
        guard status == noErr, let next = next else {
            if active == nil { remove() }
            return false
        }
        if let old = active { UnregisterEventHotKey(old) }
        generation = id.id
        active = next
        onPress = action
        return true
    }
}

// Keep the draft entirely in this process. A failed write retains both the text and the row ID.
struct QuickCaptureDraft {
    private(set) var id = UUID()
    private(set) var dateKey: String
    var text = ""
    var kind: OutlineItemKind = .checkbox
    private(set) var failure: String?
    private(set) var needsDateConfirmation = false

    init(dateKey: String) { self.dateKey = dateKey }

    var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    static func singleLine(_ value: String) -> String {
        guard value.rangeOfCharacter(from: .newlines) != nil else { return value }
        return value.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    mutating func refreshDate(_ current: String) {
        guard current != dateKey else { return }
        dateKey = current
        needsDateConfirmation = hasText
        failure = nil
    }

    mutating func submit(today: String, isRepeat: Bool, hasMarkedText: Bool,
                         write: (UUID, String, OutlineItemKind, String) throws -> Void) -> Bool {
        guard !isRepeat, !hasMarkedText, hasText else { return false }
        if dateKey != today {
            refreshDate(today)
            return false
        }
        do {
            try write(id, Self.singleLine(text), kind, today)
            self = QuickCaptureDraft(dateKey: today)
            return true
        } catch {
            failure = (error as? LocalizedError)?.errorDescription ?? "保存失败，文字已保留"
            return false
        }
    }
}

final class QuickCaptureController: NSObject, ObservableObject {
    private static let defaultsKey = "quickCaptureShortcut"
    private static let unavailable = "此快捷键不可用，请换一组。"
    private weak var model: AppModel?
    private let defaults: UserDefaults
    private let registration: QuickShortcutRegistering
    private var panel: QuickCapturePanel?
    private var keyMonitor: Any?
    @Published private(set) var shortcut: QuickShortcut?
    @Published private(set) var recording = false
    @Published private(set) var issue: String?
    private var registered = false
    private var voiceOverObservation: NSKeyValueObservation?
    private let voiceOverEnabled: () -> Bool

    var hasDraft: Bool { panel?.hasDraft ?? false }
    var shortcutLabel: String {
        guard let shortcut = shortcut else { return "未设置" }
        return registered ? shortcut.label : "\(shortcut.label) · 不可用"
    }

    init(model: AppModel, defaults: UserDefaults,
         registration: QuickShortcutRegistering = CarbonQuickShortcut(),
         voiceOverEnabled: @escaping () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }) {
        self.voiceOverEnabled = voiceOverEnabled
        self.model = model
        self.defaults = defaults
        self.registration = registration
        super.init()
    }

    deinit {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
    }

    // Only AppDelegate calls this, after AppKit is ready. A fresh installation has no event handler.
    func start() {
        guard !registered, let data = defaults.data(forKey: Self.defaultsKey),
              let key = try? JSONDecoder().decode(QuickShortcut.self, from: data), key.isValid else { return }
        shortcut = key
        observeVoiceOverIfNeeded()
        setShortcut(key)
    }

    private func observeVoiceOverIfNeeded() {
        guard shortcut?.usesVoiceOverModifiers == true else {
            voiceOverObservation = nil
            return
        }
        guard voiceOverObservation == nil else { return }
        voiceOverObservation = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshVoiceOverShortcut() }
        }
    }

    func refreshVoiceOverShortcut() {
        guard let key = shortcut, key.usesVoiceOverModifiers else { return }
        setShortcut(key)
    }

    func setShortcut(_ key: QuickShortcut?) {
        stopRecording()
        issue = nil
        if key?.usesVoiceOverModifiers == true && voiceOverEnabled() {
            // Preserve the preference, but yield this chord while VoiceOver uses it.
            if key == shortcut, registered {
                registered = !registration.replace(with: nil, action: {})
            }
            issue = "⌃⌥ 是旁白修饰键，请改用其他组合。"
            return
        }
        if registered, key == shortcut { return }
        guard key?.isValid != false,
              registration.replace(with: key, action: { [weak self] in
                  if self?.recording == true { self?.stopRecording() }
                  else { self?.show() }
              }) else {
            issue = Self.unavailable
            return
        }
        registered = key != nil
        shortcut = key
        observeVoiceOverIfNeeded()
        if let key = key {
            defaults.set(try? JSONEncoder().encode(key), forKey: Self.defaultsKey)
        } else {
            defaults.removeObject(forKey: Self.defaultsKey)
        }
    }

    func startRecording() {
        guard !recording, let window = NSApp.keyWindow else { return }
        recording = true
        issue = nil
        NotificationCenter.default.addObserver(self, selector: #selector(recordingWindowResigned(_:)),
                                               name: NSWindow.didResignKeyNotification, object: window)
        // Scoped to the settings window, and only for the user's next keystroke.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self = self, let window = window, event.window === window else { return event }
            if event.isARepeat { return nil }
            if event.keyCode == kVK_Escape || event.keyCode == kVK_Tab {
                self.stopRecording()
                return event.keyCode == kVK_Tab ? event : nil
            }
            self.setShortcut(QuickShortcut(keyCode: event.keyCode, flags: event.modifierFlags))
            return nil
        }
    }

    @objc private func recordingWindowResigned(_ notification: Notification) { stopRecording() }

    func stopRecording() {
        guard recording else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
        keyMonitor = nil
        recording = false
    }

    func show() {
        guard let model = model else { return }
        stopRecording()
        if panel == nil { panel = QuickCapturePanel(model: model) }
        panel?.present()
    }
}

struct QuickCaptureSettings: View {
    @ObservedObject var controller: QuickCaptureController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("快记快捷键").font(.headline)
            Text("在其他应用中按快捷键，写一句，回车存到今天。")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(controller.recording ? "请按组合键…" : controller.shortcutLabel)
                    .font(.headline)
                Spacer()
                Button(controller.recording ? "取消" : controller.shortcut == nil ? "录入快捷键" : "更换快捷键") {
                    if controller.recording { controller.stopRecording() } else { controller.startRecording() }
                }
                if controller.shortcut != nil {
                    Button("清除") { controller.setShortcut(nil) }
                }
            }
            if let issue = controller.issue {
                Text(issue).font(.caption).foregroundColor(.red)
            }
            Text("用两个或更多修饰键搭配字母或数字，包含 ⌃ 或 ⌘。例如 ⌃⇧N。")
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("试用快记") { controller.show() }
        }
        .onChange(of: controller.recording) { recording in
            if recording { announceToVoiceOver("请按组合键，例如 Control Shift N。按 Escape 取消。") }
        }
        .onChange(of: controller.issue) { issue in
            if let issue = issue { announceToVoiceOver(issue) }
        }
        .onDisappear { controller.stopRecording() }
    }
}

// Normalize before insertion. Replacing an editor's full string after a paste
// would invalidate AppKit's recorded undo range when a CRLF becomes one space.
private final class QuickFieldEditor: NSTextView {
    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let value = pasteboard.string(forType: .string) else { return false }
        insertText(QuickCaptureDraft.singleLine(value), replacementRange: selectedRange())
        return true
    }
}

// This panel borrows keyboard focus without activating Local Note. Ordering it out lets
// AppKit return focus naturally, even if the user switched to a third app during a save.
final class QuickCapturePanel: NSPanel, NSWindowDelegate, NSTextFieldDelegate {
    private weak var model: AppModel?
    private var draft = QuickCaptureDraft(dateKey: DateKey.make(from: Date()))
    private var resumed = false
    private var dismissing = false
    private let heading = NSTextField(labelWithString: "")
    private let typeControl = QuickTypePicker(labels: ["待办", "记录"], trackingMode: .selectOne,
                                              target: nil, action: nil)
    private let input = NSTextField()
    private lazy var fieldEditor: QuickFieldEditor = {
        let view = QuickFieldEditor(frame: .zero)
        view.isFieldEditor = true
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.allowsUndo = true
        return view
    }()
    private let hint = NSTextField(labelWithString: "")
    private let secondary = NSButton(title: "丢弃", target: nil, action: nil)
    private let submit = NSButton(title: "存到今天", target: nil, action: nil)
    private var theme: LocalNoteTheme
    private var editor: NSTextView? { input.currentEditor() as? NSTextView }
    private var currentText: String { editor?.string ?? input.stringValue }
    var hasDraft: Bool { !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(model: AppModel) {
        self.model = model
        theme = LocalNoteTheme.resolve(preferences: model.appearance, systemColorScheme: .light)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 138),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        delegate = self
        title = "快记到今天"
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        isReleasedWhenClosed = false
        isOpaque = false
        hasShadow = true
        backgroundColor = .clear
        let root = NSView(frame: frame)
        contentView = root
        root.wantsLayer = true
        root.layer?.cornerRadius = 13
        root.layer?.masksToBounds = true

        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        heading.frame = NSRect(x: 17, y: 101, width: 224, height: 20)
        typeControl.frame = NSRect(x: 256, y: 98, width: 129, height: 25)
        typeControl.target = self
        typeControl.action = #selector(changeType)
        typeControl.setAccessibilityLabel("快记类型")
        input.frame = NSRect(x: 17, y: 57, width: 366, height: 28)
        input.font = .systemFont(ofSize: 16)
        input.cell?.isScrollable = true
        input.cell?.wraps = false
        input.focusRingType = .exterior
        input.bezelStyle = .roundedBezel
        input.delegate = self
        input.setAccessibilityLabel("快记内容")
        hint.font = .systemFont(ofSize: 12)
        hint.lineBreakMode = .byTruncatingTail
        hint.frame = NSRect(x: 17, y: 19, width: 205, height: 18)
        secondary.frame = NSRect(x: 223, y: 14, width: 72, height: 28)
        secondary.bezelStyle = .inline
        secondary.target = self
        secondary.action = #selector(secondaryAction)
        submit.frame = NSRect(x: 292, y: 12, width: 98, height: 32)
        submit.bezelStyle = .rounded
        submit.target = self
        submit.action = #selector(save)
        for view: NSView in [heading, typeControl, input, hint, secondary, submit] {
            root.addSubview(view)
        }
        initialFirstResponder = input
        input.nextKeyView = typeControl
        typeControl.nextKeyView = secondary
        secondary.nextKeyView = submit
        submit.nextKeyView = input
    }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        guard client as? NSTextField === input else { return nil }
        return fieldEditor
    }

    func present() {
        let reopening = !isVisible
        if !isVisible, let model = model {
            let today = DateKey.make(from: Date())
            resumed = draft.hasText
            if !resumed { draft = QuickCaptureDraft(dateKey: today) }
            draft.refreshDate(today)
            let mode = model.appearance.mode
            appearance = mode == .system ? nil : NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            theme = LocalNoteTheme.resolve(preferences: model.appearance, systemColorScheme: dark ? .dark : .light)
            contentView?.layer?.backgroundColor = theme.backgroundNSColor.cgColor
            heading.textColor = theme.primaryTextNSColor
            input.stringValue = draft.text
            typeControl.selectedSegment = draft.kind == .text ? 1 : 0
            refreshControls()
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
                let bounds = screen.visibleFrame
                setFrameOrigin(NSPoint(x: bounds.midX - frame.width / 2,
                                       y: bounds.minY + (bounds.height - frame.height) * 0.65))
            }
        }
        if !isKeyWindow { makeKeyAndOrderFront(nil) }
        focusInput(moveToEnd: reopening)
    }

    private func focusInput(moveToEnd: Bool = false) {
        if editor != nil && !moveToEnd { return }
        if editor == nil { makeFirstResponder(input) }
        editor?.setSelectedRange(NSRange(location: draft.text.utf16.count, length: 0))
    }

    private func refreshControls() {
        let parts = draft.dateKey.split(separator: "-")
        let date = "\(Int(parts[1]) ?? 0) 月 \(Int(parts[2]) ?? 0) 日"
        heading.stringValue = "今天 · \(date)"
        input.placeholderString = draft.kind == .text ? "记下一句话" : "接下来要做什么？"
        submit.title = draft.failure == nil ? "存到今天" : "重试"
        submit.isEnabled = draft.hasText
        secondary.isHidden = !resumed && draft.failure == nil
        secondary.title = draft.failure == nil ? "丢弃" : "复制文字"
        hint.textColor = draft.failure == nil ? theme.secondaryTextNSColor : .systemRed
        if let failure = draft.failure { hint.stringValue = failure }
        else if draft.needsDateConfirmation { hint.stringValue = "已到 \(date)，再按回车保存" }
        else { hint.stringValue = resumed ? "继续上次输入" : "回车保存，Esc 收起" }
        hint.toolTip = hint.stringValue
        if draft.failure != nil || draft.needsDateConfirmation {
            announceToVoiceOver(hint.stringValue, window: self)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard editor?.hasMarkedText() != true else { return }
        draft.text = QuickCaptureDraft.singleLine(currentText)
        submit.isEnabled = draft.hasText
    }

    @objc private func changeType() {
        draft.kind = typeControl.selectedSegment == 1 ? .text : .checkbox
        refreshControls()
        focusInput()
    }

    @objc private func secondaryAction() {
        if draft.failure != nil {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            if pasteboard.setString(currentText, forType: .string) { hint.stringValue = "已复制，仍可重试" }
        } else {
            draft = QuickCaptureDraft(dateKey: DateKey.make(from: Date()))
            input.stringValue = ""
            editor?.string = ""
            editor?.undoManager?.removeAllActions()
            resumed = false
            typeControl.selectedSegment = 0
            refreshControls()
        }
        focusInput()
    }

    @objc private func save() { attemptSave(repeating: false) }

    private func attemptSave(repeating: Bool) {
        guard let model = model else { return }
        let composing = editor?.hasMarkedText() == true
        if !composing { draft.text = QuickCaptureDraft.singleLine(currentText) }
        let saved = draft.submit(today: DateKey.make(from: Date()), isRepeat: repeating, hasMarkedText: composing) {
            try model.submitQuickCapture(id: $0, text: $1, kind: $2, dateKey: $3)
        }
        if composing || repeating { return }
        if saved {
            dismiss(preserve: false)
        } else {
            refreshControls()
            focusInput()
        }
    }

    func windowDidResignKey(_ notification: Notification) { dismiss(preserve: true) }

    private func dismiss(preserve: Bool) {
        guard !dismissing else { return }
        dismissing = true
        if preserve { draft.text = QuickCaptureDraft.singleLine(currentText) }
        if !draft.hasText { editor?.undoManager?.removeAllActions() }
        makeFirstResponder(nil)
        orderOut(nil)
        input.stringValue = draft.text
        dismissing = false
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown, editor?.hasMarkedText() != true else {
            super.sendEvent(event)
            return
        }
        switch Int(event.keyCode) {
        case kVK_Escape:
            dismiss(preserve: true)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            attemptSave(repeating: event.isARepeat)
        case kVK_Tab where editor != nil && !event.modifierFlags.contains(.shift):
            makeFirstResponder(typeControl)
        case kVK_LeftArrow where firstResponder === typeControl, kVK_RightArrow where firstResponder === typeControl:
            typeControl.selectedSegment = Int(event.keyCode) == kVK_RightArrow ? 1 : 0
            changeType()
        default:
            super.sendEvent(event)
        }
    }

    private final class QuickTypePicker: NSSegmentedControl {
        override var acceptsFirstResponder: Bool { true }
    }
}
