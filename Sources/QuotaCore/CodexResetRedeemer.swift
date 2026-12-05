import Foundation

// MARK: - Spending a Codex reset before it runs out

/// Spends one given reset the way the Codex CLI's `/usage` does:
/// `POST wham/rate-limit-reset-credits/consume`.
public enum CodexResetRedeemer {
    public enum Outcome: Equatable, Sendable {
        case reset
        /// Nothing is used up, so the service kept the reset.
        case nothingToReset
        /// Spent or gone before this got to it.
        case unavailable
        /// The deadline passed without an answer.
        case failed
    }

    public typealias Credentials = @Sendable () async throws -> (accessToken: String, accountID: String)

    static let url = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume")!
    static let retryEvery: TimeInterval = 15

    /// Asks until the service answers or the reset runs out. Every try names
    /// the same credit and carries the same request id, so a reply lost on
    /// the way back cannot spend a second one: the service answers the
    /// repeat with `already_redeemed`.
    public static func redeem(
        creditID: String,
        expiresAt: Date,
        credentials: Credentials,
        isWanted: @Sendable () async -> Bool = { true },
        send: HTTPSend = HTTP.live,
        now: @Sendable () -> Date = { Date() },
        pause: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) async -> Outcome?
    {
        let requestID = UUID().uuidString.lowercased()
        var tries = 0
        while now() < expiresAt {
            // Switched off meanwhile: nothing more is sent, nothing to say.
            guard await isWanted() else { return nil }
            if let auth = try? await credentials() {
                tries += 1
                if let code = try? await consume(
                    creditID: creditID, requestID: requestID, accessToken: auth.accessToken, accountID: auth.accountID, send: send)
                {
                    switch code {
                    case "reset": return .reset
                    // On a first try it was someone else who spent it.
                    case "already_redeemed": return tries > 1 ? .reset : .unavailable
                    case "nothing_to_reset": return .nothingToReset
                    case "no_credit": return .unavailable
                    default: break
                    }
                }
            }
            await pause(retryEvery)
        }
        return .failed
    }

    private static func consume(
        creditID: String, requestID: String, accessToken: String, accountID: String, send: HTTPSend) async throws -> String
    {
        struct Reply: Decodable { let code: String }
        let body = try JSONEncoder().encode(["redeem_request_id": requestID, "credit_id": creditID])
        let headers = [
            "Authorization": "Bearer \(accessToken)",
            "ChatGPT-Account-Id": accountID,
            "Accept": "application/json",
            "Content-Type": "application/json",
            "User-Agent": "QuotaBar",
        ]
        return try await send("POST", url, headers, body, 20).requireOK().json(Reply.self).code
    }
}
