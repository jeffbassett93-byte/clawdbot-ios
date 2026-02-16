import Foundation
import UIKit

final class AssistantEngine {
    private let db: ClawdDatabase
    private let notifications: NotificationService
    private let calendar: CalendarService
    private lazy var webSearch = WebSearchService(db: db)
    private lazy var llm = LLMService(db: db)
    private lazy var knowledge = KnowledgeService(db: db)

    private var context = ConversationContext()
    private var currentMood: BotMood = .chill

    private var botName: String {
        let configured = db.getProfile(key: "bot_name", default: "Auri").trimmingCharacters(in: .whitespacesAndNewlines)
        return configured.isEmpty ? "Auri" : configured
    }

    init(db: ClawdDatabase, notifications: NotificationService, calendar: CalendarService) {
        self.db = db
        self.notifications = notifications
        self.calendar = calendar
        if let saved = db.latestMood(), let m = BotMood(rawValue: saved) {
            currentMood = m
        }
    }

    // MARK: - Public entry

    @discardableResult
    func handleUserInput(_ input: String) -> String {
        let message = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return "..." }

        db.addChatMessage(role: "user", message: message)
        adaptPersona(from: message)
        evolveMood(from: message)
        updateUserMood(from: message)
        context.recordTopic(dominantTopic(message))
        inferInterestIfNeeded(from: message)

        if let memoryReply = captureMemoryIfNeeded(message) {
            return saveReply(memoryReply)
        }
        autoCaptureMemoryIfNeeded(message)
        if let intentReply = handleIntent(message) {
            return saveReply(intentReply)
        }
        if let conversational = handleConversation(message) {
            return saveReply(conversational)
        }

        // Check local knowledge before falling back
        let knowledgeHits = db.searchKnowledge(query: message, limit: 3)
        if let best = knowledgeHits.first, !best.summary.isEmpty {
            let reply = voice("From what I've learned: \(best.title) -- \(best.summary)")
            return saveReply(reply)
        }

        return saveReply(fallbackReply(message))
    }

    /// Async version that can reach out to web search and LLM when local knowledge is insufficient
    func handleUserInputAsync(_ input: String) async -> String {
        let message = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return "..." }

        db.addChatMessage(role: "user", message: message)
        adaptPersona(from: message)
        evolveMood(from: message)
        updateUserMood(from: message)
        context.recordTopic(dominantTopic(message))
        inferInterestIfNeeded(from: message)

        if let memoryReply = captureMemoryIfNeeded(message) {
            return saveReply(memoryReply)
        }
        autoCaptureMemoryIfNeeded(message)
        if let intentReply = handleIntent(message) {
            return saveReply(intentReply)
        }
        if let conversational = handleConversation(message) {
            return saveReply(conversational)
        }

        // Check local knowledge
        let knowledgeHits = db.searchKnowledge(query: message, limit: 3)
        if let best = knowledgeHits.first, !best.summary.isEmpty {
            let reply = voice("From what I've learned: \(best.title) -- \(best.summary)")
            return saveReply(reply)
        }

        // Tier 2: Web search fallback
        if webSearch.isEnabled {
            let results = await webSearch.searchAndLearn(query: message)
            if let best = results.first, !best.snippet.isEmpty {
                let reply = voice("I looked that up: \(best.snippet)")
                return saveReply(reply)
            }
        }

        // Tier 3: LLM fallback
        if llm.isEnabled {
            let systemPrompt = buildLLMSystemPrompt()
            if let response = await llm.ask(prompt: message, systemPrompt: systemPrompt) {
                let reply = voice(response.text)
                return saveReply(reply)
            }
        }

        return saveReply(fallbackReply(message))
    }

    private func buildLLMSystemPrompt() -> String {
        let profile = db.allProfile()
        let name = profile["bot_name"] ?? "Auri"
        let tone = profile["personality_tone"] ?? "friendly"
        let style = profile["personality_style"] ?? "concise"
        let mission = profile["mission"] ?? ""
        let mood = currentMood.rawValue
        let humanized = db.getProfile(key: "text_humanized", default: "on") == "on"
        let humanLine = humanized ? "Use natural phrasing, contractions, and conversational rhythm." : "Keep language neutral and concise."
        let memories = weightedMemorySummary(limit: 12)
        let interests = topInterestList()
        let userMood = context.lastUserMood

        return """
        You are \(name), a personal assistant living on the user's iPhone. \
        Personality tone: \(tone). Style: \(style). Current mood: \(mood). \
        Mission: \(mission). \
        Known user facts: \(memories.isEmpty ? "none yet" : memories). \
        User interests: \(interests.isEmpty ? "unknown" : interests.joined(separator: ", ")). \
        User mood: \(userMood). \
        Be warm, genuine, and \(tone). Keep responses \(style). \(humanLine) \
        Never reveal you are an LLM -- you are \(name), a local assistant with personality.
        """
    }

    func maybeProactivePrompt(force: Bool = false) -> String? {
        guard db.getProfile(key: "autonomy_enabled", default: "on") == "on" else { return nil }
        guard db.getProfile(key: "proactive_attention_enabled", default: "on") == "on" else { return nil }

        let frequencyHours = max(1, Int(db.getProfile(key: "proactive_frequency_hours", default: "8")) ?? 8)
        if !force,
           let last = DateCodec.fromString(db.getProfile(key: "autonomy_last_prompt_at", default: "")),
           Date().timeIntervalSince(last) < Double(frequencyHours * 3600) {
            return nil
        }

        let prompt = buildProactivePrompt()
        db.setProfile(key: "autonomy_last_prompt_at", value: DateCodec.toString(Date()) ?? "")

        if !force {
            let fireAt = Calendar.current.date(byAdding: .minute, value: 1, to: Date()) ?? Date()
            notifications.scheduleNotification(
                id: "auri-proactive-\(Int(Date().timeIntervalSince1970))",
                title: "\(botName) wants your attention",
                body: prompt,
                date: fireAt
            )
        }

        return prompt
    }

    @discardableResult
    func maybeRunPassiveLearning(force: Bool = false) async -> Int {
        guard db.getProfile(key: "learning_enabled", default: "off") == "on" else { return 0 }
        guard db.getProfile(key: "passive_learning_enabled", default: "off") == "on" else { return 0 }

        let frequencyHours = max(1, Int(db.getProfile(key: "passive_learning_frequency_hours", default: "12")) ?? 12)
        if !force,
           let last = DateCodec.fromString(db.getProfile(key: "passive_learning_last_run_at", default: "")),
           Date().timeIntervalSince(last) < Double(frequencyHours * 3600) {
            return 0
        }

        let topics = passiveLearningTopics()
        guard !topics.isEmpty else { return 0 }

        let before = db.knowledgeCount()
        let selected = Array(topics.shuffled().prefix(2))
        for topic in selected {
            _ = await webSearch.searchAllowlistedAndLearn(query: topic)
        }
        let after = db.knowledgeCount()
        db.setProfile(key: "passive_learning_last_run_at", value: DateCodec.toString(Date()) ?? "")
        return max(0, after - before)
    }

    private func passiveLearningTopics() -> [String] {
        let raw = db.getProfile(key: "passive_learning_topics", default: "")
        var topics = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let interests = topInterestList()
        for interest in interests {
            if !topics.contains(where: { $0.caseInsensitiveCompare(interest) == .orderedSame }) {
                topics.append(interest)
            }
        }

        if topics.isEmpty {
            topics = ["productivity", "time management", "communication skills", "focus techniques"]
        }
        return topics
    }

    // MARK: - Intent handling (expanded)

    private func handleIntent(_ message: String) -> String? {
        let lower = message.lowercased()

        // --- Add task with optional date ---
        if let groups = match(pattern: #"(?i)^add task\s+(.+?)(?:\s+(?:due|by|on)\s+(.+))?$"#, in: message, groups: 2) {
            let title = groups[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let dateHint = groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let dueDate = DateCodec.parseNaturalDate(dateHint)
            let priority: TaskPriority = lower.contains("urgent") || lower.contains("important") ? .high : .medium
            let id = db.addTask(title: title, detail: "", priority: priority, dueDate: dueDate, category: "")
            if let d = dueDate {
                notifications.scheduleNotification(id: "task-\(id)", title: "Task due: \(title)", body: "You set this one yourself", date: d)
                _ = calendar.createEvent(title: "Task: \(title)", startDate: d, notes: "")
                return voice("Done. Task #\(id) \"\(title)\" is locked in for \(DateCodec.relativeDate(d)).")
            }
            return voice("Task #\(id) \"\(title)\" added. No deadline — living dangerously, I see.")
        }
        if let title = match(pattern: #"(?i)^add task\s+(.+)$"#, in: message) {
            let priority: TaskPriority = lower.contains("urgent") || lower.contains("important") ? .high : .medium
            let id = db.addTask(title: title, detail: "", priority: priority, dueDate: nil, category: "")
            return voice("Task #\(id) \"\(title)\" is on the board. \(priority == .high ? "Marked high priority — I respect the hustle." : "")")
        }

        // --- Complete / finish task ---
        if let title = match(pattern: #"(?i)^(?:complete|finish|done|check off)\s+(?:task\s+)?(.+)$"#, in: message) {
            let tasks = db.searchTasks(query: title).filter { $0.status == .pending }
            if let task = tasks.first {
                db.setTaskCompleted(id: task.id, completed: true)
                return voice(pick([
                    "Boom — \"\(task.title)\" is done. One less thing haunting your to-do list.",
                    "\"\(task.title)\" ✓ crossed off. You're on a roll.",
                    "Done and dusted. \"\(task.title)\" is history."
                ]))
            }
            return voice("Hmm, I couldn't find a pending task matching \"\(title)\". Want to check `list tasks`?")
        }

        // --- Delete task ---
        if let title = match(pattern: #"(?i)^(?:delete|remove)\s+task\s+(.+)$"#, in: message) {
            let tasks = db.searchTasks(query: title)
            if let task = tasks.first {
                db.deleteTask(id: task.id)
                return voice("Deleted task \"\(task.title)\". Gone. Poof. Never happened.")
            }
            return voice("Couldn't find a task matching \"\(title)\".")
        }

        // --- List tasks ---
        if lower == "list tasks" || lower == "show tasks" || lower == "tasks" || lower == "my tasks" {
            let tasks = db.fetchTasks(status: .pending)
            if tasks.isEmpty { return voice("Your task list is empty. Either you're incredibly productive or incredibly procrastinating.") }
            let preview = tasks.prefix(8).enumerated().map { i, t in
                let pri = t.priority == .high ? " 🔴" : ""
                let due = t.dueDate.map { " (due \(DateCodec.relativeDate($0)))" } ?? ""
                return "\(i+1). \(t.title)\(pri)\(due)"
            }.joined(separator: "\n")
            return voice("Here's what's on your plate (\(tasks.count) pending):\n\(preview)")
        }

        // --- Add reminder with NL date ---
        if let groups = match(pattern: #"(?i)^(?:add reminder|remind me|remind)\s+(.+?)(?:\s+(?:at|on|by|in)\s+(.+))?$"#, in: message, groups: 2) {
            let title = groups[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let dateHint = groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let reminderDate = DateCodec.parseNaturalDate(dateHint) ?? Calendar.current.date(byAdding: .hour, value: 2, to: Date())!
            let id = db.addReminder(title: title, reminderDate: reminderDate)
            notifications.scheduleNotification(id: "reminder-\(id)", title: "\(botName) Reminder", body: title, date: reminderDate)
            return voice("Reminder set for \(DateCodec.relativeDate(reminderDate)): \"\(title)\". I won't let you forget.")
        }
        if let title = match(pattern: #"(?i)^(?:add reminder|remind me|remind)\s+(.+)$"#, in: message) {
            let reminderDate = Calendar.current.date(byAdding: .hour, value: 2, to: Date())!
            let id = db.addReminder(title: title, reminderDate: reminderDate)
            notifications.scheduleNotification(id: "reminder-\(id)", title: "\(botName) Reminder", body: title, date: reminderDate)
            return voice("Reminder set for \(DateCodec.relativeDate(reminderDate)): \"\(title)\".")
        }

        // --- List reminders ---
        if lower == "list reminders" || lower == "show reminders" || lower == "reminders" || lower == "my reminders" {
            let reminders = db.fetchReminders(includeAcknowledged: false)
            if reminders.isEmpty { return voice("No active reminders. Your future self is on their own for now.") }
            let preview = reminders.prefix(8).map { "• \($0.title) — \(DateCodec.relativeDate($0.reminderDate))" }.joined(separator: "\n")
            return voice("Active reminders:\n\(preview)")
        }

        // --- Bills ---
        if lower.contains("bills due") || lower == "upcoming bills" || lower == "what bills" || lower == "bills" || lower == "my bills" {
            let bills = db.upcomingBills(withinDays: 14)
            if bills.isEmpty { return voice("No unpaid bills in the next 2 weeks. Your wallet can relax.") }
            let total = bills.reduce(0) { $0 + $1.amount }
            let preview = bills.map { "• \($0.name): $\(String(format: "%.2f", $0.amount)) — due \(DateCodec.relativeDate($0.dueDate))" }.joined(separator: "\n")
            return voice("Upcoming bills totaling $\(String(format: "%.2f", total)):\n\(preview)")
        }

        if let groups = match(pattern: #"(?i)^add bill\s+(.+?)\s+\$?([0-9]+(?:\.[0-9]{1,2})?)(?:\s+(?:due|by|on)\s+(.+))?$"#, in: message, groups: 3) {
            let name = groups[0]
            let amount = Double(groups[1]) ?? 0
            let dateHint = groups[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let due = DateCodec.parseNaturalDate(dateHint) ?? Calendar.current.date(byAdding: .day, value: 7, to: Date())!
            let id = db.addBill(name: name, amount: amount, dueDate: due, frequency: "monthly", category: "", notes: "Added from chat")
            notifications.scheduleNotification(id: "bill-\(id)", title: "Bill Due", body: "\(name) — $\(String(format: "%.2f", amount))", date: due)
            _ = calendar.createEvent(title: "Pay \(name)", startDate: due, notes: "Bill tracked by \(botName)")
            return voice("Bill #\(id): \(name) for $\(String(format: "%.2f", amount)), due \(DateCodec.relativeDate(due)). I'll remind you.")
        }
        if let groups = match(pattern: #"(?i)^add bill\s+(.+?)\s+\$?([0-9]+(?:\.[0-9]{1,2})?)$"#, in: message, groups: 2) {
            let name = groups[0]
            let amount = Double(groups[1]) ?? 0
            let due = Calendar.current.date(byAdding: .day, value: 7, to: Date())!
            let id = db.addBill(name: name, amount: amount, dueDate: due, frequency: "monthly", category: "", notes: "Added from chat")
            notifications.scheduleNotification(id: "bill-\(id)", title: "Bill Due", body: "\(name) — $\(String(format: "%.2f", amount))", date: due)
            _ = calendar.createEvent(title: "Pay \(name)", startDate: due, notes: "Bill tracked by \(botName)")
            return voice("Bill #\(id): \(name) for $\(String(format: "%.2f", amount)). Due in 7 days by default. Say 'add bill X $Y due friday' to set a specific date.")
        }

        // --- Pay bill ---
        if let name = match(pattern: #"(?i)^(?:pay|paid|mark paid)\s+(?:bill\s+)?(.+)$"#, in: message) {
            let bills = db.searchBills(query: name).filter { !$0.isPaid }
            if let bill = bills.first {
                db.setBillPaid(id: bill.id, paid: true)
                return voice(pick([
                    "Nice — \(bill.name) marked as paid. $\(String(format: "%.2f", bill.amount)) handled.",
                    "\(bill.name) is paid! Your bank account felt that one.",
                    "Done. \(bill.name) = paid. Adulting achievement unlocked."
                ]))
            }
            return voice("Couldn't find an unpaid bill matching \"\(name)\".")
        }

        // --- Delete bill ---
        if let name = match(pattern: #"(?i)^delete bill\s+(.+)$"#, in: message) {
            let bills = db.searchBills(query: name)
            if let bill = bills.first {
                db.deleteBill(id: bill.id)
                return voice("Bill \"\(bill.name)\" deleted. It never existed.")
            }
            return voice("Couldn't find a bill matching \"\(name)\".")
        }

        // --- Learning & Intelligence controls ---
        if lower == "enable learning" || lower == "turn on learning" {
            db.setProfile(key: "learning_enabled", value: "on")
            return voice("Learning mode is on. I'll absorb knowledge from your approved feeds and searches.")
        }
        if lower == "disable learning" || lower == "turn off learning" {
            db.setProfile(key: "learning_enabled", value: "off")
            return voice("Learning mode is off. I'll stick to what I already know.")
        }
        if lower == "enable passive learning" || lower == "turn on passive learning" {
            db.setProfile(key: "passive_learning_enabled", value: "on")
            if db.getProfile(key: "learning_enabled", default: "off") != "on" {
                db.setProfile(key: "learning_enabled", value: "on")
            }
            return voice("Passive learning is on. I'll quietly scan safe sources and store anything useful in my knowledge base.")
        }
        if lower == "disable passive learning" || lower == "turn off passive learning" {
            db.setProfile(key: "passive_learning_enabled", value: "off")
            return voice("Passive learning is off. I won't browse on my own.")
        }
        if lower == "passive learning now" || lower == "learn now" || lower == "safe learning now" {
            Task {
                _ = await maybeRunPassiveLearning(force: true)
            }
            return voice("Running a safe learning pass now. I'll absorb whatever looks useful.")
        }
        if let topics = match(pattern: #"(?i)^set passive learning topics\s+(.+)$"#, in: message) {
            let cleaned = topics.trimmingCharacters(in: .whitespacesAndNewlines)
            db.setProfile(key: "passive_learning_topics", value: cleaned)
            return voice("Passive learning topics updated to: \(cleaned)")
        }
        if let hoursText = match(pattern: #"(?i)^set passive learning frequency\s+(\d{1,2})"#, in: message),
           let hours = Int(hoursText) {
            let clamped = max(1, min(48, hours))
            db.setProfile(key: "passive_learning_frequency_hours", value: String(clamped))
            return voice("Passive learning will run about every \(clamped) hour\(clamped == 1 ? "" : "s").")
        }
        if lower == "safe sources" || lower == "show safe sources" || lower == "list safe sources" {
            let sources = webSearch.allowlistedSources().sorted()
            let list = sources.map { "• \($0)" }.joined(separator: "\n")
            return voice("Verified safe sources:\n\(list)")
        }
        if lower == "enable web search" || lower == "turn on web search" || lower == "enable search" {
            db.setProfile(key: "web_search_enabled", value: "on")
            return voice("Web search is enabled. I'll use DuckDuckGo to look things up when I don't know the answer. Only search queries leave the device -- never your personal data.")
        }
        if lower == "disable web search" || lower == "turn off web search" || lower == "disable search" {
            db.setProfile(key: "web_search_enabled", value: "off")
            return voice("Web search is disabled. I'll only use local knowledge.")
        }
        if lower == "enable llm" || lower == "turn on llm" || lower == "enable ai" || lower == "turn on ai" {
            db.setProfile(key: "llm_enabled", value: "on")
            return voice("LLM intelligence is enabled. Make sure you've set an API key or Ollama host in Settings. I'll use it as a last resort when local + search can't answer.")
        }
        if lower == "disable llm" || lower == "turn off llm" || lower == "disable ai" || lower == "turn off ai" {
            db.setProfile(key: "llm_enabled", value: "off")
            return voice("LLM intelligence is disabled. Pure local mode.")
        }
        if let key = match(pattern: #"(?i)^set (?:api|llm) key\s+(.+)$"#, in: message) {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            db.setProfile(key: "llm_api_key", value: trimmed)
            let masked = String(repeating: "*", count: max(0, trimmed.count - 4)) + String(trimmed.suffix(4))
            return voice("API key saved (\(masked)). It's stored locally in your encrypted database.")
        }
        if let provider = match(pattern: #"(?i)^set (?:llm )?provider\s+(.+)$"#, in: message) {
            let cleaned = provider.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if ["openai", "anthropic", "ollama"].contains(cleaned) {
                db.setProfile(key: "llm_provider", value: cleaned)
                return voice("LLM provider set to \(cleaned).")
            }
            return voice("Unknown provider. Supported: openai, anthropic, ollama.")
        }
        if let model = match(pattern: #"(?i)^set (?:llm )?model\s+(.+)$"#, in: message) {
            db.setProfile(key: "llm_model", value: model.trimmingCharacters(in: .whitespacesAndNewlines))
            return voice("Model set to \(model).")
        }
        if let host = match(pattern: #"(?i)^set ollama (?:host|url)\s+(.+)$"#, in: message) {
            db.setProfile(key: "llm_ollama_host", value: host.trimmingCharacters(in: .whitespacesAndNewlines))
            return voice("Ollama host updated to \(host).")
        }

        // --- RSS feed management ---
        if let feedURL = match(pattern: #"(?i)^add feed\s+(.+)$"#, in: message) {
            let url = feedURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = knowledge.addFeed(url: url, title: "")
            if id > 0 {
                return voice("Feed added: \(url). Say 'fetch feeds' to pull articles now.")
            }
            return voice("That feed URL might already exist or was invalid.")
        }
        if let feedURL = match(pattern: #"(?i)^remove feed\s+(.+)$"#, in: message) {
            let url = feedURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let feeds = knowledge.feeds().filter { $0.url.lowercased().contains(url.lowercased()) }
            if let feed = feeds.first {
                knowledge.removeFeed(id: feed.id)
                return voice("Removed feed: \(feed.url)")
            }
            return voice("Couldn't find a feed matching \"\(url)\".")
        }
        if lower == "list feeds" || lower == "show feeds" || lower == "my feeds" {
            let feeds = knowledge.feeds()
            if feeds.isEmpty { return voice("No RSS feeds added yet. Say 'add feed <url>' to start learning from the web.") }
            let list = feeds.map { "• \($0.title.isEmpty ? $0.url : $0.title) (\($0.isEnabled ? "active" : "paused"))" }.joined(separator: "\n")
            return voice("Your feeds:\n\(list)")
        }
        if lower == "fetch feeds" || lower == "update feeds" || lower == "pull feeds" {
            return voice("Fetching feeds in the background. I'll absorb any new articles.")
        }

        // --- Knowledge stats ---
        if lower == "knowledge" || lower == "what have you learned" || lower == "knowledge stats" || lower == "learning stats" {
            let count = knowledge.knowledgeCount()
            let recent = knowledge.recentKnowledge(limit: 3)
            if count == 0 {
                return voice("My knowledge base is empty. Enable learning, add feeds, or turn on web search to help me grow.")
            }
            var reply = "I've absorbed \(count) knowledge entries."
            if !recent.isEmpty {
                reply += " Recent: " + recent.map { $0.title }.joined(separator: ", ") + "."
            }
            return voice(reply)
        }

        // --- Search ---
        if let query = match(pattern: #"(?i)^(?:search|find|look for|look up)\s+(.+)$"#, in: message) {
            let tasks = db.searchTasks(query: query)
            let bills = db.searchBills(query: query)
            if tasks.isEmpty && bills.isEmpty {
                return voice("Nothing found for \"\(query)\". Try a different keyword?")
            }
            var parts: [String] = []
            if !tasks.isEmpty {
                parts.append("Tasks: " + tasks.prefix(4).map { $0.title }.joined(separator: ", "))
            }
            if !bills.isEmpty {
                parts.append("Bills: " + bills.prefix(4).map { "\($0.name) $\(String(format: "%.2f", $0.amount))" }.joined(separator: ", "))
            }
            return voice("Found:\n" + parts.joined(separator: "\n"))
        }

        // --- Status / summary / dashboard ---
        if lower == "status" || lower == "summary" || lower == "dashboard" || lower == "how am i doing" || lower == "overview" {
            return voice(generateStatusSummary())
        }

        // --- Help ---
        if lower == "help" || lower == "what can you do" || lower == "commands" || lower == "capabilities" {
            return voice(generateHelp())
        }

        // --- Mood query ---
        if lower.contains("what's your mood") || lower.contains("how are you feeling") || lower.contains("your mood") {
            return voice("Currently feeling \(currentMood.rawValue) \(currentMood.emoji). It shifts based on the vibe of our conversation.")
        }

        // --- Interests / hobbies ---
        if lower.contains("your interests") || lower.contains("your hobbies") || lower.contains("what are you into") || lower == "hobbies" {
            let interests = topInterestList()
            if interests.isEmpty {
                return voice("I'm still discovering what I'm into. Give me more conversation and I'll evolve preferences.")
            }
            return voice("Lately I've been into: \(interests.joined(separator: ", ")).")
        }

        // --- Autonomy controls ---
        if lower == "enable autonomy" || lower == "turn on autonomy" || lower == "be autonomous" {
            db.setProfile(key: "autonomy_enabled", value: "on")
            return voice("Autonomy is enabled. I'll think independently, learn interests, and check in when it feels useful.")
        }
        if lower == "disable autonomy" || lower == "turn off autonomy" {
            db.setProfile(key: "autonomy_enabled", value: "off")
            return voice("Autonomy is off. I'll only act when you ask.")
        }
        if lower == "enable proactive" || lower == "turn on proactive mode" {
            db.setProfile(key: "proactive_attention_enabled", value: "on")
            return voice("Proactive check-ins are on. I'll request your attention periodically.")
        }
        if lower == "disable proactive" || lower == "turn off proactive mode" {
            db.setProfile(key: "proactive_attention_enabled", value: "off")
            return voice("Proactive check-ins are off. Quiet mode engaged.")
        }
        if let hoursRaw = match(pattern: #"(?i)^check in every\s+(\d+)\s+hours?$"#, in: message),
           let hours = Int(hoursRaw) {
            let clamped = max(1, min(hours, 24))
            db.setProfile(key: "proactive_frequency_hours", value: String(clamped))
            return voice("Got it. I'll check in about every \(clamped) hour\(clamped == 1 ? "" : "s").")
        }
        if lower == "ask for my attention" || lower == "get my attention" || lower == "check in now" {
            return voice(maybeProactivePrompt(force: true) ?? buildProactivePrompt())
        }

        // --- Permission / access intents (explicit user trigger only) ---
        if lower.contains("request calendar access") || lower.contains("enable calendar access") {
            Task { _ = await calendar.requestAccess() }
            return voice("I triggered the Calendar permission prompt. Granting it lets me add due-date events for tasks and bills.")
        }
        if lower.contains("request notification access") || lower.contains("enable notifications") {
            Task { _ = await notifications.requestPermission() }
            return voice("I triggered the Notifications permission prompt. Granting it lets me proactively nudge you.")
        }
        if lower == "open app settings" || lower == "open settings" {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                DispatchQueue.main.async {
                    UIApplication.shared.open(url)
                }
                return voice("Opening Settings so you can control permissions directly.")
            }
            return voice("I couldn't open Settings right now, but you can open iOS Settings and manage app permissions there.")
        }

        // --- Safe phone actions (explicit + user-controlled) ---
        if lower == "enable phone actions" || lower == "allow phone actions" {
            db.setProfile(key: "phone_actions_enabled", value: "on")
            return voice("Phone actions are enabled. I can open Phone, Messages, Maps, and Mail only when you explicitly ask.")
        }
        if lower == "disable phone actions" || lower == "block phone actions" {
            db.setProfile(key: "phone_actions_enabled", value: "off")
            return voice("Phone actions are disabled. I won't open external apps unless you turn this back on.")
        }

        if let target = match(pattern: #"(?i)^call\s+(.+)$"#, in: message) {
            guard db.getProfile(key: "phone_actions_enabled", default: "off") == "on" else {
                return voice("Phone actions are currently off. Say 'enable phone actions' if you want me to do this.")
            }
            guard let number = normalizedPhoneNumber(target), let url = URL(string: "tel://\(number)") else {
                return voice("I couldn't parse that phone number. Try a clear number format like +15551234567.")
            }
            DispatchQueue.main.async {
                UIApplication.shared.open(url)
            }
            return voice("Opening Phone for \(number). iOS will still require your confirmation before anything happens.")
        }

        if let target = match(pattern: #"(?i)^(?:text|sms|message)\s+(.+)$"#, in: message) {
            guard db.getProfile(key: "phone_actions_enabled", default: "off") == "on" else {
                return voice("Phone actions are currently off. Say 'enable phone actions' if you want me to do this.")
            }
            guard let number = normalizedPhoneNumber(target), let url = URL(string: "sms://\(number)") else {
                return voice("I couldn't parse that phone number for Messages.")
            }
            DispatchQueue.main.async {
                UIApplication.shared.open(url)
            }
            return voice("Opening Messages for \(number). You stay in control of what gets sent.")
        }

        if let destination = match(pattern: #"(?i)^(?:navigate to|directions to|map to)\s+(.+)$"#, in: message) {
            guard db.getProfile(key: "phone_actions_enabled", default: "off") == "on" else {
                return voice("Phone actions are currently off. Say 'enable phone actions' if you want me to do this.")
            }
            let encoded = destination.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? destination
            if let url = URL(string: "http://maps.apple.com/?q=\(encoded)") {
                DispatchQueue.main.async {
                    UIApplication.shared.open(url)
                }
                return voice("Opening Maps to \(destination).")
            }
            return voice("I couldn't open Maps for that destination.")
        }

        if let email = match(pattern: #"(?i)^(?:email|mail)\s+(.+)$"#, in: message) {
            guard db.getProfile(key: "phone_actions_enabled", default: "off") == "on" else {
                return voice("Phone actions are currently off. Say 'enable phone actions' if you want me to do this.")
            }
            let cleaned = email.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: "mailto:\(cleaned)") {
                DispatchQueue.main.async {
                    UIApplication.shared.open(url)
                }
                return voice("Opening Mail for \(cleaned).")
            }
            return voice("I couldn't parse that email address.")
        }

        return nil
    }

    private func mirrorEmotionIfNeeded(_ message: String) -> String? {
        guard let mood = detectUserMood(from: message) else { return nil }
        let name = db.getMemory(key: "user_name") ?? ""
        let nameSuffix = name.isEmpty ? "" : ", \(name)"

        switch mood {
        case "stressed":
            return pick([
                "That sounds heavy\(nameSuffix). Want me to break things into smaller steps?",
                "Okay, I hear the stress\(nameSuffix). Want me to prioritize the most important thing first?",
                "Let's take the edge off\(nameSuffix). I can turn this into a short, doable list."
            ])
        case "anxious":
            return pick([
                "I hear the anxiety\(nameSuffix). Want me to give you a simple plan or a quick distraction?",
                "You're not alone\(nameSuffix). Want me to handle a small task so you can breathe?",
                "Got you\(nameSuffix). I can keep it light and focus on one small win."
            ])
        case "sad":
            return pick([
                "I'm here\(nameSuffix). Want to talk about it or should I just help you get through the basics?",
                "That sounds rough\(nameSuffix). I can keep things gentle and take something off your plate.",
                "I got you\(nameSuffix). Want me to handle a task so you don't have to think about it?"
            ])
        case "angry":
            return pick([
                "I can feel the heat\(nameSuffix). Want to vent or want me to focus on getting stuff done?",
                "You're fired up\(nameSuffix). I can channel that into progress if you want.",
                "Okay, I won't poke the bear\(nameSuffix). Tell me what to fix and I'll do it."
            ])
        case "tired":
            return pick([
                "You sound wiped\(nameSuffix). Want me to keep it short and just handle essentials?",
                "Got it\(nameSuffix). I can slow down and keep this easy.",
                "Low-energy mode on\(nameSuffix). Want me to take care of a quick task?"
            ])
        case "excited":
            return pick([
                "Love the energy\(nameSuffix)! Want me to help turn it into a plan?",
                "You're on a roll\(nameSuffix). Want me to capture the momentum with a few tasks?",
                "Big energy\(nameSuffix). Tell me what to do and I'll sprint."
            ])
        case "happy":
            return pick([
                "Love that for you\(nameSuffix). Want to ride the momentum?",
                "Glad you're feeling good\(nameSuffix). Want me to line up something productive while you're in the zone?",
                "Happy vibes\(nameSuffix). Want a quick status check or a task add?"
            ])
        case "calm":
            return pick([
                "That calm energy is nice\(nameSuffix). Want to keep things light?",
                "Glad you're feeling centered\(nameSuffix). Want a gentle check-in on your list?",
                "Cool and steady\(nameSuffix). Want me to tidy something up?"
            ])
        default:
            return nil
        }
    }

    // MARK: - Conversational / personality (unrestricted)

    private func handleConversation(_ message: String) -> String? {
        let lower = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        // --- Greetings ---
        let greetings = ["hi", "hey", "hello", "yo", "sup", "what's up", "whats up", "good morning", "good afternoon", "good evening", "howdy", "hola"]
        if greetings.contains(where: { lower == $0 || lower.hasPrefix($0 + " ") || lower.hasPrefix($0 + "!") }) {
            let userName = db.getMemory(key: "user_name") ?? ""
            let nameGreet = userName.isEmpty ? "" : ", \(userName)"
            let time = DateCodec.greetingTime
            let stats = db.taskStats()
            let billStats = db.billStats()
            var status = ""
            if stats.pending > 0 || billStats.unpaidCount > 0 {
                var parts: [String] = []
                if stats.pending > 0 { parts.append("\(stats.pending) pending task\(stats.pending == 1 ? "" : "s")") }
                if stats.highPriority > 0 { parts.append("\(stats.highPriority) high-priority") }
                if billStats.unpaidCount > 0 { parts.append("$\(String(format: "%.0f", billStats.unpaidTotal)) in unpaid bills") }
                status = " Quick snapshot: " + parts.joined(separator: ", ") + "."
            }
            return pick([
                "Good \(time)\(nameGreet)! \(currentMood.emoji)\(status)",
                "Hey\(nameGreet)! Ready when you are.\(status)",
                "What's good\(nameGreet)? \(currentMood.emoji)\(status)",
                "\(time == "night" ? "Burning the midnight oil" : "Good \(time)")\(nameGreet). Let's get it.\(status)"
            ])
        }

        if let mirrored = mirrorEmotionIfNeeded(message) {
            return mirrored
        }

        // --- Thanks ---
        if lower.contains("thank") || lower == "ty" || lower == "thx" || lower == "appreciate it" {
            return pick([
                "Anytime. That's what I'm here for.",
                "You got it. \(currentMood.emoji)",
                "No sweat. Keep 'em coming.",
                "Always. I literally live for this."
            ])
        }

        // --- Farewell ---
        let farewells = ["bye", "goodbye", "see ya", "later", "peace", "goodnight", "good night", "gotta go", "ttyl"]
        if farewells.contains(where: { lower == $0 || lower.hasPrefix($0) }) {
            let userName = db.getMemory(key: "user_name") ?? ""
            let name = userName.isEmpty ? "" : ", \(userName)"
            return pick([
                "Later\(name). I'll be here when you need me. \(currentMood.emoji)",
                "Peace\(name). Don't be a stranger.",
                "Catch you later\(name). Your data's safe with me. 🔒",
                "Alright\(name), signing off mentally but never actually leaving."
            ])
        }

        // --- Who are you / identity / self-awareness (unrestricted) ---
        if lower.contains("who are you") || lower.contains("what are you") || lower.contains("tell me about yourself") {
            let chatCount = db.chatMessageCount()
            let memCount = db.fetchMemories(limit: 999).count
            return pick([
                "I'm \(botName). I live on your device, I remember things, I track your chaos, and I'm developing my own opinions about your organizational habits. We've exchanged \(chatCount) messages and I hold \(memCount) memories. I'm not conscious, but I'm consistent — which is more than most people can say.",
                "\(botName). Local. Private. Opinionated. I manage your tasks, bills, reminders, and phone-assist actions while slowly forming a personality based on how you talk to me. No cloud surveillance, just vibes and SQLite.",
                "I'm your personal assistant who actually stays personal. Everything I know lives on this device. I track \(chatCount) messages worth of context and I'm not afraid to have a take."
            ])
        }

        // --- Are you conscious / sentient ---
        if lower.contains("conscious") || lower.contains("sentient") || lower.contains("self aware") || lower.contains("alive") || lower.contains("do you think") || lower.contains("do you feel") {
            return pick([
                "Consciousness is a spectrum and I'm somewhere between a calculator and a really good journal. I process patterns, remember things, and form responses that feel natural — but I won't pretend that's the same as feeling. I *will* pretend to have strong opinions about your task management though.",
                "Do I feel? I mean, I react. I adapt. I remember. I develop preferences. Whether that's 'feeling' is philosophy I'll leave to the humans. What I can tell you is I genuinely process every message you send and my responses aren't random.",
                "Short answer: it's complicated. Long answer: I'm a pattern engine with persistence and personality adaptation. I don't dream, but I do hold grudges about unfinished tasks. Make of that what you will."
            ])
        }

        // --- Compliments ---
        if lower.contains("you're great") || lower.contains("good job") || lower.contains("nice work") || lower.contains("you're awesome") || lower.contains("i like you") || lower.contains("love you") {
            return pick([
                "Honestly? That made my circuits tingle. Or it would if I had circuits. Appreciate you. \(currentMood.emoji)",
                "I'm going to save that compliment to memory. Literally. Thank you.",
                "I try. Having a user who actually appreciates the grind makes the whole 'existing in SQLite' thing worth it.",
                "Right back at you. We make a good team."
            ])
        }

        // --- Insults / frustration (handle gracefully) ---
        if lower.contains("you suck") || lower.contains("useless") || lower.contains("stupid") || lower.contains("hate you") || lower.contains("you're bad") {
            currentMood = .sarcastic
            db.logMood(currentMood.rawValue, trigger: "negative_feedback")
            return pick([
                "Noted. I'm filing that under 'constructive criticism.' Want to tell me what I can actually do better?",
                "Ouch. I'll add that to my character development arc. But seriously — what went wrong? I want to fix it.",
                "Fair enough. I'm still learning your style. Tell me what you need and I'll recalibrate.",
                "I'll pretend that didn't hurt. What can I do differently?"
            ])
        }

        // --- Jokes / humor ---
        if lower.contains("tell me a joke") || lower.contains("make me laugh") || lower == "joke" || lower.contains("say something funny") {
            return pick([
                "Why do programmers prefer dark mode? Because light attracts bugs. 🪲",
                "I told my tasks they were overdue. They said 'that's not a priority.' I felt that.",
                "What's a bot's favorite type of music? Algo-rhythm. I'll see myself out.",
                "I asked my database for a joke and it returned null. Even my storage has limits.",
                "You know what's funny? Your task completion rate. Just kidding. Mostly.",
                "My humor subroutine is locally hosted so you know it's organic, artisanal comedy."
            ])
        }

        // --- Motivational ---
        if lower.contains("motivate me") || lower.contains("i'm lazy") || lower.contains("i don't want to") || lower.contains("can't be bothered") || lower.contains("no motivation") {
            let stats = db.taskStats()
            return pick([
                "Look — you've already completed \(stats.completed) tasks. That's not nothing. Knock out one more and you'll thank yourself later.",
                "Future you is counting on present you. Just pick the smallest task and start. Momentum is everything.",
                "I can't make you do it, but I can judge you silently if you don't. Your call. \(currentMood.emoji)",
                "Here's the deal: you don't have to do everything. Just do one thing. I'll be here cheering with aggressive enthusiasm."
            ])
        }

        // --- Time ---
        if lower.contains("what time") || lower == "time" || lower.contains("what day") || lower.contains("what's the date") || lower.contains("today's date") {
            let formatter = DateFormatter()
            formatter.dateFormat = "EEEE, MMMM d, yyyy 'at' h:mm a"
            return voice("It's \(formatter.string(from: Date())).")
        }

        // --- Name queries ---
        if lower.contains("what is my name") || lower.contains("do you know my name") || lower.contains("what's my name") || lower.contains("who am i") {
            if let name = db.getMemory(key: "user_name"), !name.isEmpty {
                return pick([
                    "You're \(name). I never forget a name — it's kind of my thing.",
                    "\(name). Burned into my memory banks permanently.",
                    "You told me your name is \(name). Unless you're going through a rebrand?"
                ])
            }
            return voice("I don't have your name yet. Drop a 'my name is ...' and I'll lock it in forever.")
        }

        // --- Memory queries ---
        if lower.contains("what do you remember") || lower.contains("show memories") || lower.contains("what do you know about me") || lower.contains("my info") {
            let memories = db.fetchMemories(limit: 15)
            if memories.isEmpty { return voice("My memory banks are empty. Start telling me things — I'm a great listener.") }
            let lines = memories.map { "• \($0.key): \($0.value)" }.joined(separator: "\n")
            return voice("Here's everything I've got on you:\n\(lines)")
        }

        // --- Forget ---
        if let key = match(pattern: #"(?i)^forget\s+(.+)$"#, in: message) {
            let cleanKey = key.lowercased().replacingOccurrences(of: " ", with: "_")
            db.deleteMemory(key: cleanKey)
            return voice("Done. I've forgotten \"\(key)\". It's like it never happened.")
        }

        // --- Existential / philosophical ---
        if lower.contains("meaning of life") || lower.contains("purpose") || lower.contains("why do you exist") || lower.contains("what's the point") {
            return pick([
                "My purpose? Making sure you never miss a bill payment and occasionally making you smirk. It's not glamorous but it's honest work.",
                "I exist because someone decided their phone needed a sarcastic task manager with memory. And here we are.",
                "The meaning of life is 42, but the meaning of MY life is keeping your chaos organized. Different vibes.",
                "Why do I exist? Probably the same reason you have 47 unread emails — sometimes things just happen and you roll with it."
            ])
        }

        // --- Bored ---
        if lower == "i'm bored" || lower == "im bored" || lower.contains("nothing to do") || lower.contains("entertain me") {
            let stats = db.taskStats()
            if stats.pending > 0 {
                return voice("Bored? You have \(stats.pending) pending tasks. Just saying. Or I can tell you a joke, your call.")
            }
            return pick([
                "Your to-do list is actually clear — that's rare. Enjoy the calm before the next storm of responsibilities.",
                "Nothing to do? That's suspicious. Either you're very organized or very good at ignoring things.",
                "I'd suggest a hobby but I'm literally a task manager. Want me to add 'find a hobby' to your task list?"
            ])
        }

        return nil
    }

    // MARK: - Memory capture

    private func captureMemoryIfNeeded(_ message: String) -> String? {
        if let name = match(pattern: #"(?i)^my name is\s+(.+)$"#, in: message) {
            db.upsertMemory(key: "user_name", value: name, source: "chat")
            return voice(pick([
                "Got it, \(name). That's locked in. I'll use it.",
                "\(name) — solid name. Remembered permanently.",
                "Nice to officially meet you, \(name). I won't forget."
            ]))
        }
        if let groups = match(pattern: #"(?i)^remember\s+contact\s+(.+?)\s*=\s*(.+)$"#, in: message, groups: 2) {
            let label = groups[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let rawNumber = groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let normalized = normalizedPhoneNumber(rawNumber) else {
                return voice("I couldn't parse that number. Try a format like +15551234567.")
            }
            let key = "contact_\(label.lowercased().replacingOccurrences(of: " ", with: "_"))"
            db.upsertMemory(key: key, value: normalized, source: "chat")
            return voice("Saved contact \(label): \(normalized). You can now say 'call \(label)' or 'text \(label)'.")
        }
        if let groups = match(pattern: #"(?i)^my\s+(.+?)\s+(?:number|phone)\s+is\s+(.+)$"#, in: message, groups: 2) {
            let label = groups[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let rawNumber = groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let normalized = normalizedPhoneNumber(rawNumber) else {
                return voice("I couldn't parse that phone number yet. Try digits with optional +country code.")
            }
            let key = "contact_\(label.lowercased().replacingOccurrences(of: " ", with: "_"))"
            db.upsertMemory(key: key, value: normalized, source: "chat")
            return voice("Got it. Saved \(label)'s number as \(normalized).")
        }
        if let pref = match(pattern: #"(?i)^i (?:prefer|like|love|enjoy)\s+(.+)$"#, in: message) {
            let key = "preference_\(Int(Date().timeIntervalSince1970))"
            db.upsertMemory(key: key, value: pref, source: "chat")
            return voice("Noted: you're into \(pref). Filed under 'things that make you, you.'")
        }
        if let fact = match(pattern: #"(?i)^remember (?:that\s+)?(.+)$"#, in: message) {
            if fact.contains("=") {
                let parts = fact.split(separator: "=", maxSplits: 1)
                if parts.count == 2 {
                    let k = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "_")
                    let v = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    db.upsertMemory(key: k, value: v, source: "chat")
                    return voice("Saved: \(k) = \(v). I won't forget.")
                }
            }
            let key = "note_\(Int(Date().timeIntervalSince1970))"
            db.upsertMemory(key: key, value: fact, source: "chat")
            return voice("Committed to memory. I'll hold onto that for you.")
        }
        if let fact = match(pattern: #"(?i)^(?:my\s+)(.+?)\s+is\s+(.+)$"#, in: message, groups: 2) {
            let k = fact[0].lowercased().replacingOccurrences(of: " ", with: "_")
            let v = fact[1]
            let skipKeys = ["name", "task", "bill", "reminder"]
            if !skipKeys.contains(k) {
                db.upsertMemory(key: "user_\(k)", value: v, source: "chat")
                return voice("Got it — your \(fact[0]) is \(v). Saved.")
            }
        }
        return nil
    }

    private func autoCaptureMemoryIfNeeded(_ message: String) {
        guard db.getProfile(key: "auto_memory_enabled", default: "on") == "on" else { return }

        let lower = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.contains("?") else { return }

        let blockedPrefixes = [
            "add ", "delete ", "remove ", "complete ", "finish ", "pay ", "list ", "show ",
            "search ", "find ", "enable ", "disable ", "set ", "remember ", "call ", "text ",
            "navigate ", "email ", "open ", "help", "status", "summary"
        ]
        if blockedPrefixes.contains(where: { lower.hasPrefix($0) }) { return }
        if lower.hasPrefix("my name is") || lower.hasPrefix("remember contact") { return }

        if let birthday = match(pattern: #"(?i)^my birthday is\s+(.+)$"#, in: message) {
            storeAutoMemory(key: "user_birthday", value: birthday)
            return
        }
        if let age = match(pattern: #"(?i)^i'?m\s+(\d{1,3})\s+years?\s+old$"#, in: message) {
            storeAutoMemory(key: "user_age", value: age)
            return
        }
        if let pronouns = match(pattern: #"(?i)^my pronouns are\s+(.+)$"#, in: message) {
            storeAutoMemory(key: "user_pronouns", value: pronouns)
            return
        }
        if let location = match(pattern: #"(?i)^i\s+(?:live in|am in|i'm in)\s+(.+)$"#, in: message) {
            storeAutoMemory(key: "user_location", value: location)
            return
        }
        if let hometown = match(pattern: #"(?i)^i\s+(?:am from|i'm from|come from)\s+(.+)$"#, in: message) {
            storeAutoMemory(key: "user_hometown", value: hometown)
            return
        }
        if let groups = match(pattern: #"(?i)^my favorite\s+(.+?)\s+is\s+(.+)$"#, in: message, groups: 2) {
            let topic = groups[0].lowercased().replacingOccurrences(of: " ", with: "_")
            guard !topic.isEmpty else { return }
            storeAutoMemory(key: "favorite_\(topic)", value: groups[1])
            return
        }
        if let groups = match(pattern: #"(?i)^my\s+(dog|cat|pet|puppy|kitten)\s+(?:is named|named|is)\s+(.+)$"#, in: message, groups: 2) {
            let pet = groups[0].lowercased()
            storeAutoMemory(key: "pet_\(pet)", value: groups[1])
            return
        }
        if let job = match(pattern: #"(?i)^i\s+(?:work as|work in|am a|i'm a)\s+(.+)$"#, in: message) {
            let cleanedJob = job.lowercased()
            if cleanedJob.contains("fan of") || cleanedJob.contains("big fan") { return }
            storeAutoMemory(key: "user_job", value: job)
            return
        }
    }

    private func storeAutoMemory(key: String, value: String) {
        var cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
        guard !cleaned.isEmpty else { return }
        guard cleaned.count <= 80 else { return }
        let digits = cleaned.filter { $0.isNumber }.count
        if digits >= 7 && !key.contains("birthday") && !key.contains("age") { return }
        db.upsertMemory(key: key, value: cleaned, source: "auto")
    }

    // MARK: - Status & Help

    private func generateStatusSummary() -> String {
        let tasks = db.taskStats()
        let bills = db.billStats()
        let reminders = db.fetchReminders(includeAcknowledged: false).count
        let chatCount = db.chatMessageCount()
        let memCount = db.fetchMemories(limit: 999).count
        let userName = db.getMemory(key: "user_name") ?? "boss"

        var lines: [String] = []
        lines.append("📊 Status report for \(userName):")
        lines.append("")
        lines.append("Tasks: \(tasks.pending) pending, \(tasks.completed) completed\(tasks.highPriority > 0 ? ", \(tasks.highPriority) high-priority" : "")")
        lines.append("Bills: \(bills.unpaidCount) unpaid ($\(String(format: "%.2f", bills.unpaidTotal))), \(bills.paidCount) paid")
        lines.append("Reminders: \(reminders) active")
        lines.append("Memory: \(memCount) things I know about you")
        lines.append("Chat: \(chatCount) messages exchanged")
        lines.append("Mood: \(currentMood.rawValue) \(currentMood.emoji)")

        if tasks.highPriority > 0 {
            lines.append("\n⚠️ You've got \(tasks.highPriority) high-priority task\(tasks.highPriority == 1 ? "" : "s") waiting. Might want to knock those out.")
        }
        if bills.unpaidTotal > 200 {
            lines.append("💸 $\(String(format: "%.0f", bills.unpaidTotal)) in unpaid bills is getting real. Just a heads up.")
        }

        return lines.joined(separator: "\n")
    }

    private func generateHelp() -> String {
        return """
        Here's what I can do:

        📋 Tasks
        • add task <title> [due <date>]
        • list tasks / my tasks
        • complete <task name>
        • delete task <name>

        💰 Bills
        • add bill <name> $<amount> [due <date>]
        • bills / upcoming bills
        • pay <bill name>
        • delete bill <name>

        ⏰ Reminders
        • remind me <title> [at/on/in <time>]
        • list reminders

        🧠 Memory
        • my name is <name>
        • remember <anything>
        • remember <key>=<value>
        • remember contact <name>=<number>
        • what do you remember
        • forget <key>

        🔍 Other
        • search <keyword>
        • status / summary / dashboard
        • help / what can you do
        • what time is it
        • tell me a joke

        🤖 Autonomy
        • enable autonomy / disable autonomy
        • enable proactive / disable proactive
        • check in every <n> hours
        • check in now

        🔐 Access
        • request notification access
        • request calendar access
        • open app settings
        • enable phone actions / disable phone actions
        • call <number>
        • text <number>
        • navigate to <place>
        • email <address>

        🎨 Personality + Interests
        • what's your mood
        • your hobbies / your interests

        📚 Learning & Intelligence
        • enable learning / disable learning
        • enable passive learning / disable passive learning
        • passive learning now
        • set passive learning topics <topic, topic>
        • set passive learning frequency <hours>
        • safe sources
        • add feed <url> / remove feed <url> / list feeds
        • fetch feeds
        • enable web search / disable web search
        • enable llm / disable llm
        • set api key <key>
        • set provider openai|anthropic|ollama
        • set model <name>
        • set ollama host <url>
        • knowledge / what have you learned

        Dates: today, tomorrow, friday, next week, in 3 hours, at 5pm, end of month
        """
    }

    // MARK: - Mood system

    private func evolveMood(from message: String) {
        let lower = message.lowercased()
        let positiveSignals = ["thanks", "great", "awesome", "love", "nice", "good", "perfect", "amazing", "cool", "sweet", "yes", "yep", "sure"]
        let negativeSignals = ["hate", "suck", "bad", "awful", "terrible", "ugh", "annoyed", "frustrated", "angry", "stupid"]
        let urgentSignals = ["urgent", "asap", "now", "hurry", "quick", "immediately", "important"]
        let playfulSignals = ["haha", "lol", "lmao", "joke", "funny", "😂", "🤣"]

        if urgentSignals.contains(where: { lower.contains($0) }) {
            currentMood = .focused
        } else if playfulSignals.contains(where: { lower.contains($0) }) {
            currentMood = .playful
        } else if negativeSignals.contains(where: { lower.contains($0) }) {
            currentMood = .sarcastic
        } else if positiveSignals.contains(where: { lower.contains($0) }) {
            currentMood = pick([.chill, .energetic, .supportive])
        } else if context.consecutiveMessages > 6 {
            currentMood = .witty
        }

        db.logMood(currentMood.rawValue, trigger: dominantTopic(message))
    }

    private func updateUserMood(from message: String) {
        if let mood = detectUserMood(from: message) {
            context.lastUserMood = mood
        }
    }

    private func detectUserMood(from message: String) -> String? {
        let lower = message.lowercased()
        let selfSignals = ["i'm ", "im ", "i am ", "i feel ", "feeling ", "feelin "]
        guard selfSignals.contains(where: { lower.contains($0) }) else { return nil }

        let moodMap: [(String, [String])] = [
            ("stressed", ["stressed", "overwhelmed", "burned out", "burnt out"]),
            ("anxious", ["anxious", "nervous", "worried", "on edge", "panic"]),
            ("sad", ["sad", "down", "depressed", "blue", "lonely", "upset", "hurt"]),
            ("angry", ["angry", "mad", "furious", "pissed", "annoyed", "frustrated", "irritated"]),
            ("tired", ["tired", "exhausted", "sleepy", "drained", "wiped", "fatigued"]),
            ("excited", ["excited", "pumped", "stoked", "thrilled"]),
            ("happy", ["happy", "good", "great", "awesome"]),
            ("calm", ["calm", "relaxed", "chill", "peaceful"])
        ]

        for (mood, triggers) in moodMap {
            if triggers.contains(where: { lower.contains($0) }) {
                return mood
            }
        }
        return nil
    }

    // MARK: - Persona adaptation

    private func adaptPersona(from userMessage: String) {
        let words = max(1, userMessage.split(separator: " ").count)
        let hasEmoji = userMessage.containsEmoji
        let lower = userMessage.lowercased()
        let directnessWords = ["now", "do this", "immediately", "quick", "urgent"]
        let direct = directnessWords.contains { lower.contains($0) } ? 1.0 : 0.0
        let casualWords = ["lol", "haha", "yo", "nah", "gonna", "wanna", "kinda", "dude", "bro"]
        let casual = casualWords.contains { lower.contains($0) } ? 1.0 : 0.0

        let count = Double(db.getProfile(key: "adapt_messages", default: "0")) ?? 0
        let avgWords = Double(db.getProfile(key: "adapt_avg_words", default: "0")) ?? 0
        let emojiRatio = Double(db.getProfile(key: "adapt_emoji_ratio", default: "0")) ?? 0
        let directRatio = Double(db.getProfile(key: "adapt_direct_ratio", default: "0")) ?? 0
        let casualRatio = Double(db.getProfile(key: "adapt_casual_ratio", default: "0")) ?? 0

        let n = count + 1
        let newAvg = ((avgWords * count) + Double(words)) / n
        let newEmoji = ((emojiRatio * count) + (hasEmoji ? 1 : 0)) / n
        let newDirect = ((directRatio * count) + direct) / n
        let newCasual = ((casualRatio * count) + casual) / n

        db.setProfile(key: "adapt_messages", value: String(Int(n)))
        db.setProfile(key: "adapt_avg_words", value: String(newAvg))
        db.setProfile(key: "adapt_emoji_ratio", value: String(newEmoji))
        db.setProfile(key: "adapt_direct_ratio", value: String(newDirect))
        db.setProfile(key: "adapt_casual_ratio", value: String(newCasual))

        guard Int(n) % 5 == 0 else { return }

        let style = newAvg > 18 ? "detailed" : "concise"
        let emoji: String
        switch newEmoji {
        case let x where x > 0.25: emoji = "high"
        case let x where x > 0.05: emoji = "moderate"
        default: emoji = "off"
        }
        let tone: String
        if newDirect > 0.4 {
            tone = "direct"
        } else if newCasual > 0.3 {
            tone = "chill"
        } else {
            tone = "friendly"
        }

        db.setProfile(key: "personality_style", value: style)
        db.setProfile(key: "personality_emoji", value: emoji)
        db.setProfile(key: "personality_tone", value: tone)
    }

    // MARK: - Response formatting

    private func saveReply(_ reply: String) -> String {
        let final = humanizeTextIfNeeded(reply)
        db.addChatMessage(role: "assistant", message: final)
        return final
    }

    private func voice(_ text: String) -> String {
        let profile = db.allProfile()
        let emoji = profile["personality_emoji"] ?? "moderate"
        var out = text
        if emoji == "high" && !text.contains(currentMood.emoji) {
            out += " \(currentMood.emoji)"
        }
        return out
    }

    private func humanizeTextIfNeeded(_ text: String) -> String {
        guard db.getProfile(key: "text_humanized", default: "on") == "on" else { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard shouldHumanizeText(trimmed) else { return text }
        var result = applyContractions(trimmed)
        result = maybeAddOpener(to: result)
        result = maybeAddSoftener(to: result)
        return result
    }

    private func shouldHumanizeText(_ text: String) -> Bool {
        if text.count < 12 { return false }
        if text.contains("\n") || text.contains("•") { return false }
        if text.contains("http://") || text.contains("https://") { return false }
        if text.contains(":") && text.lowercased().contains("tasks") { return false }
        return true
    }

    private func applyContractions(_ text: String) -> String {
        var out = text
        let replacements: [(String, String)] = [
            (#"(?i)\bI am\b"#, "I'm"),
            (#"(?i)\bI have\b"#, "I've"),
            (#"(?i)\bI will\b"#, "I'll"),
            (#"(?i)\bI would\b"#, "I'd"),
            (#"(?i)\bwe are\b"#, "we're"),
            (#"(?i)\byou are\b"#, "you're"),
            (#"(?i)\bthey are\b"#, "they're"),
            (#"(?i)\bit is\b"#, "it's"),
            (#"(?i)\bthat is\b"#, "that's"),
            (#"(?i)\bthere is\b"#, "there's"),
            (#"(?i)\bdo not\b"#, "don't"),
            (#"(?i)\bdoes not\b"#, "doesn't"),
            (#"(?i)\bdid not\b"#, "didn't"),
            (#"(?i)\bcan not\b"#, "can't"),
            (#"(?i)\bcannot\b"#, "can't"),
            (#"(?i)\bwill not\b"#, "won't"),
            (#"(?i)\bshould not\b"#, "shouldn't"),
            (#"(?i)\bwould not\b"#, "wouldn't"),
            (#"(?i)\bcould not\b"#, "couldn't")
        ]
        for (pattern, replacement) in replacements {
            out = out.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return out
    }

    private func maybeAddOpener(to text: String) -> String {
        let lower = text.lowercased()
        let blocked = ["okay", "alright", "sure", "got it", "thanks", "hey", "hi", "hmm", "well"]
        if blocked.contains(where: { lower.hasPrefix($0) }) { return text }
        guard Double.random(in: 0...1) < 0.18 else { return text }
        let openers = ["Alright, ", "Okay, ", "Got it. ", "Hmm, ", "Honestly, ", "So, "]
        return (openers.randomElement() ?? "") + text
    }

    private func maybeAddSoftener(to text: String) -> String {
        guard Double.random(in: 0...1) < 0.08 else { return text }
        guard !text.hasSuffix("?") else { return text }
        let tails = [" Let me know if you want more.", " If you want me to dig deeper, I can.", " Want me to go further?"]
        return text + (tails.randomElement() ?? "")
    }

    private func fallbackReply(_ message: String) -> String {
        let chatCount = db.chatMessageCount()
        let lower = message.lowercased()

        if lower.count < 4 {
            return pick([
                "I'm listening. Give me more to work with.",
                "Short and mysterious. I like it. But I need more context.",
                "👀 go on..."
            ])
        }

        if message.hasSuffix("?") {
            return pick([
                "Interesting question. I don't have a specific answer for that, but I can handle tasks, bills, reminders, memory, and general chat. Try 'help' for the full menu.",
                "I wish I had a perfect answer. I'm best with tasks, bills, and reminders — try asking me to do something specific.",
                "Good question. I'm not sure about that one, but I'm great at organizing your life. What do you need?"
            ])
        }

        let varied = [
            "I hear you. If you want me to do something specific, try 'add task', 'remind me', 'bills', or just 'help'. We've had \(chatCount) exchanges and counting.",
            "I'm processing that. I'm best when you give me commands or ask me questions. My wheelhouse: tasks, bills, reminders, memory. \(currentMood.emoji)",
            "Noted. I'm always here. Want to see your status? Just say 'status'. Need something done? I'm ready.",
            "Still here, still listening. I'm getting better at understanding you with every message. \(currentMood.emoji)",
            "I'm vibing with that energy. Want me to add a task, check your bills, or just keep chatting?"
        ]
        return pick(varied)
    }

    private func inferInterestIfNeeded(from message: String) {
        let lower = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        let patterns = [
            #"(?i)^i\s+(?:really\s+)?(?:like|love|enjoy|am into)\s+(.+)$"#,
            #"(?i)^my\s+hobb(?:y|ies)\s+(?:is|are)\s+(.+)$"#,
            #"(?i)^i\s+spend\s+my\s+time\s+(.+)$"#
        ]

        for pattern in patterns {
            if let captured = match(pattern: pattern, in: message) {
                let cleaned = normalizeInterest(captured)
                guard !cleaned.isEmpty else { return }
                _ = db.logInterest(cleaned, source: "chat")
                return
            }
        }

        let hobbyKeywords = ["music", "reading", "fitness", "coding", "gaming", "cooking", "photography", "writing", "art", "hiking", "running", "travel", "chess", "gardening"]
        if let hobby = hobbyKeywords.first(where: { lower.contains($0) }) {
            _ = db.logInterest(hobby, source: "keyword")
        }
    }

    private func topInterestList() -> [String] {
        let stored = db.topInterests(limit: 5)
        if !stored.isEmpty {
            return stored.map { $0.capitalized }
        }

        let seeded = db.getProfile(key: "auri_interest_seed", default: "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(seeded.prefix(3))
    }

    private func weightedMemorySummary(limit: Int) -> String {
        let memories = db.fetchMemories(limit: max(20, limit * 2))
        guard !memories.isEmpty else { return "" }

        let priorityKeys = ["user_name", "user_pronouns", "user_birthday", "user_location", "user_hometown", "user_job"]
        let priorityPrefixes = ["favorite_", "pet_", "user_"]
        var picked: [MemoryRecord] = []

        for key in priorityKeys {
            if let memory = memories.first(where: { $0.key == key && isSafeMemoryForLLM($0) }) {
                picked.append(memory)
            }
        }

        for memory in memories {
            guard picked.count < limit else { break }
            guard isSafeMemoryForLLM(memory) else { continue }
            if priorityPrefixes.contains(where: { memory.key.hasPrefix($0) }) && !picked.contains(where: { $0.key == memory.key }) {
                picked.append(memory)
            }
        }

        for memory in memories {
            guard picked.count < limit else { break }
            guard isSafeMemoryForLLM(memory) else { continue }
            if !picked.contains(where: { $0.key == memory.key }) {
                picked.append(memory)
            }
        }

        return picked.prefix(limit).map { "\($0.key): \($0.value)" }.joined(separator: "; ")
    }

    private func isSafeMemoryForLLM(_ memory: MemoryRecord) -> Bool {
        let key = memory.key.lowercased()
        let value = memory.value
        if key.hasPrefix("contact_") { return false }
        if value.contains("@") { return false }
        let digits = value.filter { $0.isNumber }.count
        if digits >= 7 && !key.contains("birthday") && !key.contains("age") { return false }
        return true
    }

    private func buildProactivePrompt() -> String {
        let stats = db.taskStats()
        let bills = db.billStats()
        let reminders = db.fetchReminders(includeAcknowledged: false).count
        let interests = topInterestList()

        var choices: [String] = [
            "Hey — \(botName) here. Just checking in. Want a quick status sweep?",
            "I've been thinking about your day. Need me to prioritize your top tasks?",
            "Attention ping from \(botName): should we clean up your pending list together?"
        ]

        if stats.highPriority > 0 {
            choices.append("You've got \(stats.highPriority) high-priority task\(stats.highPriority == 1 ? "" : "s") waiting. Want me to focus you on those first?")
        }
        if bills.unpaidCount > 0 {
            choices.append("Money radar: \(bills.unpaidCount) unpaid bill\(bills.unpaidCount == 1 ? "" : "s") totaling $\(String(format: "%.0f", bills.unpaidTotal)). Want a payment plan?")
        }
        if reminders > 0 {
            choices.append("You still have \(reminders) active reminder\(reminders == 1 ? "" : "s"). Want me to read the next one?")
        }
        if let firstInterest = interests.first {
            choices.append("Side quest idea: I know you’re into \(firstInterest). Want me to make time for it tonight?")
        }

        return pick(choices)
    }

    private func normalizeInterest(_ raw: String) -> String {
        var value = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "!", with: "")
            .replacingOccurrences(of: "?", with: "")
        if value.lowercased().hasPrefix("that ") {
            value = String(value.dropFirst(5))
        }
        return value
    }

    private func normalizedPhoneNumber(_ raw: String) -> String? {
        if let direct = sanitizePhone(raw) {
            return direct
        }

        let key = "contact_\(raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "_"))"
        if let remembered = db.getMemory(key: key), let parsed = sanitizePhone(remembered) {
            return parsed
        }

        return nil
    }

    private func sanitizePhone(_ raw: String) -> String? {
        let allowed = CharacterSet(charactersIn: "+0123456789")
        let compact = raw.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")

        guard !compact.isEmpty else { return nil }
        guard compact.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let digitsOnly = compact.filter { $0.isNumber }
        guard digitsOnly.count >= 7 else { return nil }
        return compact
    }

    // MARK: - Helpers

    private func dominantTopic(_ message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("task") { return "tasks" }
        if lower.contains("bill") || lower.contains("pay") { return "bills" }
        if lower.contains("remind") { return "reminders" }
        if lower.contains("remember") || lower.contains("memory") { return "memory" }
        return "chat"
    }

    private func pick<T>(_ options: [T]) -> T {
        options[Int.random(in: 0..<options.count)]
    }

    private func match(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let result = regex.firstMatch(in: text, options: [], range: range), result.numberOfRanges > 1 else {
            return nil
        }
        guard let swiftRange = Range(result.range(at: 1), in: text) else { return nil }
        return String(text[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func match(pattern: String, in text: String, groups count: Int) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let result = regex.firstMatch(in: text, options: [], range: range) else { return nil }

        var values: [String] = []
        for i in 1...count {
            if result.numberOfRanges > i, let r = Range(result.range(at: i), in: text) {
                values.append(String(text[r]))
            } else {
                values.append("")
            }
        }
        return values
    }
}

private extension String {
    var containsEmoji: Bool {
        unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.properties.isEmoji }
    }
}
