import SwiftUI

struct BillsView: View {
    @EnvironmentObject private var appState: AppState

    @State private var bills: [BillItem] = []
    @State private var showAdd = false

    var unpaidTotal: Double {
        bills.filter { !$0.isPaid }.reduce(0) { $0 + $1.amount }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Text("Unpaid total")
                    Spacer()
                    Text("$\(unpaidTotal, specifier: "%.2f")")
                        .font(.headline)
                }
            }

            Section("Bills") {
                ForEach(bills) { bill in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(bill.name)
                                .font(.headline)
                            Spacer()
                            Text("$\(bill.amount, specifier: "%.2f")")
                                .bold()
                        }

                        HStack {
                            Text("Due \(DateCodec.shortDate(bill.dueDate))")
                            Spacer()
                            Text(bill.isPaid ? "Paid" : "Unpaid")
                                .foregroundStyle(bill.isPaid ? .green : .orange)
                        }
                        .font(.caption)

                        if !bill.notes.isEmpty {
                            Text(bill.notes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button {
                            appState.db.setBillPaid(id: bill.id, paid: !bill.isPaid)
                            refresh()
                        } label: {
                            Label(bill.isPaid ? "Unpay" : "Pay", systemImage: bill.isPaid ? "arrow.uturn.backward" : "checkmark")
                        }
                        .tint(.green)

                        Button(role: .destructive) {
                            appState.db.deleteBill(id: bill.id)
                            refresh()
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .navigationTitle("Bills")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAdd = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showAdd) {
            AddBillSheet { name, amount, dueDate, frequency, category, notes in
                let id = appState.db.addBill(
                    name: name,
                    amount: amount,
                    dueDate: dueDate,
                    frequency: frequency,
                    category: category,
                    notes: notes
                )
                appState.notifications.scheduleNotification(
                    id: "bill-\(id)",
                    title: "Bill due: \(name)",
                    body: "$\(String(format: "%.2f", amount))",
                    date: dueDate
                )
                _ = appState.calendar.createEvent(title: "Pay \(name)", startDate: dueDate, notes: notes)
                refresh()
            }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        bills = appState.db.fetchBills(isPaid: nil)
    }
}

private struct AddBillSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var amount = ""
    @State private var dueDate = Date()
    @State private var frequency = "monthly"
    @State private var category = ""
    @State private var notes = ""

    let onSave: (String, Double, Date, String, String, String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Bill name", text: $name)
                TextField("Amount", text: $amount)
                    .keyboardType(.decimalPad)
                DatePicker("Due date", selection: $dueDate, displayedComponents: [.date, .hourAndMinute])
                TextField("Frequency", text: $frequency)
                TextField("Category", text: $category)
                TextField("Notes", text: $notes, axis: .vertical)
            }
            .navigationTitle("Add Bill")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let value = Double(amount) ?? 0
                        onSave(name, value, dueDate, frequency, category, notes)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
