import Foundation
import SwiftData
import Testing
@testable import SpendCore

@Suite("Transfers between own accounts and linked cards")
@MainActor
struct TransferAndCardTests {
    let t0 = ISO8601DateFormatter().date(from: "2026-11-14T18:00:00Z") ?? .now

    // HNB account → Seylan account, LKR 5,000 (anonymized real formats). Both SMS carry an explicit local time,
    // so the 2½-minute gap is the same in every time zone.
    let hnbOut = "LKR 5,000.00 debited from Ac No:11202XXXXX21 on 14/11/26 10:00:05 Reason:CEFT-TRANSFER Bal:LKR 681.85"
    let seylanIn = "Your Account 1220****7310 was credited by LKR 5,000.00 CEFT TRANSFER on 14/11/2026 10:02:30 AM. Avl bal 12,323.42"

    func setUp() throws -> (ModelContainer, IngestionService, TransactionStore, TransactionEditor) {
        let container = try StoreFactory.makeContainer(inMemory: true)
        let service = IngestionService(containerResult: .success(container))
        guard let store = service.store else { throw TestSupport.TestError.noStore }
        return (container, service, store, TransactionEditor(context: container.mainContext))
    }

    func transaction(_ id: UUID?, in container: ModelContainer) throws -> SpendCore.Transaction {
        let all = try container.mainContext.fetch(FetchDescriptor<SpendCore.Transaction>())
        return try #require(all.first { $0.id == id })
    }

    func account(_ bank: String, in container: ModelContainer) throws -> Account {
        let all = try container.mainContext.fetch(FetchDescriptor<Account>())
        return try #require(all.first { $0.bankName == bank })
    }

    // MARK: Automatic pairing

    @Test func outgoingAndIncomingSMSArePairedAsATransfer() async throws {
        let (container, service, store, _) = try setUp()
        let out = await service.ingest(body: hnbOut, sender: "HNB", receivedAt: t0)
        let into = await service.ingest(body: seylanIn, sender: "SEYLAN", receivedAt: t0.addingTimeInterval(150))

        let snapshots = try await store.transactionSnapshots()
        let outgoing = try #require(snapshots.first { $0.id == out.transactionID })
        let incoming = try #require(snapshots.first { $0.id == into.transactionID })
        #expect(outgoing.type == .transfer)
        #expect(incoming.type == .credit)
        #expect(outgoing.transferPeerID == incoming.id)
        #expect(incoming.transferPeerID == outgoing.id)
        #expect(outgoing.categorySystemKey == DefaultCategories.transfers)
        #expect(incoming.categorySystemKey == DefaultCategories.transfers)

        // Not spending, not income; both balances follow their SMS.
        let summary = try #require(await service.monthlySummary(containing: t0))
        #expect(summary.totalSpent == 0)
        #expect(summary.totalIncome == 0)
        #expect(try account("HNB", in: container).balance.value == Decimal(string: "681.85"))
        #expect(try account("Seylan", in: container).balance.value == Decimal(string: "12323.42"))
    }

    /// Real-world case: moving money between two DFCC accounts with the mobile app. Both SMS carry only a date,
    /// so they take the time they arrived; they arrive seconds apart.
    @Test func transferBetweenTwoAccountsAtTheSameBank() async throws {
        let (container, service, store, _) = try setUp()
        let out = await service.ingest(
            body: "Your A/C No: ********6612 is debited with LKR3,000.00 on 14 NOV 2026 ref: Transfer Debit. Your bal is LKR46,076.99. If unauthorized call 0112350035",
            sender: "DFCC", receivedAt: t0
        )
        let into = await service.ingest(
            body: "Your A/C No: ********3384 is credited with LKR3,000.00 on 14 NOV 2026 ref: Transfer Credit-MobileBanking. Your bal is LKR2,951.08. If unauthorized call 0112350035",
            sender: "DFCC", receivedAt: t0.addingTimeInterval(40)
        )
        // Same bank, same amount, seconds apart, but different accounts: not a duplicate.
        #expect(out.status == .parsed)
        #expect(into.status == .parsed)

        let snapshots = try await store.transactionSnapshots()
        let outgoing = try #require(snapshots.first { $0.id == out.transactionID })
        let incoming = try #require(snapshots.first { $0.id == into.transactionID })
        #expect(outgoing.transferPeerID == incoming.id)
        #expect(outgoing.type == .transfer)
        #expect(incoming.categorySystemKey == DefaultCategories.transfers)

        let summary = try #require(await service.monthlySummary(containing: t0))
        #expect(summary.totalSpent == 0)
        #expect(summary.totalIncome == 0)

        let accounts = try container.mainContext.fetch(FetchDescriptor<Account>())
        #expect(accounts.count == 2)
        #expect(accounts.first { $0.last4 == "6612" }?.balance.value == Decimal(string: "46076.99"))
        #expect(accounts.first { $0.last4 == "3384" }?.balance.value == Decimal(string: "2951.08"))
        #expect(accounts.allSatisfy { $0.kind == .bankAccount })
    }

    @Test func differentAmountsOrSameAccountDontPair() async throws {
        let (_, service, store, _) = try setUp()
        _ = await service.ingest(body: hnbOut, sender: "HNB", receivedAt: t0)
        _ = await service.ingest(
            body: "Your Account 1220****7310 was credited by LKR 4,999.00 CEFT TRANSFER on 14/11/2026 10:02:30 AM. Avl bal 12,322.42",
            sender: "SEYLAN", receivedAt: t0
        )
        // The same amount coming back into the same HNB account isn't a transfer between two accounts.
        _ = await service.ingest(
            body: "LKR 5,000.00 credited to Ac No:11202XXXXX21 on 14/11/26 10:10:00 Reason:SALARY Bal:LKR 5,681.85",
            sender: "HNB", receivedAt: t0
        )
        #expect(try await store.transactionSnapshots().allSatisfy { $0.transferPeerID == nil })
    }

    @Test func farApartDontPairAutomatically() async throws {
        let (_, service, store, _) = try setUp()
        _ = await service.ingest(body: hnbOut, sender: "HNB", receivedAt: t0)
        _ = await service.ingest(
            body: "Your Account 1220****7310 was credited by LKR 5,000.00 CEFT TRANSFER on 14/11/2026 06:30:00 PM. Avl bal 12,323.42",
            sender: "SEYLAN", receivedAt: t0
        )
        #expect(try await store.transactionSnapshots().allSatisfy { $0.transferPeerID == nil })
    }

    // MARK: Manual transfers

    @Test func markingATransferCreatesTheOtherSideWhenNoSMSArrives() async throws {
        let (container, service, store, editor) = try setUp()
        let out = await service.ingest(body: hnbOut, sender: "HNB", receivedAt: t0)
        // A wallet the user tracks by hand (no SMS): opening balance set two days before.
        let opening = try editor.addManual(TransactionDraft(amount: 1, type: .credit, merchant: "Opening",
                                                            occurredAt: t0.addingTimeInterval(-3 * 86_400)))
        let wallet = try #require(opening.account)
        try editor.setBalance(wallet, to: 20_000, at: t0.addingTimeInterval(-2 * 86_400))

        let outgoing = try transaction(out.transactionID, in: container)
        let peer = try editor.markAsTransfer(outgoing, otherAccount: wallet)
        #expect(peer.isTransferCounterpart)
        #expect(peer.type == .credit)
        #expect(peer.account?.id == wallet.id)
        #expect(outgoing.type == .transfer)
        #expect(wallet.balance.value == 25_000)
        #expect(wallet.balance.isEstimated)

        let summary = try #require(await service.monthlySummary(containing: t0))
        #expect(summary.totalSpent == 0)

        // Unlinking deletes the app-made side and turns the debit back into an expense.
        try editor.unlinkTransfer(outgoing)
        #expect(outgoing.type == .debit)
        #expect(outgoing.transferPeerID == nil)
        #expect(try await store.transactionSnapshots().contains { $0.isTransferCounterpart } == false)
    }

    @Test func lateSMSReplacesTheHandMadeSide() async throws {
        let (container, service, store, editor) = try setUp()
        // An earlier Seylan SMS creates the Seylan account.
        _ = await service.ingest(
            body: "Your Account 1220****7310 was credited by LKR 300.00 INTEREST on 13/11/2026 09:00:00 AM. Avl bal 7,323.42",
            sender: "SEYLAN", receivedAt: t0
        )
        let out = await service.ingest(body: hnbOut, sender: "HNB", receivedAt: t0)
        let outgoing = try transaction(out.transactionID, in: container)
        try editor.markAsTransfer(outgoing, otherAccount: try account("Seylan", in: container))
        #expect(try await store.transactionSnapshots().filter(\.isTransferCounterpart).count == 1)

        // Seylan's SMS for the same transfer arrives: it replaces the hand-made side instead of being a duplicate.
        let into = await service.ingest(body: seylanIn, sender: "SEYLAN", receivedAt: t0)
        #expect(into.status == .parsed)
        let snapshots = try await store.transactionSnapshots()
        #expect(snapshots.filter(\.isTransferCounterpart).isEmpty)
        #expect(snapshots.first { $0.id == out.transactionID }?.transferPeerID == into.transactionID)
    }

    @Test func transferValidation() async throws {
        let (container, service, _, editor) = try setUp()
        let out = await service.ingest(body: hnbOut, sender: "HNB", receivedAt: t0)
        let outgoing = try transaction(out.transactionID, in: container)
        #expect(throws: EditorError.sameAccountTransfer) {
            try editor.markAsTransfer(outgoing, otherAccount: try account("HNB", in: container))
        }
    }

    @Test func deletingOneSideUnlinksTheOther() async throws {
        let (container, service, _, editor) = try setUp()
        let out = await service.ingest(body: hnbOut, sender: "HNB", receivedAt: t0)
        let into = await service.ingest(body: seylanIn, sender: "SEYLAN", receivedAt: t0)
        try editor.delete(try transaction(out.transactionID, in: container))
        let incoming = try transaction(into.transactionID, in: container)
        #expect(incoming.transferPeerID == nil)
        #expect(incoming.category?.systemKey == DefaultCategories.income)
    }

    // MARK: Supplementary cards

    @Test func supplementaryCardLinkedToMainCardSharesOneAccount() async throws {
        let (container, service, store, editor) = try setUp()
        let main = "ALERT CR CARD: Livon Pharmacy CARD**3141 DEBITED LKR 4,452.56 ON (14/NOV/2026 17:46) AUTHCODE 902114 AVBAL LKR 52,136.34"
        let supplementary = "ALERT CR CARD: Keells Super CARD**7702 DEBITED LKR 1,000.00 ON (14/NOV/2026 18:10) AUTHCODE 902200 AVBAL LKR 51,136.34"
        _ = await service.ingest(body: main, sender: "DFCC", receivedAt: t0)
        _ = await service.ingest(body: supplementary, sender: "DFCC", receivedAt: t0)
        #expect(try await store.accountCount() == 2)

        let accounts = try container.mainContext.fetch(FetchDescriptor<Account>())
        let mainAccount = try #require(accounts.first { $0.last4 == "3141" })
        let suppAccount = try #require(accounts.first { $0.last4 == "7702" })
        try editor.merge(suppAccount, into: mainAccount)
        #expect(mainAccount.linkedEndings == ["7702"])

        // Later SMS from either card land in the one account; the latest AVBAL is the shared available credit.
        _ = await service.ingest(
            body: "ALERT CR CARD: PickMe CARD**7702 DEBITED LKR 500.00 ON (14/NOV/2026 19:00) AUTHCODE 902300 AVBAL LKR 50,636.34",
            sender: "DFCC", receivedAt: t0
        )
        let snapshots = try await store.accountSnapshots()
        #expect(snapshots.count == 1)
        #expect(snapshots.first?.transactionCount == 3)
        #expect(snapshots.first?.balance.value == Decimal(string: "50636.34"))
        // Each transaction still knows which card was used.
        let cards = Set(try await store.transactionSnapshots().compactMap(\.cardLast4))
        #expect(cards == ["3141", "7702"])
    }
}
