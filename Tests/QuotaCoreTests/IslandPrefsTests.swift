import XCTest
@testable import QuotaCore

/// The island rests as its two marks unless someone turned the figures on.
final class IslandPrefsTests: XCTestCase {
    func testMarksOnlyIsTheDefault() throws {
        XCTAssertTrue(ExperiencePrefs().islandIconsOnly)
        // A config written before the setting existed reads the same.
        let older = try JSONDecoder().decode(ExperiencePrefs.self, from: Data("{}".utf8))
        XCTAssertTrue(older.islandIconsOnly)
        XCTAssertFalse(older.islandWidePanel, "the classic panel stays the default")
    }

    func testFiguresOnStaysOn() throws {
        let kept = try JSONDecoder().decode(ExperiencePrefs.self, from: Data(#"{"islandIconsOnly":false}"#.utf8))
        XCTAssertFalse(kept.islandIconsOnly)
    }
}
