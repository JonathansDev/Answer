import AppKit

/// A window for a view under test. A view that already stands in a window stays there.
@MainActor
struct ViewStage {
    let window: NSWindow
    private let isOwn: Bool

    init(_ view: NSView) {
        _ = NSApplication.shared
        if let window = unsafe view.window {
            self.window = window
            isOwn = false
        } else {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: view.frame.size), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            self.window = window
            isOwn = true
        }
    }

    func close() {
        guard isOwn else { return }
        window.orderOut(nil)
        window.contentView = nil
    }
}

/// Plays a script on a view of the script's size, which is given the focus first. Events go to the view
/// itself, so menus and their key equivalents are not passed through; use `.command` for those.
/// `afterStep` gets the index of each step played and throws to stop, such as a `ScriptMismatch`.
@MainActor
public func play(_ script: ViewScript, on view: NSView, afterStep: (Int) throws -> Void = { _ in }) throws {
    view.setFrameSize(NSSize(width: script.width, height: script.height))
    let stage = ViewStage(view)
    defer { stage.close() }
    let window = stage.window
    view.layoutSubtreeIfNeeded()
    window.makeFirstResponder(view)

    for (index, step) in script.steps.enumerated() {
        try ViewPlayer(view: view, window: window, step: index).perform(step)
        view.layoutSubtreeIfNeeded()
        try afterStep(index)
    }
}

@MainActor
private struct ViewPlayer {
    let view: NSView
    let window: NSWindow
    let step: Int

    func perform(_ action: ViewStep) throws {
        switch action {
        case .key(let characters, let unmodified, let code, let modifiers):
            let made = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags(modifiers), timestamp: time,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: unmodified, isARepeat: false, keyCode: code)
            guard let event = made else { throw ScreenError.noEvent(step: step) }
            (window.firstResponder ?? view).keyDown(with: event)
        case .click(let point, let count, let modifiers):
            let target = focus(at: point)
            for press in 1...max(1, count) {
                let down = try mouse(.leftMouseDown, point, modifiers, press)
                let up = try mouse(.leftMouseUp, point, modifiers, press)
                // A view that follows the mouse in a loop of its own finds the release waiting.
                window.postEvent(up, atStart: false)
                target.mouseDown(with: down)
                window.discardEvents(matching: .leftMouseUp, before: nil)
                target.mouseUp(with: up)
            }
        case .drag(let from, let to, let modifiers):
            try drag(from: from, to: to, modifiers)
        case .scroll(let point, let down, let right):
            let source = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: Int32(clamping: -down), wheel2: Int32(clamping: -right), wheel3: 0)
            guard let source, let event = NSEvent(cgEvent: source) else { throw ScreenError.noEvent(step: step) }
            target(at: point).scrollWheel(with: event)
        case .mark(let text, let selected):
            try textInput().setMarkedText(
                text, selectedRange: NSRange(location: selected.lowerBound, length: selected.count),
                replacementRange: NSRange(location: NSNotFound, length: 0))
        case .insert(let text):
            try textInput().insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        case .unmark:
            try textInput().unmarkText()
        case .command(let name):
            (window.firstResponder ?? view).doCommand(by: NSSelectorFromString(name))
        }
    }

    private func drag(from: ViewPoint, to: ViewPoint, _ modifiers: [ViewModifier]) throws {
        let down = try mouse(.leftMouseDown, from, modifiers, 1)
        let moves = try (1...8).map { part in
            let share = Double(part) / 8
            let point = ViewPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share)
            return try mouse(.leftMouseDragged, point, modifiers, 1)
        }
        let up = try mouse(.leftMouseUp, to, modifiers, 1)
        let target = focus(at: from)
        for event in moves + [up] {
            window.postEvent(event, atStart: false)
        }
        target.mouseDown(with: down)
        window.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
        for event in moves {
            target.mouseDragged(with: event)
        }
        target.mouseUp(with: up)
    }

    private var time: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func textInput() throws -> any NSTextInputClient {
        guard let client = window.firstResponder as? any NSTextInputClient else {
            throw ScreenError.noTextInput(step: step)
        }
        return client
    }

    private func flags(_ modifiers: [ViewModifier]) -> NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        for modifier in modifiers {
            switch modifier {
            case .shift: result.insert(.shift)
            case .control: result.insert(.control)
            case .option: result.insert(.option)
            case .command: result.insert(.command)
            }
        }
        return result
    }

    private func inWindow(_ point: ViewPoint) -> NSPoint {
        let y = view.isFlipped ? point.y : Double(view.bounds.height) - point.y
        return view.convert(NSPoint(x: point.x, y: y), to: nil)
    }

    private func target(at point: ViewPoint) -> NSView {
        let location = inWindow(point)
        // `hitTest` takes a point of the superview.
        let above = unsafe view.superview?.convert(location, from: nil) ?? location
        return view.hitTest(above) ?? view
    }

    /// The view under the point, focused when it takes the focus, as a click in a window does.
    private func focus(at point: ViewPoint) -> NSView {
        let hit = target(at: point)
        if hit.acceptsFirstResponder { window.makeFirstResponder(hit) }
        return hit
    }

    private func mouse(
        _ type: NSEvent.EventType, _ point: ViewPoint, _ modifiers: [ViewModifier], _ count: Int
    ) throws -> NSEvent {
        let made = NSEvent.mouseEvent(
            with: type, location: inWindow(point), modifierFlags: flags(modifiers), timestamp: time,
            windowNumber: window.windowNumber, context: nil, eventNumber: step, clickCount: count,
            pressure: type == .leftMouseUp ? 0 : 1)
        guard let event = made else { throw ScreenError.noEvent(step: step) }
        return event
    }
}
