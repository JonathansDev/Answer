import FugueCommands
import Testing

/// A retired name keeps working (rule 1), also when the command it points to is itself renamed: shortcuts and
/// calls saved under the first name must not stop.
@MainActor
@Suite struct RenamedTwiceDetailTests {
    private let registry = CommandRegistry()
    private let context = EmptyContext()

    private func rename(_ old: String, to new: String) throws {
        registry.unregister(old)
        try registry.register(plainCommand(new), owner: "MDView")
        try registry.retire(old, replacedBy: new)
    }

    @Test func everyOlderNameFollowsTheLatestOne() async throws {
        try registry.register(plainCommand("MDView.loadNote"), owner: "MDView")
        try rename("MDView.loadNote", to: "MDView.openNote")
        try rename("MDView.openNote", to: "MDView.openDocument")
        try rename("MDView.openDocument", to: "MDView.openFile")

        for old in ["MDView.loadNote", "MDView.openNote", "MDView.openDocument"] {
            #expect(await registry.run(old, caller: .user, context: context) == .completed(nil), "\(old)")
            #expect(registry.allCommands.first { $0.name == old }?.replacedBy == "MDView.openFile", "\(old)")
        }
        #expect(registry.allCommands.count == 4)
    }

    /// Between the two steps, and for good when no new name comes, the older name is free, as it always was.
    @Test func aNameWhoseCommandWentIsFreeForAnother() async throws {
        try registry.register(plainCommand("MDView.openNote", title: "Open"), owner: "MDView")
        try registry.retire("MDView.loadNote", replacedBy: "MDView.openNote")
        registry.unregister("MDView.openNote")
        #expect(registry.allCommands.isEmpty)
        #expect(await registry.run("MDView.loadNote", caller: .user, context: context) == .unknownCommand)

        try registry.register(plainCommand("MDView.loadNote", title: "Load"), owner: "MDView")
        try registry.register(plainCommand("MDView.openDocument", title: "Open Document"), owner: "MDView")
        try registry.retire("MDView.openNote", replacedBy: "MDView.openDocument")
        let load = try #require(registry.allCommands.first { $0.name == "MDView.loadNote" })
        #expect(load.replacedBy == nil)
        #expect(load.title.english == "Load")
    }

    /// An extension that is unloaded and loaded again registers and retires the same names as before.
    @Test func theSameNamesCanBeSetUpAgain() throws {
        for _ in 0..<2 {
            try registry.register(plainCommand("MDView.openNote"), owner: "MDView")
            try registry.retire("MDView.loadNote", replacedBy: "MDView.openNote")
            #expect(registry.allCommands.map(\.name) == ["MDView.loadNote", "MDView.openNote"])
            registry.unregister("MDView.openNote")
        }
    }

    /// A retired name taken away while its command was gone does not come back with the next name.
    @Test func aNameTakenAwayStaysAway() throws {
        try registry.register(plainCommand("MDView.openNote"), owner: "MDView")
        try registry.retire("MDView.loadNote", replacedBy: "MDView.openNote")
        registry.unregister("MDView.openNote")
        registry.unregister("MDView.loadNote")
        try registry.register(plainCommand("MDView.openDocument"), owner: "MDView")
        try registry.retire("MDView.openNote", replacedBy: "MDView.openDocument")
        #expect(registry.allCommands.map(\.name) == ["MDView.openDocument", "MDView.openNote"])
    }
}
