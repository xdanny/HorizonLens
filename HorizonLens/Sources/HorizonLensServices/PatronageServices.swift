@preconcurrency import Foundation
import HorizonLensCore
import StoreKit

public enum PatronageProduct: String, CaseIterable, Sendable {
    case threeMonth = "com.horizonlens.app.patronage.3Month"
    case sixMonth = "com.horizonlens.app.patronage.6Month"
    case twelveMonth = "com.horizonlens.app.patronage.12Month"

    public var months: Int {
        switch self {
        case .threeMonth: return 3
        case .sixMonth: return 6
        case .twelveMonth: return 12
        }
    }
}

public struct PatronageTransaction: Equatable, Sendable {
    public let id: UInt64
    public let productID: String
    public let quantity: Int
    public let isVerified: Bool

    public init(id: UInt64, productID: String, quantity: Int = 1, isVerified: Bool = true) {
        self.id = id
        self.productID = productID
        self.quantity = quantity
        self.isVerified = isVerified
    }
}

public enum PatronagePurchaseResult: Equatable, Sendable {
    case purchased(PatronageTransaction)
    case restored
    case cancelled
    case pending
    case unavailable
    case failed(String)
}

@MainActor
public protocol PatronageStore: AnyObject, Sendable {
    func loadProducts() async throws -> Set<String>
    func purchase(_ productID: String) async throws -> PatronagePurchaseResult
    func currentEntitlements() async -> [PatronageTransaction]
    func transactionUpdates() -> AsyncStream<PatronageTransaction>
    func finish(transactionID: UInt64) async
    func sync() async throws
}

@MainActor
public final class StoreKitPatronageStore: PatronageStore {
    private var transactions: [UInt64: Transaction] = [:]

    public init() {}

    public func loadProducts() async throws -> Set<String> {
        let products = try await Product.products(for: PatronageProduct.allCases.map(\.rawValue))
        return Set(products.map(\.id))
    }

    public func purchase(_ productID: String) async throws -> PatronagePurchaseResult {
        guard let product = try await Product.products(for: [productID]).first else {
            return .unavailable
        }
        let result = try await product.purchase()
        switch result {
        case .success(let verification):
            do {
                let transaction = try verification.payloadValue
                transactions[transaction.id] = transaction
                return .purchased(Self.map(transaction))
            } catch {
                return .failed("Transaction verification failed")
            }
        case .userCancelled:
            return .cancelled
        case .pending:
            return .pending
        @unknown default:
            return .unavailable
        }
    }

    public func currentEntitlements() async -> [PatronageTransaction] {
        var result: [PatronageTransaction] = []
        for await transaction in Transaction.currentEntitlements {
            guard let verified = try? transaction.payloadValue else { continue }
            transactions[verified.id] = verified
            result.append(Self.map(verified))
        }
        return result
    }

    public func transactionUpdates() -> AsyncStream<PatronageTransaction> {
        AsyncStream { continuation in
            Task { @MainActor in
                for await transaction in Transaction.updates {
                    guard let verified = try? transaction.payloadValue else { continue }
                    self.transactions[verified.id] = verified
                    continuation.yield(Self.map(verified))
                }
                continuation.finish()
            }
        }
    }

    public func finish(transactionID: UInt64) async {
        guard let transaction = transactions[transactionID] else { return }
        await transaction.finish()
        transactions.removeValue(forKey: transactionID)
    }

    public func sync() async throws {
        try await AppStore.sync()
    }

    private static func map(_ transaction: Transaction) -> PatronageTransaction {
        PatronageTransaction(
            id: transaction.id,
            productID: transaction.productID,
            quantity: transaction.purchasedQuantity,
            isVerified: true
        )
    }
}

@MainActor
public final class PatronageService {
    private let store: any PatronageStore
    private let settings: any SettingsStore
    private var observationTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var stopped = false

    public init(store: any PatronageStore, settings: any SettingsStore) {
        self.store = store
        self.settings = settings
    }

    public func loadProducts() async throws -> Set<String> {
        try await store.loadProducts()
    }

    public func purchase(_ productID: String) async -> PatronagePurchaseResult {
        do {
            let result = try await store.purchase(productID)
            if case .purchased(let transaction) = result {
                await process(transaction)
            }
            return result
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public func restore() async -> PatronagePurchaseResult {
        do {
            try await store.sync()
            let transactions = await store.currentEntitlements()
            for transaction in transactions {
                await process(transaction)
            }
            return .restored
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public func process(_ transaction: PatronageTransaction) async {
        guard !stopped, transaction.isVerified,
              let product = PatronageProduct(rawValue: transaction.productID) else { return }
        let transactionID = String(transaction.id)
        var processed = settings.value(for: .processedPatronageTransactionIDs)
        if processed.contains(transactionID) {
            await store.finish(transactionID: transaction.id)
            return
        }
        let quantity = max(0, transaction.quantity)
        let duration = settings.value(for: .patronageDuration) + product.months * quantity
        processed.append(transactionID)
        processed.sort()
        settings.set(duration, for: .patronageDuration)
        settings.set(processed, for: .processedPatronageTransactionIDs)
        await store.finish(transactionID: transaction.id)
    }

    public func startObserving() {
        observationTask?.cancel()
        stopped = false
        generation &+= 1
        let currentGeneration = generation
        observationTask = Task { @MainActor in
            for await transaction in self.store.transactionUpdates() {
                guard self.generation == currentGeneration, !self.stopped else { return }
                await self.process(transaction)
            }
        }
    }

    public func stop() {
        stopped = true
        generation &+= 1
        observationTask?.cancel()
        observationTask = nil
    }
}
