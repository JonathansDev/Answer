import AppKit
import FugueCheck
import Testing

/// Records what reaches it.
private final class Recorder: NSView {
    var log: [String] = []
    var draws = 0

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) { draws += 1 }
    override func keyDown(with event: NSEvent) { log.append("key \(event.characters ?? "") \(event.keyCode)") }
    override func mouseDown(with event: NSEvent) { note("down", event) }
    override func mouseDragged(with event: NSEvent) { note("dragged", event) }
    override func mouseUp(with event: NSEvent) { note("up", event) }
    override func scrollWheel(with event: NSEvent) { log.append("scroll") }

    private func note(_ name: String, _ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let option = event.modifierFlags.contains(.option) ? " option" : ""
        log.append("\(name) \(Int(point.x.rounded())),\(Int(point.y.rounded())) \(event.clickCount)\(option)")
    }
}

@MainActor
@Suite(.serialized) struct FugueCheckScreenFrameAndScriptTests {
    @Test func fugueCheckScreenR6EveryKeyIsDrawnAndTheLineSaysWhatTheMainThreadDid() async {
        let view = Recorder(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        var keys = 0
        let result = await measureFrame(
            rule: "FugueCheckScreen rule 0", what: "a key", input: "a small view", view: view, runs: 5, warmUps: 1
        ) {
            keys += 1
            view.needsDisplay = true
        }
        #expect(keys == 21)
        #expect(view.draws >= 21)
        #expect(result.rounds.count == 4)
        #expect(result.input == "a small view, idle main thread")
        let isLoose = unsafe view.window == nil
        #expect(isLoose)
    }

    @Test func fugueCheckScreenR7ALoadedMainThreadIsInTheTime() async {
        let view = Recorder(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let result = await measureFrame(
            rule: "FugueCheckScreen rule 0", what: "a key", input: "a small view", view: view,
            load: .busy(.milliseconds(20)), runs: 3, warmUps: 0
        ) {
            view.needsDisplay = true
        }
        #expect(result.rounds.allSatisfy { $0 >= 20 })
        #expect(!result.passed)
    }

    @Test func fugueCheckScreenR9KeysClicksDragsAndScrollsReachTheViewFromItsTopLeft() throws {
        let view = Recorder()
        var played: [Int] = []
        let script = ViewScript(
            width: 200, height: 100,
            [
                .key(characters: "a", unmodified: "a", code: 0, modifiers: []),
                .click(ViewPoint(x: 10, y: 20), count: 2, modifiers: [.option]),
                .drag(from: ViewPoint(x: 0, y: 0), to: ViewPoint(x: 80, y: 40), modifiers: []),
                .scroll(ViewPoint(x: 10, y: 10), down: 30, right: 0),
            ])
        try play(script, on: view) { played.append($0) }
        #expect(played == [0, 1, 2, 3])
        #expect(view.log.first == "key a 0")
        #expect(
            Array(view.log[1...4]) == [
                "down 10,20 1 option", "up 10,20 1 option", "down 10,20 2 option", "up 10,20 2 option",
            ])
        #expect(view.log[5] == "down 0,0 1")
        #expect(view.log[6] == "dragged 10,5 1")
        #expect(view.log[14] == "up 80,40 1")
        #expect(view.log.last == "scroll")
    }

    @Test func fugueCheckScreenR9InputMethodCallsAndCommandsReachATextView() throws {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        var composing = false
        try play(
            ViewScript([.insert("ab"), .mark("ㄘ", selected: 1..<1), .insert("測"), .command("insertNewline:")]),
            on: view
        ) { index in
            if index == 1 { composing = view.hasMarkedText() }
        }
        #expect(composing)
        #expect(view.string == "ab測\n")
    }

    @Test func fugueCheckScreenR9AViewThatTakesNoTextSaysWhichStep() {
        #expect(throws: ScreenError.noTextInput(step: 0)) {
            try play(ViewScript([.insert("a")]), on: Recorder())
        }
    }

    @Test func fugueCheckScreenR10AScriptReadsBackAndShrinksToWhatStillFails() throws {
        let script = ViewScript([
            .click(ViewPoint(x: 1, y: 1), count: 3, modifiers: [.shift]),
            .insert("排版 layout"),
            .mark("ㄘㄜˋ", selected: 0..<3),
            .command("deleteBackward:"),
        ])
        #expect(try ViewScript(decoding: script.encoded()) == script)

        // Fails whenever some inserted text holds the second character, so one step with that one character is left.
        let failure = firstFailure(
            seeds: [1], generate: { _ in script }, shrink: shrunkViewScripts,
            holds: { candidate in
                !candidate.steps.contains { step in
                    if case .insert(let text) = step { return text.contains("版") }
                    return false
                }
            })
        #expect(failure?.input.steps == [.insert("版")])
    }
}
