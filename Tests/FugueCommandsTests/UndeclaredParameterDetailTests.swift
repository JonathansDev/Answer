import FugueCommands
import Testing

/// A parameter the command does not declare, for example a misspelt name, is refused with its name and the
/// command does not run (rule 4).
@MainActor
@Suite struct UndeclaredParameterDetailTests {
    @MainActor
    private final class CountingContext: CommandContext {
        var runs = 0
    }

    @Test func aMisspeltParameterIsRefusedAndNothingRuns() async throws {
        let registry = CommandRegistry()
        let context = CountingContext()
        let lines = CommandParameter(
            name: "lines", type: .integer, summary: CommandText("How many"), need: .optional(default: .integer(1))
        )
        try registry.register(
            Command(
                name: "MDView.scroll", title: CommandText("Scroll"), summary: CommandText("Scroll"), parameters: [lines],
                run: { _, context in
                    (context as? CountingContext)?.runs += 1
                    return .completed(nil)
                }
            ),
            owner: "MDView"
        )

        let misspelt = await registry.run(
            "MDView.scroll", arguments: ["line": .integer(3)], caller: .user, context: context
        )
        #expect(misspelt == .badParameter("line"))
        let oneTooMany = await registry.run(
            "MDView.scroll", arguments: ["lines": .integer(3), "pages": .integer(1)], caller: .user, context: context
        )
        #expect(oneTooMany == .badParameter("pages"))
        #expect(context.runs == 0)

        let right = await registry.run(
            "MDView.scroll", arguments: ["lines": .integer(3)], caller: .user, context: context
        )
        #expect(right == .completed(nil))
        #expect(context.runs == 1)
    }
}
