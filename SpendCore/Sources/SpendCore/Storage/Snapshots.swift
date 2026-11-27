import Foundation

/// Sendable, read-only copies of persisted models, safe to hand across actors (tests, diagnostics).
public struct RawMessageSnapshot: Sendable, Equatable {
    public let id: UUID
    public let body: String
    public let sender: String?
    public let receivedAt: Date
    public let source: TransactionSource
    public let status: MessageStatus
    public let failureReason: String?
    public let parserVersion: Int
    public let transactionID: UUID?

    init(_ message: RawMessage) {
        id = message.id
        body = message.body
        sender = message.sender
        receivedAt = message.receivedAt
        source = message.source
        status = message.status
        failureReason = message.failureReason
        parserVersion = message.parserVersion
        transactionID = message.transaction?.id
    }
}

public struct TransactionSnapshot: Sendable, Equatable {
    public let id: UUID
    public let amount: Decimal
    public let currency: String
    public let type: TransactionType
    public let merchant: String?
    public let occurredAt: Date
    public let balanceAfter: Decimal?
    public let confidence: Double
    public let source: TransactionSource
    public let bankName: String?
    public let last4: String?
    public let accountDisplayName: String?
    public let accountKind: AccountKind?
    public let rawMessageID: UUID?
    public let originalMerchant: String?
    public let categoryName: String?
    public let categorySystemKey: String?
    public let isReviewed: Bool
    public let note: String?
    public let cardLast4: String?
    public let transferPeerID: UUID?
    public let isTransferCounterpart: Bool

    init(_ transaction: Transaction) {
        id = transaction.id
        amount = transaction.amount
        currency = transaction.currency
        type = transaction.type
        merchant = transaction.merchant
        occurredAt = transaction.occurredAt
        balanceAfter = transaction.balanceAfter
        confidence = transaction.confidence
        source = transaction.source
        bankName = transaction.account?.bankName
        last4 = transaction.account?.last4
        accountDisplayName = transaction.account?.displayName
        accountKind = transaction.account?.kind
        rawMessageID = transaction.rawMessage?.id
        originalMerchant = transaction.originalMerchant
        categoryName = transaction.category?.name
        categorySystemKey = transaction.category?.systemKey
        isReviewed = transaction.isReviewed
        note = transaction.note
        cardLast4 = transaction.cardLast4
        transferPeerID = transaction.transferPeerID
        isTransferCounterpart = transaction.isTransferCounterpart
    }
}

public struct AccountSnapshot: Sendable, Equatable {
    public let id: UUID
    public let bankName: String
    public let last4: String?
    public let displayName: String
    public let kind: AccountKind
    public let transactionCount: Int
    public let mergedKeys: [String]
    public let balance: AccountBalance

    init(_ account: Account) {
        id = account.id
        bankName = account.bankName
        last4 = account.last4
        displayName = account.displayName
        kind = account.kind
        transactionCount = account.transactions.count
        mergedKeys = account.mergedKeys
        balance = account.balance
    }
}

extension TransactionFact {
    public init(_ transaction: Transaction) {
        self.init(
            amount: transaction.amount,
            currency: transaction.currency,
            type: transaction.type,
            occurredAt: transaction.occurredAt,
            merchant: transaction.merchant,
            categoryID: transaction.category?.id,
            categoryName: transaction.category?.name ?? "Uncategorized",
            categorySymbol: transaction.category?.symbol ?? "questionmark",
            categoryColorHex: transaction.category?.colorHex ?? "#8E8E93",
            excludedFromSpending: transaction.category?.excludedFromSpending ?? false
        )
    }
}
