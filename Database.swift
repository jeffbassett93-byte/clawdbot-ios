import Foundation
import SQLite3

final class ClawdDatabase {
    static let shared = ClawdDatabase()

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "clawdbot.sqlite.queue")

    private init() {}

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    func initializeIfNeeded() {
        queue.sync {
            openIfNeeded()
            createTables()
            seedDefaultProfile()
        }
    }

    // MARK: - Tasks

    @discardableResult
    func addTask(title: String, detail: String, priority: TaskPriority, dueDate: Date?, category: String) -> Int64 {
        queue.sync {
            openIfNeeded()
            let sql = """
            INSERT INTO tasks (title, description, priority, status, due_date, created_at, category)
            VALUES (?, ?, ?, 'pending', ?, ?, ?)
            """
            guard let stmt = prepare(sql) else { return 0 }
            defer { sqlite3_finalize(stmt) }

            bindText(title, to: 1, in: stmt)
            bindText(detail, to: 2, in: stmt)
            bindText(priority.rawValue, to: 3, in: stmt)
            bindText(DateCodec.toString(dueDate), to: 4, in: stmt)
            bindText(DateCodec.toString(Date()), to: 5, in: stmt)
            bindText(category, to: 6, in: stmt)

            guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func fetchTasks(status: TaskStatus? = nil) -> [TaskItem] {
        queue.sync {
            openIfNeeded()
            var sql = """
            SELECT id, title, description, priority, status, due_date, category, created_at, completed_at
            FROM tasks
            """
            if status != nil {
                sql += " WHERE status = ?"
            }
            sql += " ORDER BY CASE priority WHEN 'high' THEN 1 WHEN 'medium' THEN 2 ELSE 3 END, due_date"

            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }

            if let status {
                bindText(status.rawValue, to: 1, in: stmt)
            }

            var rows: [TaskItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let row = TaskItem(
                    id: sqlite3_column_int64(stmt, 0),
                    title: readText(stmt, index: 1),
                    detail: readText(stmt, index: 2),
                    priority: TaskPriority(rawValue: readText(stmt, index: 3)) ?? .medium,
                    status: TaskStatus(rawValue: readText(stmt, index: 4)) ?? .pending,
                    dueDate: DateCodec.fromString(readOptionalText(stmt, index: 5)),
                    category: readText(stmt, index: 6),
                    createdAt: DateCodec.fromString(readOptionalText(stmt, index: 7)) ?? Date(),
                    completedAt: DateCodec.fromString(readOptionalText(stmt, index: 8))
                )
                rows.append(row)
            }
            return rows
        }
    }

    func setTaskCompleted(id: Int64, completed: Bool) {
        queue.sync {
            openIfNeeded()
            let sql = """
            UPDATE tasks
            SET status = ?, completed_at = ?
            WHERE id = ?
            """
            guard let stmt = prepare(sql) else { return }
            defer { sqlite3_finalize(stmt) }

            bindText(completed ? "completed" : "pending", to: 1, in: stmt)
            bindText(completed ? DateCodec.toString(Date()) : nil, to: 2, in: stmt)
            sqlite3_bind_int64(stmt, 3, id)

            sqlite3_step(stmt)
        }
    }

    func deleteTask(id: Int64) {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("DELETE FROM tasks WHERE id = ?") else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }

    // MARK: - Bills

    @discardableResult
    func addBill(name: String, amount: Double, dueDate: Date, frequency: String, category: String, notes: String) -> Int64 {
        queue.sync {
            openIfNeeded()
            let sql = """
            INSERT INTO bills (name, amount, due_date, frequency, category, is_paid, notes, created_at)
            VALUES (?, ?, ?, ?, ?, 0, ?, ?)
            """
            guard let stmt = prepare(sql) else { return 0 }
            defer { sqlite3_finalize(stmt) }

            bindText(name, to: 1, in: stmt)
            sqlite3_bind_double(stmt, 2, amount)
            bindText(DateCodec.toString(dueDate), to: 3, in: stmt)
            bindText(frequency, to: 4, in: stmt)
            bindText(category, to: 5, in: stmt)
            bindText(notes, to: 6, in: stmt)
            bindText(DateCodec.toString(Date()), to: 7, in: stmt)

            guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func fetchBills(isPaid: Bool? = nil) -> [BillItem] {
        queue.sync {
            openIfNeeded()
            var sql = """
            SELECT id, name, amount, due_date, frequency, category, is_paid, paid_date, notes, created_at
            FROM bills
            """
            if isPaid != nil {
                sql += " WHERE is_paid = ?"
            }
            sql += " ORDER BY due_date"

            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }

            if let isPaid {
                sqlite3_bind_int(stmt, 1, isPaid ? 1 : 0)
            }

            var rows: [BillItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let row = BillItem(
                    id: sqlite3_column_int64(stmt, 0),
                    name: readText(stmt, index: 1),
                    amount: sqlite3_column_double(stmt, 2),
                    dueDate: DateCodec.fromString(readOptionalText(stmt, index: 3)) ?? Date(),
                    frequency: readText(stmt, index: 4),
                    category: readText(stmt, index: 5),
                    isPaid: sqlite3_column_int(stmt, 6) == 1,
                    paidDate: DateCodec.fromString(readOptionalText(stmt, index: 7)),
                    notes: readText(stmt, index: 8),
                    createdAt: DateCodec.fromString(readOptionalText(stmt, index: 9)) ?? Date()
                )
                rows.append(row)
            }
            return rows
        }
    }

    func setBillPaid(id: Int64, paid: Bool) {
        queue.sync {
            openIfNeeded()
            let sql = "UPDATE bills SET is_paid = ?, paid_date = ? WHERE id = ?"
            guard let stmt = prepare(sql) else { return }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int(stmt, 1, paid ? 1 : 0)
            bindText(paid ? DateCodec.toString(Date()) : nil, to: 2, in: stmt)
            sqlite3_bind_int64(stmt, 3, id)
            sqlite3_step(stmt)
        }
    }

    func deleteBill(id: Int64) {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("DELETE FROM bills WHERE id = ?") else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }

    func upcomingBills(withinDays days: Int) -> [BillItem] {
        let now = Date()
        let upper = Calendar.current.date(byAdding: .day, value: days, to: now) ?? now
        return fetchBills(isPaid: false).filter { $0.dueDate >= now && $0.dueDate <= upper }
    }

    // MARK: - Reminders

    @discardableResult
    func addReminder(title: String, reminderDate: Date, relatedType: String = "", relatedID: Int64? = nil) -> Int64 {
        queue.sync {
            openIfNeeded()
            let sql = """
            INSERT INTO reminders (title, reminder_date, is_acknowledged, related_type, related_id, created_at)
            VALUES (?, ?, 0, ?, ?, ?)
            """
            guard let stmt = prepare(sql) else { return 0 }
            defer { sqlite3_finalize(stmt) }

            bindText(title, to: 1, in: stmt)
            bindText(DateCodec.toString(reminderDate), to: 2, in: stmt)
            bindText(relatedType, to: 3, in: stmt)
            if let relatedID {
                sqlite3_bind_int64(stmt, 4, relatedID)
            } else {
                sqlite3_bind_null(stmt, 4)
            }
            bindText(DateCodec.toString(Date()), to: 5, in: stmt)

            guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func fetchReminders(includeAcknowledged: Bool = false) -> [ReminderItem] {
        queue.sync {
            openIfNeeded()
            var sql = """
            SELECT id, title, reminder_date, is_acknowledged, related_type, related_id, created_at
            FROM reminders
            """
            if !includeAcknowledged {
                sql += " WHERE is_acknowledged = 0"
            }
            sql += " ORDER BY reminder_date"

            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }

            var rows: [ReminderItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let relatedID: Int64?
                if sqlite3_column_type(stmt, 5) == SQLITE_NULL {
                    relatedID = nil
                } else {
                    relatedID = sqlite3_column_int64(stmt, 5)
                }

                let row = ReminderItem(
                    id: sqlite3_column_int64(stmt, 0),
                    title: readText(stmt, index: 1),
                    reminderDate: DateCodec.fromString(readOptionalText(stmt, index: 2)) ?? Date(),
                    isAcknowledged: sqlite3_column_int(stmt, 3) == 1,
                    relatedType: readText(stmt, index: 4),
                    relatedID: relatedID,
                    createdAt: DateCodec.fromString(readOptionalText(stmt, index: 6)) ?? Date()
                )
                rows.append(row)
            }
            return rows
        }
    }

    func setReminderAcknowledged(id: Int64, acknowledged: Bool) {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("UPDATE reminders SET is_acknowledged = ? WHERE id = ?") else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, acknowledged ? 1 : 0)
            sqlite3_bind_int64(stmt, 2, id)
            sqlite3_step(stmt)
        }
    }

    func deleteReminder(id: Int64) {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("DELETE FROM reminders WHERE id = ?") else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }

    // MARK: - Chat

    @discardableResult
    func addChatMessage(role: String, message: String) -> Int64 {
        queue.sync {
            openIfNeeded()
            let sql = "INSERT INTO chat_messages (role, message, created_at) VALUES (?, ?, ?)"
            guard let stmt = prepare(sql) else { return 0 }
            defer { sqlite3_finalize(stmt) }
            bindText(role, to: 1, in: stmt)
            bindText(message, to: 2, in: stmt)
            bindText(DateCodec.toString(Date()), to: 3, in: stmt)

            guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func fetchChatMessages(limit: Int = 100) -> [ChatMessage] {
        queue.sync {
            openIfNeeded()
            let sql = """
            SELECT id, role, message, created_at
            FROM chat_messages
            ORDER BY id DESC
            LIMIT ?
            """
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int(stmt, 1, Int32(limit))
            var rows: [ChatMessage] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(
                    ChatMessage(
                        id: sqlite3_column_int64(stmt, 0),
                        role: readText(stmt, index: 1),
                        message: readText(stmt, index: 2),
                        createdAt: DateCodec.fromString(readOptionalText(stmt, index: 3)) ?? Date()
                    )
                )
            }
            return rows.reversed()
        }
    }

    // MARK: - Memory

    func upsertMemory(key: String, value: String, source: String = "chat") {
        queue.sync {
            openIfNeeded()
            let now = DateCodec.toString(Date())
            let sql = """
            INSERT INTO user_memories (memory_key, memory_value, source, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(memory_key)
            DO UPDATE SET memory_value = excluded.memory_value, source = excluded.source, updated_at = excluded.updated_at
            """
            guard let stmt = prepare(sql) else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(key, to: 1, in: stmt)
            bindText(value, to: 2, in: stmt)
            bindText(source, to: 3, in: stmt)
            bindText(now, to: 4, in: stmt)
            bindText(now, to: 5, in: stmt)
            sqlite3_step(stmt)
        }
    }

    func getMemory(key: String) -> String? {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("SELECT memory_value FROM user_memories WHERE memory_key = ?") else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(key, to: 1, in: stmt)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return readText(stmt, index: 0)
            }
            return nil
        }
    }

    func fetchMemories(limit: Int = 50) -> [MemoryRecord] {
        queue.sync {
            openIfNeeded()
            let sql = """
            SELECT id, memory_key, memory_value, source, created_at, updated_at
            FROM user_memories
            ORDER BY updated_at DESC
            LIMIT ?
            """
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))

            var rows: [MemoryRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(
                    MemoryRecord(
                        id: sqlite3_column_int64(stmt, 0),
                        key: readText(stmt, index: 1),
                        value: readText(stmt, index: 2),
                        source: readText(stmt, index: 3),
                        createdAt: DateCodec.fromString(readOptionalText(stmt, index: 4)) ?? Date(),
                        updatedAt: DateCodec.fromString(readOptionalText(stmt, index: 5)) ?? Date()
                    )
                )
            }
            return rows
        }
    }

    func deleteMemory(key: String) {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("DELETE FROM user_memories WHERE memory_key = ?") else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(key, to: 1, in: stmt)
            sqlite3_step(stmt)
        }
    }

    // MARK: - Mood

    @discardableResult
    func logMood(_ mood: String, trigger: String = "") -> Int64 {
        queue.sync {
            openIfNeeded()
            let sql = "INSERT INTO mood_log (mood, trigger_topic, created_at) VALUES (?, ?, ?)"
            guard let stmt = prepare(sql) else { return 0 }
            defer { sqlite3_finalize(stmt) }
            bindText(mood, to: 1, in: stmt)
            bindText(trigger, to: 2, in: stmt)
            bindText(DateCodec.toString(Date()), to: 3, in: stmt)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func latestMood() -> String? {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("SELECT mood FROM mood_log ORDER BY id DESC LIMIT 1") else { return nil }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return readText(stmt, index: 0)
            }
            return nil
        }
    }

    // MARK: - Interests

    @discardableResult
    func logInterest(_ interest: String, source: String = "inferred") -> Int64 {
        queue.sync {
            openIfNeeded()
            let clean = interest.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return 0 }
            let sql = "INSERT INTO interest_log (interest, source, created_at) VALUES (?, ?, ?)"
            guard let stmt = prepare(sql) else { return 0 }
            defer { sqlite3_finalize(stmt) }
            bindText(clean, to: 1, in: stmt)
            bindText(source, to: 2, in: stmt)
            bindText(DateCodec.toString(Date()), to: 3, in: stmt)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func topInterests(limit: Int = 5) -> [String] {
        queue.sync {
            openIfNeeded()
            let sql = """
            SELECT LOWER(interest) AS normalized_interest
            FROM interest_log
            GROUP BY LOWER(interest)
            ORDER BY COUNT(*) DESC, MAX(id) DESC
            LIMIT ?
            """
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))

            var rows: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(readText(stmt, index: 0))
            }
            return rows
        }
    }

    // MARK: - RSS Feeds

    @discardableResult
    func addRSSFeed(url: String, title: String) -> Int64 {
        queue.sync {
            openIfNeeded()
            let sql = "INSERT OR IGNORE INTO rss_feeds (url, title, created_at) VALUES (?, ?, ?)"
            guard let stmt = prepare(sql) else { return 0 }
            defer { sqlite3_finalize(stmt) }
            bindText(url, to: 1, in: stmt)
            bindText(title, to: 2, in: stmt)
            bindText(DateCodec.toString(Date()), to: 3, in: stmt)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func fetchRSSFeeds() -> [RSSFeed] {
        queue.sync {
            openIfNeeded()
            let sql = "SELECT id, url, title, is_enabled, last_fetched_at, created_at FROM rss_feeds ORDER BY id"
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            var rows: [RSSFeed] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(RSSFeed(
                    id: sqlite3_column_int64(stmt, 0),
                    url: readText(stmt, index: 1),
                    title: readText(stmt, index: 2),
                    isEnabled: sqlite3_column_int(stmt, 3) == 1,
                    lastFetchedAt: DateCodec.fromString(readOptionalText(stmt, index: 4)),
                    createdAt: DateCodec.fromString(readOptionalText(stmt, index: 5)) ?? Date()
                ))
            }
            return rows
        }
    }

    func deleteRSSFeed(id: Int64) {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("DELETE FROM rss_feeds WHERE id = ?") else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }

    func updateFeedLastFetched(id: Int64) {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("UPDATE rss_feeds SET last_fetched_at = ? WHERE id = ?") else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(DateCodec.toString(Date()), to: 1, in: stmt)
            sqlite3_bind_int64(stmt, 2, id)
            sqlite3_step(stmt)
        }
    }

    // MARK: - Knowledge Log

    @discardableResult
    func addKnowledge(source: String, title: String, summary: String, url: String) -> Int64 {
        queue.sync {
            openIfNeeded()
            let sql = "INSERT INTO knowledge_log (source, title, summary, url, created_at) VALUES (?, ?, ?, ?, ?)"
            guard let stmt = prepare(sql) else { return 0 }
            defer { sqlite3_finalize(stmt) }
            bindText(source, to: 1, in: stmt)
            bindText(title, to: 2, in: stmt)
            bindText(summary, to: 3, in: stmt)
            bindText(url, to: 4, in: stmt)
            bindText(DateCodec.toString(Date()), to: 5, in: stmt)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func knowledgeExists(url: String) -> Bool {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("SELECT COUNT(*) FROM knowledge_log WHERE url = ?") else { return false }
            defer { sqlite3_finalize(stmt) }
            bindText(url, to: 1, in: stmt)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return sqlite3_column_int(stmt, 0) > 0
            }
            return false
        }
    }

    func searchKnowledge(query: String, limit: Int = 10) -> [KnowledgeEntry] {
        queue.sync {
            openIfNeeded()
            let sql = """
            SELECT id, source, title, summary, url, created_at
            FROM knowledge_log
            WHERE title LIKE ? OR summary LIKE ?
            ORDER BY id DESC
            LIMIT ?
            """
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            let wildcard = "%\(query)%"
            bindText(wildcard, to: 1, in: stmt)
            bindText(wildcard, to: 2, in: stmt)
            sqlite3_bind_int(stmt, 3, Int32(limit))
            var rows: [KnowledgeEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(KnowledgeEntry(
                    id: sqlite3_column_int64(stmt, 0),
                    source: readText(stmt, index: 1),
                    title: readText(stmt, index: 2),
                    summary: readText(stmt, index: 3),
                    url: readText(stmt, index: 4),
                    createdAt: DateCodec.fromString(readOptionalText(stmt, index: 5)) ?? Date()
                ))
            }
            return rows
        }
    }

    func recentKnowledge(limit: Int = 5) -> [KnowledgeEntry] {
        queue.sync {
            openIfNeeded()
            let sql = "SELECT id, source, title, summary, url, created_at FROM knowledge_log ORDER BY id DESC LIMIT ?"
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))
            var rows: [KnowledgeEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(KnowledgeEntry(
                    id: sqlite3_column_int64(stmt, 0),
                    source: readText(stmt, index: 1),
                    title: readText(stmt, index: 2),
                    summary: readText(stmt, index: 3),
                    url: readText(stmt, index: 4),
                    createdAt: DateCodec.fromString(readOptionalText(stmt, index: 5)) ?? Date()
                ))
            }
            return rows
        }
    }

    func knowledgeCount() -> Int {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("SELECT COUNT(*) FROM knowledge_log") else { return 0 }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int(stmt, 0))
            }
            return 0
        }
    }

    // MARK: - Search

    func searchTasks(query: String) -> [TaskItem] {
        queue.sync {
            openIfNeeded()
            let sql = """
            SELECT id, title, description, priority, status, due_date, category, created_at, completed_at
            FROM tasks
            WHERE title LIKE ? OR description LIKE ? OR category LIKE ?
            ORDER BY created_at DESC
            LIMIT 20
            """
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            let wildcard = "%\(query)%"
            bindText(wildcard, to: 1, in: stmt)
            bindText(wildcard, to: 2, in: stmt)
            bindText(wildcard, to: 3, in: stmt)

            var rows: [TaskItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(TaskItem(
                    id: sqlite3_column_int64(stmt, 0),
                    title: readText(stmt, index: 1),
                    detail: readText(stmt, index: 2),
                    priority: TaskPriority(rawValue: readText(stmt, index: 3)) ?? .medium,
                    status: TaskStatus(rawValue: readText(stmt, index: 4)) ?? .pending,
                    dueDate: DateCodec.fromString(readOptionalText(stmt, index: 5)),
                    category: readText(stmt, index: 6),
                    createdAt: DateCodec.fromString(readOptionalText(stmt, index: 7)) ?? Date(),
                    completedAt: DateCodec.fromString(readOptionalText(stmt, index: 8))
                ))
            }
            return rows
        }
    }

    func searchBills(query: String) -> [BillItem] {
        queue.sync {
            openIfNeeded()
            let sql = """
            SELECT id, name, amount, due_date, frequency, category, is_paid, paid_date, notes, created_at
            FROM bills
            WHERE name LIKE ? OR category LIKE ? OR notes LIKE ?
            ORDER BY due_date
            LIMIT 20
            """
            guard let stmt = prepare(sql) else { return [] }
            defer { sqlite3_finalize(stmt) }
            let wildcard = "%\(query)%"
            bindText(wildcard, to: 1, in: stmt)
            bindText(wildcard, to: 2, in: stmt)
            bindText(wildcard, to: 3, in: stmt)

            var rows: [BillItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(BillItem(
                    id: sqlite3_column_int64(stmt, 0),
                    name: readText(stmt, index: 1),
                    amount: sqlite3_column_double(stmt, 2),
                    dueDate: DateCodec.fromString(readOptionalText(stmt, index: 3)) ?? Date(),
                    frequency: readText(stmt, index: 4),
                    category: readText(stmt, index: 5),
                    isPaid: sqlite3_column_int(stmt, 6) == 1,
                    paidDate: DateCodec.fromString(readOptionalText(stmt, index: 7)),
                    notes: readText(stmt, index: 8),
                    createdAt: DateCodec.fromString(readOptionalText(stmt, index: 9)) ?? Date()
                ))
            }
            return rows
        }
    }

    func chatMessageCount() -> Int {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("SELECT COUNT(*) FROM chat_messages") else { return 0 }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int(stmt, 0))
            }
            return 0
        }
    }

    func taskStats() -> (pending: Int, completed: Int, highPriority: Int) {
        queue.sync {
            openIfNeeded()
            var pending = 0, completed = 0, high = 0
            if let stmt = prepare("SELECT COUNT(*) FROM tasks WHERE status='pending'") {
                if sqlite3_step(stmt) == SQLITE_ROW { pending = Int(sqlite3_column_int(stmt, 0)) }
                sqlite3_finalize(stmt)
            }
            if let stmt = prepare("SELECT COUNT(*) FROM tasks WHERE status='completed'") {
                if sqlite3_step(stmt) == SQLITE_ROW { completed = Int(sqlite3_column_int(stmt, 0)) }
                sqlite3_finalize(stmt)
            }
            if let stmt = prepare("SELECT COUNT(*) FROM tasks WHERE priority='high' AND status='pending'") {
                if sqlite3_step(stmt) == SQLITE_ROW { high = Int(sqlite3_column_int(stmt, 0)) }
                sqlite3_finalize(stmt)
            }
            return (pending, completed, high)
        }
    }

    func billStats() -> (unpaidCount: Int, unpaidTotal: Double, paidCount: Int) {
        queue.sync {
            openIfNeeded()
            var unpaidCount = 0, paidCount = 0
            var unpaidTotal: Double = 0
            if let stmt = prepare("SELECT COUNT(*), COALESCE(SUM(amount),0) FROM bills WHERE is_paid=0") {
                if sqlite3_step(stmt) == SQLITE_ROW {
                    unpaidCount = Int(sqlite3_column_int(stmt, 0))
                    unpaidTotal = sqlite3_column_double(stmt, 1)
                }
                sqlite3_finalize(stmt)
            }
            if let stmt = prepare("SELECT COUNT(*) FROM bills WHERE is_paid=1") {
                if sqlite3_step(stmt) == SQLITE_ROW { paidCount = Int(sqlite3_column_int(stmt, 0)) }
                sqlite3_finalize(stmt)
            }
            return (unpaidCount, unpaidTotal, paidCount)
        }
    }

    // MARK: - Profile

    func allProfile() -> [String: String] {
        queue.sync {
            openIfNeeded()
            guard let stmt = prepare("SELECT profile_key, profile_value FROM bot_profile") else { return [:] }
            defer { sqlite3_finalize(stmt) }

            var result: [String: String] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                result[readText(stmt, index: 0)] = readText(stmt, index: 1)
            }
            return result
        }
    }

    func setProfile(key: String, value: String) {
        queue.sync {
            openIfNeeded()
            let sql = """
            INSERT INTO bot_profile (profile_key, profile_value, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(profile_key)
            DO UPDATE SET profile_value = excluded.profile_value, updated_at = excluded.updated_at
            """
            guard let stmt = prepare(sql) else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(key, to: 1, in: stmt)
            bindText(value, to: 2, in: stmt)
            bindText(DateCodec.toString(Date()), to: 3, in: stmt)
            sqlite3_step(stmt)
        }
    }

    func getProfile(key: String, default defaultValue: String = "") -> String {
        allProfile()[key] ?? defaultValue
    }

    // MARK: - SQLite internals

    private func openIfNeeded() {
        if db != nil { return }

        let manager = FileManager.default
        let supportURL = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let appFolder = supportURL.appendingPathComponent("ClawdBotMobile", isDirectory: true)

        if !manager.fileExists(atPath: appFolder.path) {
            try? manager.createDirectory(at: appFolder, withIntermediateDirectories: true)
        }

        let dbURL = appFolder.appendingPathComponent("clawdbot_mobile.sqlite")

        if sqlite3_open(dbURL.path, &db) != SQLITE_OK {
            print("[DB] Failed to open SQLite database")
            db = nil
        }
    }

    private func createTables() {
        let statements = [
            """
            CREATE TABLE IF NOT EXISTS tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                description TEXT,
                priority TEXT DEFAULT 'medium',
                status TEXT DEFAULT 'pending',
                due_date TEXT,
                created_at TEXT NOT NULL,
                completed_at TEXT,
                category TEXT
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS bills (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                amount REAL NOT NULL,
                due_date TEXT NOT NULL,
                frequency TEXT DEFAULT 'monthly',
                category TEXT,
                is_paid INTEGER DEFAULT 0,
                paid_date TEXT,
                notes TEXT,
                created_at TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS reminders (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                reminder_date TEXT NOT NULL,
                is_acknowledged INTEGER DEFAULT 0,
                related_type TEXT,
                related_id INTEGER,
                created_at TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS chat_messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                role TEXT NOT NULL,
                message TEXT NOT NULL,
                created_at TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS user_memories (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                memory_key TEXT NOT NULL UNIQUE,
                memory_value TEXT NOT NULL,
                source TEXT DEFAULT 'chat',
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS bot_profile (
                profile_key TEXT PRIMARY KEY,
                profile_value TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS mood_log (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                mood TEXT NOT NULL,
                trigger_topic TEXT,
                created_at TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS interest_log (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                interest TEXT NOT NULL,
                source TEXT DEFAULT 'inferred',
                created_at TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS rss_feeds (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                url TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL DEFAULT '',
                is_enabled INTEGER DEFAULT 1,
                last_fetched_at TEXT,
                created_at TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS knowledge_log (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source TEXT NOT NULL,
                title TEXT NOT NULL,
                summary TEXT NOT NULL DEFAULT '',
                url TEXT NOT NULL DEFAULT '',
                created_at TEXT NOT NULL
            )
            """
        ]

        for sql in statements {
            _ = execute(sql)
        }
    }

    private func seedDefaultProfile() {
        let defaults: [String: String] = [
            "bot_name": "Auri",
            "personality_tone": "friendly",
            "personality_style": "concise",
            "personality_emoji": "moderate",
            "self_awareness": "on",
            "mission": "Help me manage tasks, bills, and reminders privately.",
            "adapt_messages": "0",
            "adapt_avg_words": "0",
            "adapt_emoji_ratio": "0",
            "adapt_direct_ratio": "0",
            "adapt_casual_ratio": "0",
            "autonomy_enabled": "on",
            "proactive_attention_enabled": "on",
            "proactive_frequency_hours": "8",
            "autonomy_last_prompt_at": "",
            "phone_actions_enabled": "off",
            "auri_interest_seed": "music, creativity, personal growth",
            "voice_identifier": "",
            "voice_rate": "0.93",
            "voice_pitch": "1.06",
            "voice_humanized": "on",
            "voice_fillers": "on",
            "web_search_enabled": "off",
            "llm_enabled": "off",
            "llm_provider": "openai",
            "llm_api_key": "",
            "llm_model": "",
            "llm_ollama_host": "http://localhost:11434",
            "learning_enabled": "off",
            "auto_memory_enabled": "on",
            "text_humanized": "on",
            "passive_learning_enabled": "off",
            "passive_learning_frequency_hours": "12",
            "passive_learning_topics": "productivity, time management, communication skills, focus techniques",
            "passive_learning_last_run_at": ""
        ]

        for (key, value) in defaults {
            let sql = """
            INSERT OR IGNORE INTO bot_profile (profile_key, profile_value, updated_at)
            VALUES (?, ?, ?)
            """
            guard let stmt = prepare(sql) else { continue }
            defer { sqlite3_finalize(stmt) }
            bindText(key, to: 1, in: stmt)
            bindText(value, to: 2, in: stmt)
            bindText(DateCodec.toString(Date()), to: 3, in: stmt)
            sqlite3_step(stmt)
        }
    }

    @discardableResult
    private func execute(_ sql: String) -> Bool {
        var error: UnsafeMutablePointer<Int8>?
        let result = sqlite3_exec(db, sql, nil, nil, &error)
        if result != SQLITE_OK {
            if let error {
                let message = String(cString: error)
                print("[DB] SQL Error: \(message)")
                sqlite3_free(error)
            }
            return false
        }
        return true
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        return stmt
    }

    private func bindText(_ value: String?, to index: Int32, in stmt: OpaquePointer?) {
        if let value {
            sqlite3_bind_text(stmt, index, (value as NSString).utf8String, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func readText(_ stmt: OpaquePointer?, index: Int32) -> String {
        guard let text = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: text)
    }

    private func readOptionalText(_ stmt: OpaquePointer?, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return readText(stmt, index: index)
    }

    private var sqliteTransient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }
}
