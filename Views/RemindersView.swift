import SwiftUI

struct RemindersView: View {
    @EnvironmentObject private var appState: AppState

    @State private var reminders: [ReminderItem] = []
    @State private var showAdd = false

    var body: some View {
        List {
            ForEach(reminders) { reminder in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(reminder.title)
                            .font(.headline)
                        Spacer()
                        Text(reminder.isAcknowledged ? "Done" : "Active")
                            .font(.caption)
                            .foregroundStyle(reminder.isAcknowledged ? .green : .orange)
                    }

                    Text(DateCodec.displayDate(reminder.reminderDate))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .swipeActions {
                    Button {
                        appState.db.setReminderAcknowledged(id: reminder.id, acknowledged: !reminder.isAcknowledged)
                        refresh()
                    } label: {
                        Label(reminder.isAcknowledged ? "Activate" : "Acknowledge", systemImage: reminder.isAcknowledged ? "arrow.uturn.backward" : "checkmark")
                    }
                    .tint(.green)

                    Button(role: .destructive) {
                        appState.db.deleteReminder(id: reminder.id)
                        appState.notifications.removeNotification(id: "reminder-\(reminder.id)")
                        refresh()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("Reminders")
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
            AddReminderSheet { title, date in
                let id = appState.db.addReminder(title: title, reminderDate: date)
                appState.notifications.scheduleNotification(
                    id: "reminder-\(id)",
                    title: "Reminder",
                    body: title,
                    date: date
                )
                _ = appState.calendar.createEvent(title: title, startDate: date, notes: "Reminder from Auri")
                refresh()
            }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        reminders = appState.db.fetchReminders(includeAcknowledged: false)
    }
}

private struct AddReminderSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var date = Date()

    let onSave: (String, Date) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Reminder title", text: $title)
                DatePicker("When", selection: $date, displayedComponents: [.date, .hourAndMinute])
            }
            .navigationTitle("Add Reminder")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(title, date)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
