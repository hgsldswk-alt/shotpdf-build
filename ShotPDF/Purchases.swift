import Combine
import Foundation
import Security
import StoreKit

struct PurchaseDisk {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.hgsldswk.shotpdf",
         kSecAttrAccount as String: "entitlement-v1"]
    }

    func load(clock: () -> Date = Date.init) throws -> Entitlement {
        var read = query
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecItemNotFound {
            let now = clock()
            let value = Entitlement(firstOpen: now)
            try save(value)
            return value
        }
        guard status == errSecSuccess, let data = result as? Data else { throw ShotError.storage }
        var value = try JSONDecoder().decode(Entitlement.self, from: data)
        if !Launch.freePeriod && value.trialDays > 0 && value.proStartedAt == nil {
            value.proStartedAt = clock()
            try save(value)
        }
        return value
    }

    func save(_ value: Entitlement) throws {
        let data = try JSONEncoder().encode(value)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ShotError.storage }
        } else if status != errSecSuccess {
            throw ShotError.storage
        }
    }
}

@MainActor
final class Purchases: ObservableObject {
    static let legacyTrialID = "com.hgsldswk.shotpdf.trial"

    @Published private(set) var product: Product?
    @Published private(set) var loading = false
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var problem: String?
    private var listener: Task<Void, Never>?

    static func isLegacyTrial(_ id: String) -> Bool {
        id == legacyTrialID || (id.hasPrefix("com.hgsldswk.shotpdf.") && id.lowercased().contains("trial"))
    }

    func start(accept: @escaping (StoreKit.Transaction) throws -> Void) async {
        guard !Launch.isTesting, !Launch.hostedTests, !Launch.freePeriod, listener == nil else { return }
        listener = Task { [weak self] in
            for await update in StoreKit.Transaction.updates {
                guard let self else { return }
                guard case let .verified(transaction) = update,
                      transaction.productID == Launch.proID || Self.isLegacyTrial(transaction.productID) else { continue }
                do {
                    try accept(transaction)
                    await transaction.finish()
                } catch { self.problem = L.t("error.storage") }
            }
        }
        do {
            if case let .verified(transaction)? = await StoreKit.Transaction.latest(for: Launch.proID) {
                try accept(transaction)
            }
            _ = try await restoreLegacyTransactions(accept: accept)
        } catch { problem = L.t("error.storage") }
    }

    func loadProduct() async {
        guard !Launch.isTesting, !Launch.freePeriod, product == nil, !loading else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            product = try await Product.products(for: [Launch.proID]).first
            if product == nil { problem = L.t("error.store") }
        } catch { problem = L.t("error.store") }
    }

    func buy(accept: (StoreKit.Transaction) throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        notice = nil
        if product == nil { await loadProduct() }
        guard let product else { problem = L.t("error.store"); return }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                try accept(transaction)
                await transaction.finish()
                notice = L.t("purchase.active")
            case .success(.unverified): throw ShotError.store
            case .pending: notice = L.t("purchase.pending")
            case .userCancelled: break
            @unknown default: throw ShotError.store
            }
        } catch { problem = (error as? ShotError ?? .store).localizedDescription }
    }

    func restore(accept: (StoreKit.Transaction) throws -> Void) async {
        guard !busy else { return }
        busy = true
        problem = nil
        notice = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            var restoredPro = false
            if case let .verified(transaction)? = await StoreKit.Transaction.latest(for: Launch.proID) {
                try accept(transaction)
                restoredPro = transaction.revocationDate == nil
            }
            let restoredLegacy = try await restoreLegacyTransactions(accept: accept)
            if restoredPro || restoredLegacy {
                notice = L.t(restoredPro ? "purchase.restored" : "purchase.legacyRestored")
                return
            }
            throw ShotError.noPurchase
        } catch { problem = (error as? ShotError ?? .store).localizedDescription }
    }

    private func restoreLegacyTransactions(accept: (StoreKit.Transaction) throws -> Void) async throws -> Bool {
        var found = false
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case let .verified(transaction) = result, Self.isLegacyTrial(transaction.productID),
                  transaction.revocationDate == nil else { continue }
            try accept(transaction)
            found = true
        }
        return found
    }
}
