import Foundation

enum UsageCredits {
    /// Minimum Cursor Models (Auto / Composer / Cursor Grok) pool floor by tier, in cents.
    /// Pro: $200 (1x), Pro+: $600 (3x), Ultra: $4,000 (20x).
    static func minimumCursorModelsCents(for membershipType: String) -> Int {
        switch normalizedTier(membershipType) {
        case "ultra":
            400_000
        case "pro_plus":
            60_000
        default:
            20_000
        }
    }

    /// Official Other Models (API) monthly allowance by tier, in cents.
    /// Pro: $20, Pro+: $70, Ultra: $400.
    static func defaultOtherModelsCents(for membershipType: String) -> Int {
        switch normalizedTier(membershipType) {
        case "ultra":
            40_000
        case "pro_plus":
            7_000
        default:
            2_000
        }
    }

    /// Tier floor for total included pool when usage is 0% or not yet reported.
    static func minimumIncludedPoolCents(for membershipType: String, otherModelsLimit: Int?) -> Int {
        let cursorFloor = minimumCursorModelsCents(for: membershipType)
        let apiCap = otherModelsLimit ?? defaultOtherModelsCents(for: membershipType)
        return cursorFloor + apiCap
    }

    static func normalizedTier(_ raw: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        if cleaned.contains("ultra") { return "ultra" }
        if cleaned == "pro+" || cleaned.contains("pro_plus") || cleaned.contains("proplus") {
            return "pro_plus"
        }
        return cleaned
    }
}

extension UsageSummary {
    var isUnlimitedPlan: Bool { isUnlimited ?? false }

    var hasDisplayableUsage: Bool {
        isUnlimitedPlan
            || includedPercentUsed != nil
            || cursorModelsPercentUsed != nil
            || otherModelsPercentUsed != nil
            || includedUsedCents != nil
    }

    var resolvedMembershipType: String {
        let raw = membershipType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "unknown" : raw
    }

    var formattedMembershipName: String {
        switch UsageCredits.normalizedTier(resolvedMembershipType) {
        case "pro_plus":
            "Pro+"
        case "ultra":
            "Ultra"
        case "pro":
            "Pro"
        default:
            resolvedMembershipType.capitalized
        }
    }

    var plan: PlanUsage? { individualUsage?.plan }
    var overall: OverallUsage? { individualUsage?.overall }

    var resolvedOnDemand: OnDemandUsage? {
        individualUsage?.onDemand ?? teamUsage?.onDemand
    }

    /// Individual plans (Pro / Pro+ / Ultra). Never applied to Enterprise or team seats.
    var appliesIndividualCreditFloors: Bool {
        if limitType?.lowercased() == "team" { return false }
        switch UsageCredits.normalizedTier(resolvedMembershipType) {
        case "enterprise", "team", "business", "free", "hobby":
            return false
        default:
            return true
        }
    }

    /// Cursor Models pool (Auto, Composer, Cursor Grok). `autoPercentUsed` on the wire.
    var cursorModelsPercentUsed: Double? {
        if isUnlimitedPlan { return nil }
        return plan?.autoPercentUsed ?? Self.percent(fromDisplayMessage: autoModelSelectedDisplayMessage)
    }

    /// Other Models pool (named / third-party). `apiPercentUsed` on the wire.
    var otherModelsPercentUsed: Double? {
        if isUnlimitedPlan { return nil }
        return plan?.apiPercentUsed ?? Self.percent(fromDisplayMessage: namedModelSelectedDisplayMessage)
    }

    /// Blended included-usage percentage. Prefer `totalPercentUsed`, fallback to display message.
    var includedPercentUsed: Double? {
        if isUnlimitedPlan { return nil }
        return plan?.totalPercentUsed ?? Self.percent(fromDisplayMessage: autoModelSelectedDisplayMessage)
    }

    /// Amount used against the included pool. Prefer `breakdown.total` over `plan.used`:
    /// on some Enterprise payloads `plan.used` is the Other Models cap, not included spend.
    var includedUsedCents: Int? {
        if let total = plan?.breakdown?.total { return total }
        if let overallUsed = overall?.used { return overallUsed }
        return nil
    }

    /// Composer limit + API limit. This is the pool quota percent and the daily budget share.
    var composerAndApiLimitCents: Int? {
        guard let cursor = cursorModelsLimitCents, let api = otherModelsLimitCents else { return nil }
        return cursor + api
    }

    /// Denominator for quota percent and Today's budget. Prefer Composer + API over a Composer-only cap.
    var quotaPoolCents: Int? {
        composerAndApiLimitCents ?? includedLimitCents
    }

    /// Quota percent from dollars spent against Composer + API, not Cursor's `totalPercentUsed`.
    var quotaPercent: Double? {
        if let used = includedUsedCents, let limit = quotaPoolCents, limit > 0 {
            return UsageMath.poolPercent(usedCents: used, limitCents: limit)
        }
        return includedPercentUsed
    }

    /// Total included pool limit in cents.
    /// Spend-derived Composer cap + API limit wins when both exist, and is not raised
    /// to a tier floor or to `overall.limit`. Otherwise `overall.limit`, else
    /// spend / included percent, else Composer + API, floored at 0% or when unreported.
    var includedLimitCents: Int? {
        if derivedCursorModelsLimitCents != nil, let combined = composerAndApiLimitCents {
            return combined
        }

        let floor = appliesIndividualCreditFloors
            ? UsageCredits.minimumIncludedPoolCents(
                for: resolvedMembershipType,
                otherModelsLimit: otherModelsLimitCents
            )
            : 0

        var limit = 0
        if let overallLimit = overall?.limit, overallLimit > 0 {
            limit = overallLimit
        }

        let percent = includedPercentUsed ?? 0
        if limit == 0, let used = includedUsedCents, percent > 0, percent < 100 {
            limit = Int((Double(used) / (percent / 100.0)).rounded())
        }

        if appliesIndividualCreditFloors, let combined = composerAndApiLimitCents {
            limit = max(limit, combined)
        }

        let result = max(limit, floor)
        return result > 0 ? result : nil
    }

    /// Other Models dollar cap from `plan.limit`, or tier default ($20 Pro / $70 Pro+ / $400 Ultra) on individual plans.
    var otherModelsLimitCents: Int? {
        guard plan?.enabled != false else { return nil }
        if let limit = plan?.limit, limit > 0 {
            return limit
        }
        if appliesIndividualCreditFloors, otherModelsPercentUsed != nil {
            return UsageCredits.defaultOtherModelsCents(for: resolvedMembershipType)
        }
        return nil
    }

    var otherModelsUsedCents: Int? {
        guard let limit = otherModelsLimitCents, let percent = otherModelsPercentUsed else { return nil }
        return UsageMath.usedCents(limit: limit, percent: percent)
    }

    /// Actual Cursor Models spend when `includedUsedCents` is known (`totalUsed - apiUsed`),
    /// otherwise derived from the Cursor Models limit and `autoPercentUsed`.
    var cursorModelsUsedCents: Int? {
        if let totalUsed = includedUsedCents {
            let apiUsed = otherModelsUsedCents ?? 0
            return max(totalUsed - apiUsed, 0)
        }
        guard let limit = cursorModelsLimitCents, let percent = cursorModelsPercentUsed else { return nil }
        return UsageMath.usedCents(limit: limit, percent: percent)
    }

    /// Composer cap from spend / `autoPercentUsed` when spend is known and percent > 0.
    /// Nil at 0%, when percent is missing, or when Composer spend is 0 — use the tier floor then.
    private var derivedCursorModelsLimitCents: Int? {
        guard let totalUsed = includedUsedCents,
              let percent = cursorModelsPercentUsed,
              percent > 0
        else { return nil }
        let cursorUsed = max(totalUsed - (otherModelsUsedCents ?? 0), 0)
        guard cursorUsed > 0 else { return nil }
        if percent >= 100 { return cursorUsed }
        let derived = Int((Double(cursorUsed) / (percent / 100.0)).rounded())
        return derived > 0 ? derived : nil
    }

    /// Cursor Models pool cap. Derived from spend even when that cap is below the tier floor.
    /// At 100%+ with known spend the cap equals spend, so remaining is 0.
    /// Tier floor ($200 Pro / $600 Pro+ / $4,000 Ultra) applies only at 0% or when spend is unknown.
    var cursorModelsLimitCents: Int? {
        if let derived = derivedCursorModelsLimitCents { return derived }
        guard cursorModelsPercentUsed != nil, appliesIndividualCreditFloors else { return nil }
        return UsageCredits.minimumCursorModelsCents(for: resolvedMembershipType)
    }

    /// Leading `N` or `N.N` before `%` in Cursor's prose, e.g. "You've used 8% of your included total usage".
    static func percent(fromDisplayMessage message: String?) -> Double? {
        guard let message, let match = message.firstMatch(of: /(\d+(?:\.\d+)?)\s*%/) else { return nil }
        return Double(match.1)
    }
}
