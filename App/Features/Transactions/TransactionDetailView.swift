import SwiftUI
import SpendCore

struct TransactionDetailView: View {
    let transaction: SpendCore.Transaction

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var showEdit = false
    @State private var showTransferPicker = false
    @State private var confirmDelete = false
    @State private var errorText: String?
    /// Set before deleting so the view stops reading the model.
    @State private var isRemoved = false

    var body: some View {
        if isRemoved {
            ContentUnavailableView("Transaction removed", systemImage: "trash")
        } else {
            details
        }
    }

    private var details: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    CategoryIcon(category: transaction.category, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(transaction.merchant ?? "Unknown")
                            .font(.title3.bold())
                        Text(transaction.category?.name ?? "Uncategorized")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(transaction.signedAmountText)
                        .font(.title3.bold().monospacedDigit())
                        .foregroundStyle(transaction.amountColor)
                }
                if transaction.isAwaitingReview {
                    Button {
                        run { try editor.approve(transaction) }
                    } label: {
                        Label("Looks right – approve", systemImage: "checkmark.circle")
                    }
                }
            }

            Section("Details") {
                LabeledContent("Type", value: transaction.type.label)
                LabeledContent("Account", value: transaction.account?.displayName ?? "—")
                if let card = transaction.cardLast4, card != transaction.account?.last4 {
                    LabeledContent("Card used", value: "••\(card)")
                }
                LabeledContent("Date") {
                    Text(transaction.occurredAt, format: .dateTime)
                }
                if let original = transaction.originalMerchant, original != transaction.merchant {
                    LabeledContent("Bank's merchant text", value: original)
                }
                if let note = transaction.note {
                    LabeledContent("Note", value: note)
                }
                if let balance = transaction.balanceAfter {
                    LabeledContent("Balance after", value: AmountFormatter.string(balance, currency: transaction.currency))
                }
                LabeledContent("Source", value: transaction.source.rawValue.capitalized)
                LabeledContent("Confidence") {
                    HStack(spacing: 6) {
                        Text(transaction.confidence, format: .percent.precision(.fractionLength(0)))
                        if transaction.isAwaitingReview {
                            ReviewBadge()
                        }
                    }
                }
            }

            transferSection

            if let raw = transaction.rawMessage {
                Section("Original SMS") {
                    Text(raw.body)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                    LabeledContent("Sender", value: raw.sender ?? "—")
                    LabeledContent("Received") {
                        Text(raw.receivedAt, format: .dateTime)
                    }
                }
            }

            Section {
                if transaction.rawMessage != nil {
                    Button("Not a transaction", role: .destructive) {
                        remove(markNotATransaction: true)
                    }
                }
                Button("Delete transaction", role: .destructive) {
                    confirmDelete = true
                }
            } footer: {
                if transaction.rawMessage != nil {
                    Text("“Not a transaction” removes it and keeps the SMS in Messages as ignored.")
                }
            }
        }
        .navigationTitle(transaction.merchant ?? "Transaction")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Edit") { showEdit = true }
        }
        .sheet(isPresented: $showTransferPicker) {
            NavigationStack {
                TransferAccountPicker(transaction: transaction)
            }
        }
        .sheet(isPresented: $showEdit) {
            NavigationStack {
                TransactionFormView(mode: .edit(transaction))
            }
        }
        .confirmationDialog("Delete this transaction?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { remove(markNotATransaction: false) }
        }
        .errorAlert($errorText)
    }

    private var editor: TransactionEditor { TransactionEditor(context: context) }

    @ViewBuilder
    private var transferSection: some View {
        if transaction.isTransfer {
            let peer = try? TransferService.peer(of: transaction, in: context)
            Section {
                if let peer {
                    NavigationLink {
                        TransactionDetailView(transaction: peer)
                    } label: {
                        LabeledContent(transaction.type == .transfer ? "To" : "From",
                                       value: peer.account?.displayName ?? "—")
                    }
                    if peer.isTransferCounterpart || transaction.isTransferCounterpart {
                        Text("That bank sent no SMS, so SpendSense added this side. It's replaced automatically if the SMS arrives.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Not a transfer", role: .destructive) { unlinkTransfer() }
            } header: {
                Text("Transfer between your accounts")
            } footer: {
                Text("Transfers aren't counted as spending or income; both accounts' balances include them.")
            }
        } else if TransferService.direction(of: transaction.type) != nil, transaction.account != nil {
            Section {
                Button {
                    showTransferPicker = true
                } label: {
                    Label("Transfer between my accounts…", systemImage: "arrow.left.arrow.right")
                }
            } footer: {
                Text("Use this when the money moved to or from another of your accounts, so it isn't counted as spending or income and both balances update.")
            }
        }
    }

    private func unlinkTransfer() {
        // Unlinking deletes a side the app created; stop reading it first if that's the one shown.
        let removesThis = transaction.isTransferCounterpart
        if removesThis { isRemoved = true }
        do {
            try editor.unlinkTransfer(transaction)
            AppEvents.dataChanged()
            if removesThis { dismiss() }
        } catch {
            isRemoved = false
            errorText = error.localizedDescription
        }
    }

    private func remove(markNotATransaction: Bool) {
        let target = transaction
        isRemoved = true
        do {
            if markNotATransaction {
                try editor.markNotATransaction(target)
            } else {
                try editor.delete(target)
            }
            dismiss()
        } catch {
            isRemoved = false
            errorText = error.localizedDescription
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action() } catch { errorText = error.localizedDescription }
    }
}
