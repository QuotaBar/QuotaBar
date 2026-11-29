import Foundation

// MARK: - Warp

/// Warp's AI credits for the billing period and any add-on credits, from the
/// GraphQL query the Warp app makes. Endpoint, headers and fields follow
/// CodexBar's (MIT) Warp provider. Read with a pasted Warp API key: the app
/// keeps its own sign-in where it is not readable without asking.
public struct WarpProvider: QuotaProvider {
    public let id = ProviderID.warp

    static let url = URL(string: "https://app.warp.dev/graphql/v2?op=GetRequestLimitInfo")!

    static let query = """
    query GetRequestLimitInfo($requestContext: RequestContext!) {
      user(requestContext: $requestContext) {
        __typename
        ... on UserOutput {
          user {
            requestLimitInfo { isUnlimited nextRefreshTime requestLimit requestsUsedSinceLastRefresh }
            bonusGrants { requestCreditsGranted requestCreditsRemaining expiration }
            workspaces { bonusGrantsInfo { grants { requestCreditsGranted requestCreditsRemaining expiration } } }
          }
        }
      }
    }
    """

    public func isConfigured(config: ConfigStore) -> Bool { config.credential(for: id) != nil }

    public func fetch(config: ConfigStore) async throws -> UsageSnapshot {
        guard let key = config.credential(for: id)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw ProviderError.notConfigured(hint: id.setupHint)
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let body: [String: Any] = [
            "query": Self.query,
            "operationName": "GetRequestLimitInfo",
            "variables": ["requestContext": [
                "clientContext": [String: Any](),
                "osContext": ["category": "macOS", "name": "macOS", "version": version],
            ]],
        ]
        let response = try await HTTP.send("POST", Self.url, headers: [
            "Authorization": "Bearer \(key)",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "x-warp-client-id": "warp-app",
            "x-warp-os-category": "macOS",
            "x-warp-os-name": "macOS",
            "x-warp-os-version": version,
            // The edge in front of the API answers 429 to any other agent.
            "User-Agent": "Warp/1.0",
        ], body: try JSONSerialization.data(withJSONObject: body)).requireOK()
        return try Self.parse(response.data)
    }

    public static func parse(_ data: Data, now: Date = .now) throws -> UsageSnapshot {
        guard let root = ProviderJSON.object(data) as? [String: Any] else { throw ProviderError.badResponse }
        if let errors = root["errors"] as? [Any], !errors.isEmpty {
            let text = errors.map { (($0 as? [String: Any])?["message"] as? String) ?? String(describing: $0) }.joined(separator: " ").lowercased()
            if ["unauthorized", "unauthenticated", "not authenticated", "invalid api key"].contains(where: text.contains) {
                throw ProviderError.unauthorized
            }
            throw ProviderError.badResponse
        }
        guard let user = ((root["data"] as? [String: Any])?["user"] as? [String: Any])?["user"] as? [String: Any],
              let info = user["requestLimitInfo"] as? [String: Any]
        else { throw ProviderError.badResponse }

        let title = L10n.t("Credits", "额度")
        var windows: [UsageWindow] = []
        if bool(info["isUnlimited"]) {
            windows.append(UsageWindow(title: title, detail: L10n.t("Unlimited on this plan", "此套餐不限量")))
        } else {
            let limit = QwenProvider.number(info["requestLimit"]) ?? 0
            let used = QwenProvider.number(info["requestsUsedSinceLastRefresh"]) ?? 0
            windows.append(UsageWindow(
                title: title,
                usedPercent: limit > 0 ? ProviderJSON.percent(used: used, total: limit) : nil,
                detail: L10n.t("\(Int(used)) / \(Int(limit)) credits", "\(Int(used)) / \(Int(limit)) 点"),
                resetsAt: (info["nextRefreshTime"] as? String).flatMap(Dates.parseISO)))
        }

        // Add-on credits are the account's and each workspace's grants
        // together; Warp spends the plan's credits first, then these.
        let workspaceGrants = (user["workspaces"] as? [[String: Any]] ?? []).flatMap {
            ($0["bonusGrantsInfo"] as? [String: Any])?["grants"] as? [[String: Any]] ?? []
        }
        let grants = (user["bonusGrants"] as? [[String: Any]] ?? []) + workspaceGrants
        let granted = grants.compactMap { QwenProvider.number($0["requestCreditsGranted"]) }.reduce(0, +)
        let remaining = grants.compactMap { QwenProvider.number($0["requestCreditsRemaining"]) }.reduce(0, +)
        if granted > 0 || remaining > 0 {
            // The batch that runs out first, and how much of it is left.
            let expiring = grants.compactMap { grant -> (Date, Double)? in
                guard let left = QwenProvider.number(grant["requestCreditsRemaining"]), left > 0,
                      let date = (grant["expiration"] as? String).flatMap(Dates.parseISO), date > now
                else { return nil }
                return (date, left)
            }
            let next = expiring.min { $0.0 < $1.0 }
            var addOn = UsageWindow(
                title: L10n.t("Add-on credits", "加购额度"),
                usedPercent: granted > 0 ? ProviderJSON.percent(used: granted - remaining, total: granted) : 0,
                detail: L10n.t("\(Int(remaining)) left of \(Int(max(granted, remaining)))", "剩余 \(Int(remaining)) / \(Int(max(granted, remaining)))"),
                note: next.map { batch in
                    let date = batch.0
                    let amount = Int(expiring.filter { $0.0 == date }.map(\.1).reduce(0, +))
                    let day = date.formatted(date: .abbreviated, time: .omitted)
                    return L10n.t("\(amount) expire on \(day).", "\(amount) 点将于 \(day) 过期。")
                })
            addOn.extra = true
            windows.append(addOn)
        }
        return UsageSnapshot(windows: windows)
    }

    static func bool(_ value: Any?) -> Bool {
        switch value {
        case let flag as Bool: flag
        case let number as NSNumber: number.boolValue
        case let text as String: ["true", "1", "yes"].contains(text.lowercased())
        default: false
        }
    }
}
