import FugueCommands
import Testing

/// Only Fugue's own modules may use an owner that begins with "Fugue" (rule 3). A name that differs only in its
/// capitals looks like Fugue's own in a list, so it is refused as well.
@MainActor
@Suite struct ReservedNamesDetailTests {
    @Test(arguments: ["fugueText", "FUGUEText", "fUGUE", "FugueText"])
    func anOwnerThatReadsLikeFugueIsRefused(owner: String) {
        let registry = CommandRegistry()
        #expect(throws: RegistrationError.reservedOwner(owner)) {
            try registry.register(plainCommand("\(owner).insert"), owner: owner)
        }
        #expect(registry.allCommands.isEmpty)
    }

    @Test(arguments: ["Fug", "Fuguist", "MyFugue"])
    func anOwnerThatOnlyResemblesItIsTaken(owner: String) throws {
        let registry = CommandRegistry()
        try registry.register(plainCommand("\(owner).insert"), owner: owner)
        #expect(registry.allCommands.map(\.name) == ["\(owner).insert"])
    }
}
