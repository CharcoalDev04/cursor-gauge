import Foundation

enum UsageMath {
    struct ModelSpend: Equatable, Sendable, Identifiable {
        let model: String
        let cents: Int
        var id: String { model }
    }

    /// Highest spend first. Equal totals break ties by model name. Blank names are dropped.
    static func topModelSpends(
        events: [(model: String, cents: Double)],
        limit: Int = 3
    ) -> [ModelSpend] {
        var totals: [String: Double] = [:]
        for event in events {
            let name = event.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            totals[name, default: 0] += event.cents
        }
        return totals
            .map { ModelSpend(model: $0.key, cents: Int($0.value.rounded())) }
            .sorted { lhs, rhs in
                if lhs.cents != rhs.cents { return lhs.cents > rhs.cents }
                return lhs.model < rhs.model
            }
            .prefix(limit)
            .map { $0 }
    }

    /// Calendar day in `timeZone`, `yyyy-MM-dd`.
    static func dayString(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    enum DailyTone: Equatable {
        case plain, warm, hot
    }

    /// Near a full day is warm. Past the daily budget is hot.
    static func dailyTone(_ percent: Double) -> DailyTone {
        if percent > 100 { return .hot }
        if percent >= 90 { return .warm }
        return .plain
    }

    static func usedCents(limit: Int, percent: Double) -> Int {
        Int((Double(limit) * percent / 100).rounded())
    }

    /// Spend as a percent of a dollar pool. Can exceed 100.
    static func poolPercent(usedCents: Int, limitCents: Int) -> Double {
        guard limitCents > 0 else { return 0 }
        return Double(usedCents) / Double(limitCents) * 100
    }

    /// Remaining quota pool as of day start: pool − used + todaySpend (today still counts against today's budget).
    static func remainingPoolAtDayStartCents(poolCents: Int, usedCents: Int, todaySpendCents: Int) -> Int {
        max(poolCents - usedCents + todaySpendCents, 0)
    }

    /// Mon–Fri days from `from` (inclusive) to `cycleEnd` (exclusive). At least 1.
    static func remainingWorkingDays(from: Date, cycleEnd: Date, calendar: Calendar = .current) -> Int {
        let start = calendar.startOfDay(for: from)
        let lastDay = calendar.startOfDay(for: cycleEnd)
        guard start < lastDay else { return 1 }
        var count = 0
        var day = start
        while day < lastDay {
            if !calendar.isDateInWeekend(day) { count += 1 }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return max(count, 1)
    }

    /// Remaining pool ÷ remaining working days (rebalance mode).
    static func rebalancedDailyBudgetCents(remainingCents: Int, remainingWorkingDays: Int) -> Int {
        remainingCents / max(remainingWorkingDays, 1)
    }

    /// Same calendar day → reuse locked cents. New day / missing lock → nil (caller recomputes).
    static func lockedBudgetCents(today: String, storedDay: String?, storedCents: Int?) -> Int? {
        guard let storedDay, storedDay == today, let storedCents else { return nil }
        return storedCents
    }

    static func gmtLabel(timeZone: TimeZone = .current, date: Date = Date()) -> String {
        let seconds = timeZone.secondsFromGMT(for: date)
        let sign = seconds >= 0 ? "+" : "-"
        let absolute = abs(seconds)
        let hours = absolute / 3600
        let minutes = (absolute % 3600) / 60
        if minutes == 0 {
            return "GMT\(sign)\(hours)"
        }
        return String(format: "GMT%@%d:%02d", sign, hours, minutes)
    }

    static func selfCheck() {
        let spends = topModelSpends(events: [
            ("a", 10.4),
            ("b", 50),
            ("a", 10.2),
            ("", 99),
            ("c", 5),
            ("d", 5),
        ])
        precondition(spends.map(\.model) == ["b", "a", "c"])
        precondition(spends[1].cents == 21)

        let evening = Date(timeIntervalSince1970: 20 * 3600)
        precondition(dayString(evening, timeZone: TimeZone(secondsFromGMT: 0)!) == "1970-01-01")
        precondition(dayString(evening, timeZone: TimeZone(secondsFromGMT: 7 * 3600)!) == "1970-01-02")
        precondition(gmtLabel(timeZone: TimeZone(secondsFromGMT: 7 * 3600)!, date: evening) == "GMT+7")
        precondition(dailyTone(89) == .plain)
        precondition(dailyTone(90) == .warm)
        precondition(dailyTone(100) == .warm)
        precondition(dailyTone(101) == .hot)
        precondition(usedCents(limit: 20_000, percent: 98) == 19_600)
        // Ultra quota is Composer $4,000 + API $400, not the Composer floor alone.
        precondition(Int(poolPercent(usedCents: 29_027, limitCents: 440_000).rounded()) == 7)
        precondition(Int(poolPercent(usedCents: 200_000, limitCents: 400_000).rounded()) == 50)
        precondition(Int(poolPercent(usedCents: 200_000, limitCents: 440_000).rounded()) == 45)
        precondition((400_000 + 40_000) / 22 == 20_000)
        precondition(remainingPoolAtDayStartCents(poolCents: 100_000, usedCents: 40_000, todaySpendCents: 5_000) == 65_000)
        precondition(remainingPoolAtDayStartCents(poolCents: 100_000, usedCents: 120_000, todaySpendCents: 5_000) == 0)
        precondition(rebalancedDailyBudgetCents(remainingCents: 100_000, remainingWorkingDays: 5) == 20_000)
        precondition(rebalancedDailyBudgetCents(remainingCents: 5_000, remainingWorkingDays: 1) == 5_000)
        precondition(rebalancedDailyBudgetCents(remainingCents: 0, remainingWorkingDays: 3) == 0)
        // Same day keeps lock even if used/spend would change the live formula.
        precondition(lockedBudgetCents(today: "2026-03-11", storedDay: "2026-03-11", storedCents: 20_000) == 20_000)
        precondition(lockedBudgetCents(today: "2026-03-11", storedDay: "2026-03-11", storedCents: 20_000) == 20_000)
        precondition(lockedBudgetCents(today: "2026-03-12", storedDay: "2026-03-11", storedCents: 20_000) == nil)
        precondition(lockedBudgetCents(today: "2026-03-11", storedDay: nil, storedCents: 20_000) == nil)
        precondition(lockedBudgetCents(today: "2026-03-11", storedDay: "2026-03-11", storedCents: nil) == nil)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        // Thu 1970-01-01 → Mon 1970-01-05 exclusive end Fri 1970-01-09 → Thu,Fri,Mon,Tue,Wed,Thu = 6
        let thu = Date(timeIntervalSince1970: 0)
        let nextFri = Date(timeIntervalSince1970: 8 * 86_400)
        precondition(remainingWorkingDays(from: thu, cycleEnd: nextFri, calendar: cal) == 6)
        precondition(remainingWorkingDays(from: nextFri, cycleEnd: nextFri, calendar: cal) == 1)
        precondition(UsageCredits.minimumIncludedPoolCents(for: "pro", otherModelsLimit: nil) == 22_000)
        precondition(UsageCredits.minimumIncludedPoolCents(for: "pro_plus", otherModelsLimit: nil) == 67_000)
        precondition(UsageCredits.minimumIncludedPoolCents(for: "ultra", otherModelsLimit: nil) == 440_000)

        // 98% of recorded Composer spend must not be raised to the Ultra $4,000 / $4,400 floor.
        func ultraSummary(auto: Double?, api: Double?, total: Int?, apiLimit: Int?, overallLimit: Int?) -> UsageSummary {
            UsageSummary(
                billingCycleStart: nil,
                billingCycleEnd: nil,
                membershipType: "ultra",
                limitType: "individual",
                isUnlimited: nil,
                autoModelSelectedDisplayMessage: nil,
                namedModelSelectedDisplayMessage: nil,
                individualUsage: IndividualUsage(
                    plan: PlanUsage(
                        enabled: nil,
                        used: nil,
                        limit: apiLimit,
                        remaining: nil,
                        breakdown: total.map { UsageBreakdown(included: nil, bonus: nil, total: $0) },
                        autoPercentUsed: auto,
                        apiPercentUsed: api,
                        totalPercentUsed: nil
                    ),
                    onDemand: nil,
                    overall: overallLimit.map { OverallUsage(enabled: nil, used: nil, limit: $0, remaining: nil) }
                ),
                teamUsage: nil
            )
        }
        let shot = ultraSummary(auto: 98, api: 100, total: 318_632, apiLimit: 40_000, overallLimit: nil)
        precondition(shot.cursorModelsLimitCents == 284_318)
        precondition(shot.includedLimitCents == 324_318)
        precondition((shot.includedLimitCents ?? 0) - (shot.includedUsedCents ?? 0) == 5_686)
        precondition(shot.quotaPoolCents == 324_318)
        let inflated = ultraSummary(auto: 98, api: 100, total: 318_632, apiLimit: 40_000, overallLimit: 440_000)
        precondition(inflated.includedLimitCents == 324_318)
        precondition(inflated.cursorModelsLimitCents == 284_318)
        let full = ultraSummary(auto: 100, api: 100, total: 318_632, apiLimit: 40_000, overallLimit: nil)
        precondition(full.cursorModelsLimitCents == 278_632)
        precondition(full.includedLimitCents == 318_632)
        let fresh = ultraSummary(auto: 0, api: nil, total: nil, apiLimit: nil, overallLimit: nil)
        precondition(fresh.cursorModelsLimitCents == 400_000)
        precondition(fresh.includedLimitCents == 440_000)

        L10n.selfCheck()
        TokenProvider.selfCheck()
    }
}
