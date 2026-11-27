import Foundation
import SwiftData

/// Transfers between the user's own accounts: money leaves account A (debit) and arrives in account B (credit).
///
/// Paired transactions point at each other through `transferPeerID`. The outgoing side becomes `.transfer`
/// (still reduces A's balance, not counted as spending); the incoming side stays `.credit` (still increases B's
/// balance). Both get the Transfers category, which is excluded from spending and income.
public enum TransferService {
    /// How far apart the two SMS of one transfer may be to pair them automatically.
    public static let autoPairWindow: TimeInterval = 3 * 3_600
    /// How far apart they may be when the user marks a transfer by hand.
    public static let manualPairWindow: TimeInterval = 3 * 86_400

    public enum Direction: Sendable, Equatable {
        case outgoing, incoming
    }

    /// Debits (and already-marked transfers) send money out; credits bring it in. Refunds and unknowns never pair.
    public static func direction(of type: TransactionType) -> Direction? {
        switch type {
        case .debit, .transfer: .outgoing
        case .credit: .incoming
        case .refund, .unknown: nil
        }
    }

    /// Called at ingest (before saving): pairs `transaction` with the opposite side on another account — same amount
    /// and currency, within `autoPairWindow` — preferring the closest in time. An unpaired candidate wins; otherwise a
    /// hand-made counterpart (`isTransferCounterpart`) is replaced by this real SMS. Returns the peer, if any.
    @discardableResult
    public static func autoPair(_ transaction: Transaction, in context: ModelContext) throws -> Transaction? {
        guard let peer = try bestCounterpart(for: transaction, window: autoPairWindow, onAccount: nil, in: context)
        else { return nil }
        try link(transaction, peer, in: context)
        return peer
    }

    /// Pairs two transactions as one transfer (either order). Replaces any hand-made counterpart they had.
    public static func link(_ first: Transaction, _ second: Transaction, in context: ModelContext) throws {
        guard let firstDirection = direction(of: first.type),
              let secondDirection = direction(of: second.type),
              firstDirection != secondDirection
        else { return }
        for transaction in [first, second] {
            try removeCounterpart(of: transaction, keeping: [first.id, second.id], in: context)
        }
        let outgoing = firstDirection == .outgoing ? first : second
        let incoming = firstDirection == .outgoing ? second : first
        outgoing.type = .transfer
        outgoing.transferPeerID = incoming.id
        incoming.transferPeerID = outgoing.id

        let transfers = try CategoryService.ensureDefaultCategories(in: context)
            .first { $0.systemKey == DefaultCategories.transfers }
        for side in [outgoing, incoming] where !side.categoryIsManual {
            side.category = transfers
        }
    }

    /// Undoes a transfer: the outgoing side becomes a debit again, categories are re-resolved, and a hand-made
    /// counterpart is deleted.
    public static func unlink(_ transaction: Transaction, in context: ModelContext) throws {
        let peer = try self.peer(of: transaction, in: context)
        for side in [transaction, peer].compactMap({ $0 }) {
            side.transferPeerID = nil
            if side.type == .transfer { side.type = .debit }
        }
        for side in [transaction, peer].compactMap({ $0 }) {
            if side.isTransferCounterpart {
                context.delete(side)
            } else if !side.categoryIsManual {
                side.category = try CategoryService.resolve(
                    merchant: side.originalMerchant ?? side.merchant, type: side.type, in: context
                ).category
            }
        }
    }

    public static func peer(of transaction: Transaction, in context: ModelContext) throws -> Transaction? {
        guard let peerID = transaction.transferPeerID else { return nil }
        var descriptor = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == peerID })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// The best opposite-side candidate for `transaction`, optionally restricted to one account.
    static func bestCounterpart(
        for transaction: Transaction,
        window: TimeInterval,
        onAccount accountID: UUID?,
        in context: ModelContext
    ) throws -> Transaction? {
        guard !transaction.isTransferCounterpart,
              transaction.transferPeerID == nil,
              let wanted = direction(of: transaction.type),
              let ownAccountID = transaction.account?.id
        else { return nil }

        let amount = transaction.amount
        let lower = transaction.occurredAt.addingTimeInterval(-window)
        let upper = transaction.occurredAt.addingTimeInterval(window)
        let candidates = try context.fetch(FetchDescriptor<Transaction>(
            predicate: #Predicate { $0.occurredAt >= lower && $0.occurredAt <= upper }
        ))

        var best: Transaction?
        var bestScore = Double.infinity
        for candidate in candidates {
            guard candidate.id != transaction.id,
                  !candidate.isTransferCounterpart,
                  candidate.amount == amount,
                  candidate.currency == transaction.currency,
                  let candidateAccountID = candidate.account?.id,
                  candidateAccountID != ownAccountID,
                  accountID == nil || candidateAccountID == accountID,
                  let direction = direction(of: candidate.type),
                  direction != wanted
            else { continue }

            // Already paired: only take it over from a hand-made counterpart.
            if let peerID = candidate.transferPeerID {
                let existingPeer: Transaction? = try candidates.first { $0.id == peerID } ?? peer(of: candidate, in: context)
                guard existingPeer?.isTransferCounterpart == true else { continue }
            }
            var score = abs(candidate.occurredAt.timeIntervalSince(transaction.occurredAt))
            if candidate.transferPeerID != nil { score += window } // prefer unpaired candidates
            if score < bestScore {
                best = candidate
                bestScore = score
            }
        }
        return best
    }

    /// Deletes `transaction`'s hand-made counterpart (unless it's one of `keeping`).
    private static func removeCounterpart(of transaction: Transaction, keeping: [UUID], in context: ModelContext) throws {
        guard let peer = try peer(of: transaction, in: context), !keeping.contains(peer.id) else { return }
        transaction.transferPeerID = nil
        if peer.isTransferCounterpart {
            context.delete(peer)
        } else {
            peer.transferPeerID = nil
            if peer.type == .transfer { peer.type = .debit }
        }
    }
}
