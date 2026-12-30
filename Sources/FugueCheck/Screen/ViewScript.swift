import Foundation

public enum ViewModifier: String, Hashable, Sendable, Codable, CaseIterable {
    case shift, control, option, command
}

/// A point of the played view, in points from its top left corner.
public struct ViewPoint: Hashable, Sendable, Codable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// One thing a person or an input method does to a view.
public enum ViewStep: Hashable, Sendable, Codable {
    case key(characters: String, unmodified: String, code: UInt16, modifiers: [ViewModifier])
    /// `count` presses in a row: 2 is a double click.
    case click(ViewPoint, count: Int, modifiers: [ViewModifier])
    case drag(from: ViewPoint, to: ViewPoint, modifiers: [ViewModifier])
    /// Pixels of a trackpad; a positive `down` moves towards the end.
    case scroll(ViewPoint, down: Int, right: Int)
    /// An input method shows text being composed; `selected` counts UTF-16 units inside it.
    case mark(String, selected: Range<Int>)
    /// An input method or the keyboard puts text in.
    case insert(String)
    case unmark
    /// A standard action by its selector, such as "insertNewline:".
    case command(String)
}

public struct ViewScript: Hashable, Sendable, Codable {
    public var width: Double
    public var height: Double
    public var steps: [ViewStep]

    public init(width: Double = 400, height: Double = 300, _ steps: [ViewStep]) {
        self.width = width
        self.height = height
        self.steps = steps
    }

    /// Deterministic JSON, the form a failing script is kept in.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public init(decoding data: Data) throws {
        self = try JSONDecoder().decode(ViewScript.self, from: data)
    }
}

/// Smaller versions of a script, the smallest first: steps left out, then single steps made simpler.
public func shrunkViewScripts(_ script: ViewScript) -> [ViewScript] {
    var candidates: [ViewScript] = []
    let count = script.steps.count

    func append(_ steps: [ViewStep]) {
        var smaller = script
        smaller.steps = steps
        candidates.append(smaller)
    }

    var chunk = count
    while chunk > 0 {
        for start in stride(from: 0, to: count, by: chunk) {
            var steps = script.steps
            steps.removeSubrange(start..<min(count, start + chunk))
            append(steps)
        }
        chunk /= 2
    }

    for (index, step) in script.steps.enumerated() {
        for simpler in simplerSteps(step) {
            var steps = script.steps
            steps[index] = simpler
            append(steps)
        }
    }
    return candidates
}

/// Every one is smaller than `step`, so that shrinking ends.
private func simplerSteps(_ step: ViewStep) -> [ViewStep] {
    switch step {
    case .insert(let text):
        return shrunkTexts(text).map { .insert($0) }
    case .mark(let text, let selected):
        return shrunkTexts(text).map { smaller in
            let upper = min(selected.upperBound, smaller.utf16.count)
            return .mark(smaller, selected: min(selected.lowerBound, upper)..<upper)
        }
    case .click(let point, let count, let modifiers):
        var result: [ViewStep] = []
        if count > 1 { result.append(.click(point, count: count - 1, modifiers: modifiers)) }
        if !modifiers.isEmpty { result.append(.click(point, count: count, modifiers: [])) }
        return result
    case .drag(let from, let to, let modifiers):
        return modifiers.isEmpty ? [] : [.drag(from: from, to: to, modifiers: [])]
    case .key, .scroll, .unmark, .command:
        return []
    }
}
