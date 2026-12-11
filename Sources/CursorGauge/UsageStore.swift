import Foundation
import SwiftUI

enum LoadError: Equatable {
    case notAuthenticated
    case invalidResponse
    case http(Int)
    case databaseNotFound
    case tokenNotFound
    case invalidToken
    case keychainDenied
    case other(String)
}

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var summary: UsageSummary?
    @Published private(set) var todaySpendCents: Int?
    @Published private(set) var topModelSpends: [UsageMath.ModelSpend] = []
    @Published private(set) var periodTokenCount: Int?
    @Published private(set) var lifetimeTokenCount: Int?
    @Published private(set) var profileHandle: String?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: LoadError?

    private var refreshTimer: Timer?

    init() {
        startAutoRefresh()
        Task { await refresh() }
    }

    func refresh() async {
        guard !isLoading else { return }

        isLoading = true
        defer { isLoading = false }

        do {
            summary = try await CursorAPI.fetchUsageSummary()
            lastUpdated = Date()
            loadError = nil
        } catch let error as CursorAPIError {
            loadError = Self.loadError(from: error)
        } catch let error as TokenProviderError {
            loadError = Self.loadError(from: error)
        } catch {
            loadError = .other(error.localizedDescription)
        }

        // Daily spend, model ranks, and profile tokens are supplementary; failures must not break the main display.
        let cycleStart = billingCycleStartDate
        async let todaySpendResult: Int? = try? await CursorAPI.fetchTodaySpendCents(cycleStart: cycleStart)
        async let profileTokensResult: PublicProfileTokens? = try? await CursorAPI.fetchPublicProfileTokens(periodStart: cycleStart)
        async let modelsResult = Self.fetchModelSpends(cycleStart)

        todaySpendCents = await todaySpendResult
        if let cycleStart,
           Calendar.current.isDate(Date(), inSameDayAs: cycleStart),
           let includedUsed = includedUsedCreditsCents
        {
            todaySpendCents = includedUsed
        }

        topModelSpends = await modelsResult

        if let profileTokens = await profileTokensResult {
            profileHandle = profileTokens.handle
            periodTokenCount = profileTokens.periodTokens
            lifetimeTokenCount = profileTokens.totalTokens
        }
    }

    var hasTokenTotals: Bool {
        periodTokenCount != nil || lifetimeTokenCount != nil
    }

    private static func fetchModelSpends(_ cycleStart: Date?) async -> [UsageMath.ModelSpend] {
        guard let cycleStart else { return [] }
        return (try? await CursorAPI.fetchTopModelSpends(cycleStart: cycleStart)) ?? []
    }

    private static func loadError(from error: CursorAPIError) -> LoadError {
        switch error {
        case .notAuthenticated: .notAuthenticated
        case .invalidResponse: .invalidResponse
        case .httpError(let statusCode): .http(statusCode)
        }
    }

    private static func loadError(from error: TokenProviderError) -> LoadError {
        switch error {
        case .databaseNotFound: .databaseNotFound
        case .tokenNotFound: .tokenNotFound
        case .invalidToken: .invalidToken
        case .keychainDenied: .keychainDenied
        }
    }

    var statusMessages: [String] {
        var seen = Set<String>()
        return [summary?.autoModelSelectedDisplayMessage, summary?.namedModelSelectedDisplayMessage]
            .compactMap { message -> String? in
                let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
                return trimmed
            }
    }

    var teamOnDemand: OnDemandUsage? {
        guard let onDemand = summary?.teamUsage?.onDemand else { return nil }
        guard onDemand.isEnabled || onDemand.usedCents > 0 else { return nil }
        return onDemand
    }

    var timeZoneLabel: String {
        UsageMath.gmtLabel()
    }

    /// Plain-text fallback for the menu bar while data is unavailable.
    var menuBarLabel: String {
        if loadError != nil, summary == nil {
            return "!"
        }
        guard let includedPercentUsed = quotaPercentUsed else {
            return isLoading ? "…" : "!"
        }
        return "\(Int(includedPercentUsed.rounded()))%"
    }

    /// Included-usage color from percent thresholds only. Overspend is a separate red badge.
    var statusColor: Color {
        Self.statusColor(for: quotaPercentUsed)
    }

    var planDisplayName: String {
        summary?.formattedMembershipName ?? "Unknown"
    }

    /// Total included credits consumed so far. `breakdown.total` is used amount, not pool size.
    var includedUsedCreditsCents: Int? {
        summary?.includedUsedCents
    }

    /// Included pool: Composer limit + API limit, or `overall.limit` when the two pools are unknown.
    var includedLimitCreditsCents: Int? {
        summary?.includedLimitCents
    }

    /// Included pool size; alias retained for overspend accounting.
    var totalCreditsCents: Int? {
        includedLimitCreditsCents
    }

    /// Included pool usage percentage, as reported by Cursor.
    var includedPercentUsed: Double? {
        summary?.includedPercentUsed
    }

    /// Menu-bar quota: (Composer used + API used) / (Composer limit + API limit).
    var quotaPercentUsed: Double? {
        summary?.quotaPercent ?? cursorModelsPercentUsed ?? otherModelsPercentUsed
    }

    /// Cursor Models pool (Auto, Composer, Cursor Grok). Percent only — the API has no dollar cap for this pool.
    var cursorModelsPercentUsed: Double? {
        summary?.cursorModelsPercentUsed
    }

    /// Other Models pool (named / third-party).
    var otherModelsPercentUsed: Double? {
        summary?.otherModelsPercentUsed
    }

    var otherModelsLimitCreditsCents: Int? {
        summary?.otherModelsLimitCents
    }

    var otherModelsUsedCreditsCents: Int? {
        summary?.otherModelsUsedCents
    }

    var cursorModelsLimitCreditsCents: Int? {
        summary?.cursorModelsLimitCents
    }

    var cursorModelsUsedCreditsCents: Int? {
        summary?.cursorModelsUsedCents
    }

    var cursorModelsStatusColor: Color {
        Self.statusColor(for: cursorModelsPercentUsed)
    }

    var otherModelsStatusColor: Color {
        Self.statusColor(for: otherModelsPercentUsed)
    }

    var includedStatusColor: Color {
        Self.statusColor(for: includedPercentUsed)
    }

    static func statusColor(for percent: Double?) -> Color {
        guard let percent else { return .secondary }
        if percent >= 90 { return .red }
        if percent >= 70 { return .yellow }
        return .green
    }

    var includedRemainingCreditsCents: Int? {
        guard let includedLimitCreditsCents, let includedUsedCreditsCents else { return nil }
        return max(includedLimitCreditsCents - includedUsedCreditsCents, 0)
    }

    var onDemandEnabled: Bool {
        summary?.resolvedOnDemand?.isEnabled ?? false
    }

    var onDemandUsedCents: Int {
        summary?.resolvedOnDemand?.usedCents ?? 0
    }

    var onDemandLimitCents: Int? {
        summary?.resolvedOnDemand?.limit
    }

    var onDemandRemainingCents: Int? {
        summary?.resolvedOnDemand?.remaining
    }

    /// Usage beyond the included credit pool.
    var includedOverageCents: Int {
        guard let used = includedUsedCreditsCents, let limit = includedLimitCreditsCents else { return 0 }
        return max(used - limit, 0)
    }

    /// Included overage plus any on-demand charges, even if on-demand is now disabled.
    var overspendCents: Int {
        includedOverageCents + onDemandUsedCents
    }

    var hasOverspend: Bool {
        overspendCents > 0
    }

    /// Mon-Fri days between billing cycle start and end.
    var workingDaysInCycle: Int? {
        guard let start = billingCycleStartDate, let end = billingCycleEndDate, start < end else { return nil }
        let calendar = Calendar.current
        var count = 0
        var day = calendar.startOfDay(for: start)
        let lastDay = calendar.startOfDay(for: end)
        while day < lastDay {
            if !calendar.isDateInWeekend(day) {
                count += 1
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return count > 0 ? count : nil
    }

    /// Mon–Fri days left in the cycle from today (inclusive). At least 1.
    var remainingWorkingDaysInCycle: Int? {
        guard let end = billingCycleEndDate else { return nil }
        return UsageMath.remainingWorkingDays(from: Date(), cycleEnd: end)
    }

    /// Fixed: pool ÷ working days. Rebalance (opt-in): lock remaining-at-day-start ÷ remaining working days once per calendar day.
    var dailyBudgetCents: Int? {
        guard let pool = summary?.quotaPoolCents, let workingDaysInCycle else { return nil }
        let defaults = UserDefaults.standard
        let rebalance = defaults.bool(forKey: MenuBarPrefs.rebalanceDailyBudgetKey)
        guard rebalance else {
            if defaults.object(forKey: MenuBarPrefs.rebalanceBudgetDayKey) != nil {
                defaults.removeObject(forKey: MenuBarPrefs.rebalanceBudgetDayKey)
                defaults.removeObject(forKey: MenuBarPrefs.rebalanceBudgetCentsKey)
            }
            return pool / workingDaysInCycle
        }
        let today = UsageMath.dayString(Date(), timeZone: .current)
        if let locked = UsageMath.lockedBudgetCents(
            today: today,
            storedDay: defaults.string(forKey: MenuBarPrefs.rebalanceBudgetDayKey),
            storedCents: defaults.object(forKey: MenuBarPrefs.rebalanceBudgetCentsKey) as? Int
        ) {
            return locked
        }
        guard let used = includedUsedCreditsCents, let remainingDays = remainingWorkingDaysInCycle else {
            return pool / workingDaysInCycle
        }
        let remaining = UsageMath.remainingPoolAtDayStartCents(
            poolCents: pool,
            usedCents: used,
            todaySpendCents: todaySpendCents ?? 0
        )
        let cents = UsageMath.rebalancedDailyBudgetCents(
            remainingCents: remaining,
            remainingWorkingDays: remainingDays
        )
        defaults.set(today, forKey: MenuBarPrefs.rebalanceBudgetDayKey)
        defaults.set(cents, forKey: MenuBarPrefs.rebalanceBudgetCentsKey)
        return cents
    }

    /// Today's spend as a percentage of the daily budget. Can exceed 100%.
    var dailyUtilizationPercent: Double? {
        guard let todaySpendCents, let dailyBudgetCents, dailyBudgetCents > 0 else { return nil }
        return Double(todaySpendCents) / Double(dailyBudgetCents) * 100.0
    }

    var dailyStatusColor: Color {
        guard let dailyUtilizationPercent else { return .secondary }
        if dailyUtilizationPercent > 100 { return .red }
        if dailyUtilizationPercent >= 70 { return .yellow }
        return .green
    }

    var billingCycleEndDate: Date? {
        guard let end = summary?.billingCycleEnd else { return nil }
        return Self.iso8601Formatter.date(from: end)
    }

    var billingCycleStartDate: Date? {
        guard let start = summary?.billingCycleStart else { return nil }
        return Self.iso8601Formatter.date(from: start)
    }

    var daysUntilReset: Int? {
        guard let billingCycleEndDate else { return nil }
        let days = Calendar.current.dateComponents([.day], from: Date(), to: billingCycleEndDate).day ?? 0
        return max(days, 0)
    }

    var billingCycleText: String {
        guard let start = billingCycleStartDate, let end = billingCycleEndDate else {
            return "Billing cycle unavailable"
        }
        let formatter = Self.shortDateFormatter
        return "\(formatter.string(from: start)) – \(formatter.string(from: end))"
    }

    var lastUpdatedText: String {
        guard let lastUpdated else { return "Never" }
        return Self.timeFormatter.string(from: lastUpdated)
    }

    static func formatDollars(cents: Int) -> String {
        let dollars = Double(cents) / 100.0
        return currencyFormatter.string(from: NSNumber(value: dollars)) ?? String(format: "$%.2f", dollars)
    }

    static func formatTokens(_ count: Int) -> String {
        let sign = count < 0 ? "-" : ""
        let value = abs(count)
        if value >= 1_000_000_000 {
            let billions = Double(value) / 1_000_000_000.0
            return sign + String(format: billions >= 10 ? "%.1fB" : "%.2fB", billions)
        }
        if value >= 1_000_000 {
            return sign + String(format: "%.1fM", Double(value) / 1_000_000.0)
        }
        if value >= 1_000 {
            return sign + String(format: "%.1fK", Double(value) / 1_000.0)
        }
        return sign + "\(value)"
    }

    /// Whole-dollar amount for the compact menu bar label.
    static func formatDollarsCompact(cents: Int) -> String {
        let dollars = (Double(cents) / 100.0).rounded()
        return compactCurrencyFormatter.string(from: NSNumber(value: dollars)) ?? String(format: "$%.0f", dollars)
    }

    private func startAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refresh()
            }
        }
    }

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let currencyFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2
        return formatter
    }()

    private static let compactCurrencyFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.currencySymbol = "$"
        formatter.maximumFractionDigits = 0
        formatter.minimumFractionDigits = 0
        return formatter
    }()
}
