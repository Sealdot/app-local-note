import AppKit
import SwiftUI
import Carbon.HIToolbox
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

enum OutlineRowFrames {
    // Ask AppKit only when leaving the outline. There is no per-row geometry
    // observer to update while the user types, checks an item or scrolls.
    static func firstVisible(in content: NSView) -> UUID? {
        var frames: [UUID: CGRect] = [:]
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            if let field = view as? NSTextField, let raw = field.identifier?.rawValue,
               let id = UUID(uuidString: raw), !field.visibleRect.isEmpty {
                let frame = field.convert(field.bounds, to: nil)
                let top = content.convert(content.bounds, to: nil).maxY
                frames[id] = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
                return
            }
            for subview in view.subviews { visit(subview) }
        }
        visit(content)
        return firstVisible(in: frames)
    }

    static func firstVisible(in frames: [UUID: CGRect]) -> UUID? {
        frames.filter { $0.value.maxY > 0 }.min { $0.value.minY < $1.value.minY }?.key
    }
}

/// Inspect the live field editor as the menu opens. A marked string and a
/// native text selection aren't reflected in the SwiftUI row binding yet.
struct OutlineBranchInput {
    var itemID: UUID?
    var range = NSRange(location: 0, length: 0)
    var textLength = 0
    var isComposing = false
    var multipleRanges = false

    func allowsMoving(crossRow: Bool) -> Bool {
        !isComposing && !crossRow && !multipleRanges
            && (range.length == 0 || range == NSRange(location: 0, length: textLength))
    }

    static func current(in items: [OutlineItem]) -> OutlineBranchInput {
        guard let editor = NSApp?.keyWindow?.firstResponder as? NSTextView else {
            return OutlineBranchInput()
        }
        let id = (editor.delegate as? NSTextField)?.identifier.flatMap { UUID(uuidString: $0.rawValue) }
        let hasUncommittedText = id.map { id in
            items.first(where: { $0.id == id })?.text != editor.string
        } ?? false
        return OutlineBranchInput(
            itemID: id,
            range: editor.selectedRange(),
            textLength: editor.string.utf16.count,
            isComposing: editor.hasMarkedText() || hasUncommittedText,
            multipleRanges: editor.selectedRanges.count > 1
        )
    }
}

enum OutlineBranchShortcut: Equatable {
    case move(Int), showMenu, cut

    static func match(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) -> Self? {
        // Arrow key events can carry .function and .numericPad as well.
        let flags = modifiers.intersection([.command, .control, .option, .shift])
        if flags == [.control, .command] {
            if keyCode == kVK_UpArrow { return .move(-1) }
            if keyCode == kVK_DownArrow { return .move(1) }
        }
        if flags == .shift && keyCode == kVK_F10 { return .showMenu }
        if flags == .command && characters?.lowercased() == "x" { return .cut }
        return nil
    }
}

/// A single command list feeds the SwiftUI row, the native field editor and
/// the keyboard menu. Do not register per-row shortcuts on SwiftUI buttons.
struct OutlineRowAction {
    let title: String
    let enabled: Bool
    let children: [OutlineRowAction]
    let perform: () -> Void

    init(_ title: String, enabled: Bool = true, children: [OutlineRowAction] = [], perform: @escaping () -> Void = {}) {
        self.title = title
        self.enabled = enabled
        self.children = children
        self.perform = perform
    }

    static var divider: Self { Self("") }

    static func menu(_ commands: [Self]) -> NSMenu {
        let result = NSMenu()
        result.autoenablesItems = false
        for command in commands {
            guard !command.title.isEmpty else {
                result.addItem(.separator())
                continue
            }
            let item = OutlineCommandItem(title: command.title, action: #selector(OutlineCommandItem.run), keyEquivalent: "")
            item.target = item
            item.performCommand = command.perform
            item.isEnabled = command.enabled
            if !command.children.isEmpty { item.submenu = menu(command.children) }
            result.addItem(item)
        }
        return result
    }

    @ViewBuilder static func buttons(_ commands: [Self]) -> some View {
        ForEach(commands.indices, id: \.self) { index in
            let command = commands[index]
            if command.title.isEmpty {
                Divider()
            } else if !command.children.isEmpty {
                Menu(command.title) {
                    ForEach(command.children.indices, id: \.self) { child in
                        let nested = command.children[child]
                        Button(nested.title, action: nested.perform).disabled(!nested.enabled)
                    }
                }
                .disabled(!command.enabled)
            } else {
                Button(command.title, action: command.perform).disabled(!command.enabled)
            }
        }
    }
}

private final class OutlineCommandItem: NSMenuItem {
    var performCommand: (() -> Void)?
    @objc func run() { performCommand?() }
}
