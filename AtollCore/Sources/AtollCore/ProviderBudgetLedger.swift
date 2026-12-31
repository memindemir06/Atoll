import Foundation

public struct ProviderSpend: Codable, Hashable, Sendable {
    public var requests: Int
    public var inputTokens: Int
    public var cachedInputTokens: Int
    public var outputTokens: Int
    public var estimatedGBP: Double

    public init(
        requests: Int = 0,
        inputTokens: Int = 0,
        cachedInputTokens: Int = 0,
        outputTokens: Int = 0,
        estimatedGBP: Double = 0
    ) {
        self.requests = requests
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.estimatedGBP = estimatedGBP
    }
}

/// Monthly per-provider token and estimated GBP spend ledger.
/// Automatically rolls over to a clean slate when the UTC calendar month changes.
public struct ProviderBudgetLedger: Codable, Hashable, Sendable {
    public var monthKey: String
    public var requests: Int
    public var inputTokens: Int
    public var cachedInputTokens: Int
    public var outputTokens: Int
    public var estimatedGBP: Double
    public var byProvider: [String: ProviderSpend]

    private static let usdToGBP: Double = 0.80
    private static let vatAndSafetyMargin: Double = 1.20

    public init(
        monthKey: String = ProviderBudgetLedger.monthKey(for: Date()),
        requests: Int = 0,
        inputTokens: Int = 0,
        cachedInputTokens: Int = 0,
        outputTokens: Int = 0,
        estimatedGBP: Double = 0,
        byProvider: [String: ProviderSpend] = [:]
    ) {
        self.monthKey = monthKey
        self.requests = requests
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.estimatedGBP = estimatedGBP
        self.byProvider = byProvider
    }

    public static func empty(for date: Date = Date()) -> ProviderBudgetLedger {
        ProviderBudgetLedger(monthKey: monthKey(for: date))
    }

    public static func monthKey(for date: Date = Date()) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = calendar.dateComponents([.year, .month], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        return String(format: "%04d-%02d", year, month)
    }

    public mutating func rolloverIfNeeded(now: Date = Date()) {
        let current = Self.monthKey(for: now)
        if monthKey != current {
            self = Self.empty(for: now)
        }
    }

    public func effective(at now: Date = Date()) -> ProviderBudgetLedger {
        monthKey == Self.monthKey(for: now) ? self : Self.empty(for: now)
    }

    /// Estimates GBP cost from published per-1M USD token rates × 0.80 (USD→GBP) × 1.20 (VAT/safety).
    /// `cachedInputTokens` is treated as the cached subset of `inputTokens`.
    public static func estimateGBP(
        provider: String,
        model: String,
        inputTokens: Int,
        cachedInputTokens: Int,
        outputTokens: Int
    ) -> Double {
        let normalizedProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedProvider == "custom" || normalizedProvider == "local" {
            return 0
        }

        let safeInput = max(0, inputTokens)
        let safeCached = min(safeInput, max(0, cachedInputTokens))
        let uncachedInput = safeInput - safeCached
        let safeOutput = max(0, outputTokens)

        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rates: (input: Double, cached: Double, output: Double)
        switch normalizedModel {
        case "gpt-6-luna":
            rates = (0.10, 0.01, 0.50)
        case "gemini-2.5-flash-lite":
            rates = (0.10, 0.025, 0.40)
        case "gemini-3.1-flash-lite":
            rates = (0.25, 0.0625, 1.50)
        case "gemini-2.5-flash":
            rates = (0.30, 0.075, 2.50)
        case "gpt-4.1-nano":
            rates = (0.10, 0.025, 0.40)
        case "gpt-4.1-mini":
            rates = (0.40, 0.10, 1.60)
        default:
            // Conservative fallback for unknown cloud models.
            rates = (0.50, 0.125, 2.50)
        }

        let usd = (
            Double(uncachedInput) * rates.input +
            Double(safeCached) * rates.cached +
            Double(safeOutput) * rates.output
        ) / 1_000_000.0

        return usd * usdToGBP * vatAndSafetyMargin
    }

    @discardableResult
    public mutating func record(
        provider: String,
        model: String,
        inputTokens: Int,
        cachedInputTokens: Int = 0,
        outputTokens: Int,
        now: Date = Date()
    ) -> Double {
        rolloverIfNeeded(now: now)

        let key = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let safeInput = max(0, inputTokens)
        let safeCached = min(safeInput, max(0, cachedInputTokens))
        let safeOutput = max(0, outputTokens)
        let cost = Self.estimateGBP(
            provider: key,
            model: model,
            inputTokens: safeInput,
            cachedInputTokens: safeCached,
            outputTokens: safeOutput
        )

        requests += 1
        self.inputTokens += safeInput
        self.cachedInputTokens += safeCached
        self.outputTokens += safeOutput
        estimatedGBP += cost

        var entry = byProvider[key] ?? ProviderSpend()
        entry.requests += 1
        entry.inputTokens += safeInput
        entry.cachedInputTokens += safeCached
        entry.outputTokens += safeOutput
        entry.estimatedGBP += cost
        byProvider[key] = entry

        return cost
    }

    /// Estimates GBP cost for OpenAI audio transcription models from duration in seconds.
    public static func estimateTranscriptionGBP(model: String, durationSeconds: Double) -> Double {
        let safeDuration = max(0, durationSeconds)
        let ratePerMinuteUSD: Double
        switch model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "gpt-4o-transcribe":
            ratePerMinuteUSD = 0.006
        default:
            ratePerMinuteUSD = 0.003
        }
        let usd = (safeDuration / 60.0) * ratePerMinuteUSD
        return usd * usdToGBP * vatAndSafetyMargin
    }

    @discardableResult
    public mutating func recordTranscription(
        model: String,
        durationSeconds: Double,
        now: Date = Date()
    ) -> Double {
        rolloverIfNeeded(now: now)
        let cost = Self.estimateTranscriptionGBP(model: model, durationSeconds: durationSeconds)
        requests += 1
        estimatedGBP += cost
        var entry = byProvider["openai_stt"] ?? ProviderSpend()
        entry.requests += 1
        entry.estimatedGBP += cost
        byProvider["openai_stt"] = entry
        return cost
    }

    /// Returns `true` for local/custom endpoints. For cloud providers, enforces a hard cap.
    public func canSpend(limitGBP: Int, provider: String, now: Date = Date()) -> Bool {
        let key = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key == "custom" || key == "local" {
            return true
        }
        guard limitGBP > 0 else { return false }
        let currentSpend = monthKey == Self.monthKey(for: now) ? estimatedGBP : 0
        return currentSpend < Double(limitGBP)
    }

    public var formattedSpendGBP: String {
        String(format: "£%.2f", estimatedGBP)
    }
}
