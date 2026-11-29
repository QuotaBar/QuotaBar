import XCTest
@testable import QuotaCore

/// Figures take their colour from the user's thresholds, notifications on or off.
final class AlertBandTests: XCTestCase {
    func testBandsFollowTheThresholds() {
        let settings = AlertSettings(enabled: true, warning: 60, critical: 85)
        XCTAssertEqual(settings.band(for: 59), .none)
        XCTAssertEqual(settings.band(for: 60), .warning)
        XCTAssertEqual(settings.band(for: 85), .critical)
    }

    func testBandsStayWithNotificationsOff() {
        let settings = AlertSettings(enabled: false, warning: 80, critical: 95)
        XCTAssertEqual(settings.level(for: 99), .none, "no notification")
        XCTAssertEqual(settings.band(for: 99), .critical, "but the figure still turns red")
    }
}
