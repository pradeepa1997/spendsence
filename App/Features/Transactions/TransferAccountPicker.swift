import SwiftData
import SwiftUI
import SpendCore

/// Picks the other account of a transfer between the user's own accounts.
struct TransferAccountPicker: View {
    let transaction: SpendCore.Transaction

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \Account.displayName)
    private var accounts: [Account]

    @State private var errorText: String?

    var body: some View {
        let isOutgoing = TransferService.direction(of: transaction.type) == .outgoing
        let candidates = accounts.filter { $0.id != transaction.account?.id && !$0.isHidden }

        List {
            Section {
                ForEach(candidates) { account in
                    Button {
                        pick(account)
                    } label: {
                        HStack(spacing: 12) {
                            AccountIcon(kind: account.kind, size: 28)
                            Text(account.displayName)
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(BalanceText.primary(account.balance))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text(isOutgoing ? "The money went to" : "The money came from")
            } footer: {
                Text("If that account's bank also sent an SMS for this transfer, the two are linked. Otherwise SpendSense adds the other side so that account's balance updates too.")
            }
        }
        .overlay {
            if candidates.isEmpty {
                ContentUnavailableView(
                    "No other accounts",
                    systemImage: "building.columns",
                    description: Text("Accounts appear when their bank sends an SMS. Cash appears after a manual entry.")
                )
            }
        }
        .navigationTitle("Transfer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
        .errorAlert($errorText)
    }

    private func pick(_ account: Account) {
        do {
            try TransactionEditor(context: context).markAsTransfer(transaction, otherAccount: account)
            AppEvents.dataChanged()
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
