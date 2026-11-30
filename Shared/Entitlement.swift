import Foundation

struct Entitlement: Codable, Equatable {
    static let legacyTrialDays = 30
    var firstOpen: Date
    var proStartedAt: Date?
    var purchasedPro = false
    var trialDays: Int

    init(firstOpen: Date, proStartedAt: Date? = nil, purchasedPro: Bool = false, trialDays: Int = 0) {
        self.firstOpen = firstOpen
        self.proStartedAt = proStartedAt
        self.purchasedPro = purchasedPro
        self.trialDays = trialDays
    }

    private enum CodingKeys: String, CodingKey { case firstOpen, proStartedAt, purchasedPro, trialDays }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        firstOpen = try values.decode(Date.self, forKey: .firstOpen)
        proStartedAt = try values.decodeIfPresent(Date.self, forKey: .proStartedAt)
        purchasedPro = try values.decodeIfPresent(Bool.self, forKey: .purchasedPro) ?? false
        trialDays = try values.decodeIfPresent(Int.self, forKey: .trialDays) ?? Self.legacyTrialDays
    }

    var trialStart: Date { proStartedAt ?? firstOpen }
    var trialEnd: Date { trialStart.addingTimeInterval(Double(trialDays) * 86_400) }

    mutating func restoreLegacyTrial(purchasedAt: Date) {
        proStartedAt = trialDays > 0 ? min(trialStart, purchasedAt) : purchasedAt
        trialDays = Self.legacyTrialDays
    }

    func hasPro(at now: Date, free: Bool = Launch.freePeriod) -> Bool {
        free || purchasedPro || (trialDays > 0 && now >= trialStart && now < trialEnd)
    }

    func remainingDays(at now: Date) -> Int {
        guard trialDays > 0, now < trialEnd else { return 0 }
        guard now >= trialStart else { return trialDays }
        return Int(ceil(trialEnd.timeIntervalSince(now) / 86_400))
    }

    var eligibleForWelcomeOffer: Bool { trialDays == 0 && !purchasedPro && !Launch.freePeriod }
}
