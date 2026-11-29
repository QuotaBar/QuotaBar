import XCTest
@testable import QuotaCore
@testable import QuotaModel

/// Several keys for one provider: the card reads the chosen one, Settings
/// edits the provider's own, and forgetting a key leaves nothing behind.
final class KeyAccountsTests: XCTestCase {
    private func store() -> (ConfigStore, MemoryCredentialStorage) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let storage = MemoryCredentialStorage()
        return (ConfigStore(fileURL: root.appendingPathComponent("config.json"), credentials: storage), storage)
    }

    func testTheCardReadsTheChosenKey() throws {
        let (config, _) = store()
        config.setCredential("own-key", for: .deepseek)
        let work = try XCTUnwrap(config.addKeyAccount(label: "Work", secret: "work-key", for: .deepseek))
        XCTAssertEqual(config.credential(for: .deepseek), "own-key", "adding a key does not change the card")

        config.setActiveKeyAccount(work.id, for: .deepseek)
        XCTAssertEqual(config.credential(for: .deepseek), "work-key")
        XCTAssertEqual(config.ownCredential(for: .deepseek), "own-key", "Settings still edits the provider's own")

        config.setCredential("own-key-2", for: .deepseek)
        XCTAssertEqual(config.credential(for: .deepseek), "work-key", "saving the own key leaves the chosen one on the card")
        XCTAssertEqual(config.ownCredential(for: .deepseek), "own-key-2")

        config.setActiveKeyAccount(nil, for: .deepseek)
        XCTAssertEqual(config.credential(for: .deepseek), "own-key-2")
    }

    func testForgettingTheChosenKeyGoesBackToTheOwn() throws {
        let (config, storage) = store()
        config.setCredential("own-key", for: .openrouter)
        let spare = try XCTUnwrap(config.addKeyAccount(label: "", secret: "spare", for: .openrouter))
        XCTAssertEqual(spare.label, "Key 2", "an unnamed key is numbered after the own one")
        config.setActiveKeyAccount(spare.id, for: .openrouter)
        config.removeKeyAccount(spare.id, for: .openrouter)
        XCTAssertEqual(config.credential(for: .openrouter), "own-key")
        XCTAssertNil(storage.read(account: spare.keychainAccount(for: .openrouter)))
        XCTAssertTrue(config.keyAccounts(for: .openrouter).isEmpty)
        XCTAssertNil(config.activeKeyAccountID(for: .openrouter))
    }

    func testAReadCanUseAnotherKeyWithoutTouchingTheCard() async throws {
        let (config, _) = store()
        config.setCredential("own-key", for: .zhipu)
        let seen = ConfigStore.$credentialOverride.withValue((.zhipu, "other")) { config.credential(for: .zhipu) }
        XCTAssertEqual(seen, "other")
        XCTAssertEqual(config.credential(for: .zhipu), "own-key")
        let elsewhere = ConfigStore.$credentialOverride.withValue((.zhipu, "other")) { config.credential(for: .deepseek) }
        XCTAssertNil(elsewhere, "the override is for its own provider only")
    }

    func testKeptKeysSurviveAReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("config.json")
        let storage = MemoryCredentialStorage()
        let first = ConfigStore(fileURL: url, credentials: storage)
        let kept = try XCTUnwrap(first.addKeyAccount(label: "Personal", secret: "p", for: .kimi))
        first.setActiveKeyAccount(kept.id, for: .kimi)
        let second = ConfigStore(fileURL: url, credentials: storage)
        XCTAssertEqual(second.keyAccounts(for: .kimi).map(\.label), ["Personal"])
        XCTAssertEqual(second.credential(for: .kimi), "p")
    }
}
