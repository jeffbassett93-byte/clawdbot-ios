import SwiftUI

struct TasksView: View {
    @EnvironmentObject private var appState: AppState

    @State private var tasks: [TaskItem] = []
    @State private var showAdd = false

    var body: some View {
        List {
            ForEach(tasks) { task in
                HStack(alignment: .top) {
                    Button {
                        appState.db.setTaskCompleted(id: task.id, completed: task.status != .completed)
                        refresh()
                    } label: {
                        Image(systemName: task.status == .completed ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(task.status == .completed ? .green : .secondary)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(task.title)
                                .font(.headline)
                            if task.priority == .high {
                                Text("HIGH")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(.red.opacity(0.2), in: Capsule())
                            }
                        }

                        if !task.detail.isEmpty {
                            Text(task.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        Text("Due: \(task.dueDate.map(DateCodec.shortDate) ?? "None")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        appState.db.deleteTask(id: task.id)
                        refresh()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("Tasks")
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
            AddTaskSheet { title, detail, priority, dueDate, category in
                let id = appState.db.addTask(title: title, detail: detail, priority: priority, dueDate: dueDate, category: category)
                if let dueDate {
                    appState.notifications.scheduleNotification(
                        id: "task-\(id)",
                        title: "Task due: \(title)",
                        body: detail.isEmpty ? "Task reminder" : detail,
                        date: dueDate
                    )
                    _ = appState.calendar.createEvent(title: "Task: \(title)", startDate: dueDate, notes: detail)
                }
                refresh()
            }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        tasks = appState.db.fetchTasks(status: nil)
    }
}

private struct AddTaskSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var detail = ""
    @State private var priority: TaskPriority = .medium
    @State private var category = ""
    @State private var hasDueDate = false
    @State private var dueDate = Date()

    let onSave: (String, String, TaskPriority, Date?, String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Task") {
                    TextField("Title", text: $title)
                    TextField("Details", text: $detail, axis: .vertical)
                    Picker("Priority", selection: $priority) {
                        ForEach(TaskPriority.allCases) { p in
                            Text(p.rawValue.capitalized).tag(p)
                        }
                    }
                    TextField("Category", text: $category)
                }

                Section("Due Date") {
                    Toggle("Set due date", isOn: $hasDueDate)
                    if hasDueDate {
                        DatePicker("Due", selection: $dueDate, displayedComponents: [.date, .hourAndMinute])
                    }
                }
            }
            .navigationTitle("Add Task")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(title, detail, priority, hasDueDate ? dueDate : nil, category)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
