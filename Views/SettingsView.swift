import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState

    @State private var profile: [String: String] = [:]
    @State private var memories: [MemoryRecord] = []

    @State private var faceIDEnabled = true
    @State private var syncEnabled = false

    @State private var calendarPermissionLabel = "Not requested"
    @State private var notificationPermissionLabel = "Not requested"
    @State private var availableVoices: [VoiceOption] = []
    @State private var rssFeeds: [RSSFeed] = []
    @State private var newFeedURL = ""
    @State private var apiKeyInput = ""

    var body: some View {
        Form {
            aboutSection
            securitySection
            permissionsSection
            autonomyAccessSection
            learningSection
            voiceSpeechSection
            humanizationSection
            personaSection
            adaptationStatsSection
            memorySection
            syncSection
        }
        .navigationTitle("Settings")
        .onAppear { loadState() }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section {
            let mood = BotMood(rawValue: appState.db.latestMood() ?? "chill") ?? .chill
            let chatCount = appState.db.chatMessageCount()
            let memCount = memories.count

            HStack(spacing: 14) {
                Text("🤖")
                    .font(.system(size: 40))
                VStack(alignment: .leading, spacing: 4) {
                    Text(profile["bot_name", default: "Auri"])
                        .font(.headline)
                    Text("Mood: \(mood.rawValue) \(mood.emoji)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("\(chatCount) messages  •  \(memCount) memories")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Security

    private var securitySection: some View {
        Section("Security") {
            Toggle("Face ID / passcode lock", isOn: Binding(
                get: { faceIDEnabled },
                set: { newValue in
                    faceIDEnabled = newValue
                    appState.setFaceIDEnabled(newValue)
                }
            ))

            if faceIDEnabled {
                Button("Test unlock now") {
                    Task {
                        await appState.authenticateIfNeeded(reason: "Authenticate Auri settings")
                    }
                }
            }
        }
    }

    // MARK: - Permissions

    private var permissionsSection: some View {
        Section("Permissions") {
            HStack {
                Label("Calendar", systemImage: "calendar")
                Spacer()
                Text(calendarPermissionLabel)
                    .foregroundStyle(.secondary)
            }

            Button("Request Calendar Access") {
                Task {
                    let granted = await appState.calendar.requestAccess()
                    calendarPermissionLabel = granted ? "Granted" : "Denied"
                }
            }

            HStack {
                Label("Notifications", systemImage: "bell")
                Spacer()
                Text(notificationPermissionLabel)
                    .foregroundStyle(.secondary)
            }

            Button("Request Notification Access") {
                Task {
                    let granted = await appState.notifications.requestPermission()
                    notificationPermissionLabel = granted ? "Granted" : "Denied"
                }
            }
        }
    }

    // MARK: - Voice & Speech

    private var voiceSpeechSection: some View {
        Section("Voice & Speech") {
            let currentVoiceId = profile["voice_identifier", default: ""]
            let currentVoiceName = availableVoices.first(where: { $0.id == currentVoiceId })?.name ?? "System Default"

            NavigationLink {
                voicePickerList
            } label: {
                HStack {
                    Text("Voice")
                    Spacer()
                    Text(currentVoiceName)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle("Humanized speech", isOn: boolProfileBinding("voice_humanized", defaultValue: true))

            Toggle("Conversational fillers", isOn: boolProfileBinding("voice_fillers", defaultValue: true))
            Text("Adds subtle 'Hmm' or 'Let me think' fillers before longer responses for a more human cadence.")
                .font(.caption)
                .foregroundStyle(.secondary)

            let rate = Double(profile["voice_rate", default: "0.93"]) ?? 0.93
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Speaking rate")
                    Spacer()
                    Text(String(format: "%.2f", rate))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { rate },
                    set: { newValue in
                        let clamped = max(0.5, min(1.5, newValue))
                        profile["voice_rate"] = String(format: "%.2f", clamped)
                        appState.db.setProfile(key: "voice_rate", value: String(format: "%.2f", clamped))
                    }
                ), in: 0.5...1.5, step: 0.01)
            }

            let pitch = Double(profile["voice_pitch", default: "1.06"]) ?? 1.06
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Pitch")
                    Spacer()
                    Text(String(format: "%.2f", pitch))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { pitch },
                    set: { newValue in
                        let clamped = max(0.5, min(2.0, newValue))
                        profile["voice_pitch"] = String(format: "%.2f", clamped)
                        appState.db.setProfile(key: "voice_pitch", value: String(format: "%.2f", clamped))
                    }
                ), in: 0.5...2.0, step: 0.01)
            }

            Button("Preview voice") {
                previewCurrentVoice()
            }

            Text("Humanized mode adds natural pauses, subtle pitch variation, and optional fillers so Auri sounds less robotic. Download Enhanced or Premium voices in iOS Settings > Accessibility > Spoken Content for best results.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var voicePickerList: some View {
        List {
            let selectedId = profile["voice_identifier", default: ""]

            Button {
                profile["voice_identifier"] = ""
                appState.db.setProfile(key: "voice_identifier", value: "")
            } label: {
                HStack {
                    Text("System Default")
                    Spacer()
                    if selectedId.isEmpty {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.blue)
                    }
                }
            }

            ForEach(availableVoices) { voice in
                Button {
                    profile["voice_identifier"] = voice.id
                    appState.db.setProfile(key: "voice_identifier", value: voice.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(voice.name)
                                .font(.body)
                            Text("\(voice.language) \u{2022} \(voice.quality)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if voice.id == selectedId {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.blue)
                        }
                    }
                }
            }
        }
        .navigationTitle("Choose Voice")
    }

    private func previewCurrentVoice() {
        let service = SpeechService()
        service.voiceIdentifier = {
            let v = profile["voice_identifier", default: ""]
            return v.isEmpty ? nil : v
        }()
        service.speakingRate = Float(profile["voice_rate", default: "0.93"]) ?? 0.93
        service.pitchMultiplier = Float(profile["voice_pitch", default: "1.06"]) ?? 1.06
        service.humanizedMode = profile["voice_humanized", default: "on"] == "on"
        service.fillersEnabled = profile["voice_fillers", default: "on"] == "on"
        service.speak("Hi there. I'm Auri, your personal assistant. This is how I'll sound when we talk.")
    }

    // MARK: - Learning & Intelligence

    private var learningSection: some View {
        Section("Learning & Intelligence") {
            Toggle("Enable learning", isOn: boolProfileBinding("learning_enabled", defaultValue: false))

            Toggle("Passive safe learning", isOn: Binding(
                get: { profile["passive_learning_enabled", default: "off"] == "on" },
                set: { newValue in
                    let value = newValue ? "on" : "off"
                    profile["passive_learning_enabled"] = value
                    appState.db.setProfile(key: "passive_learning_enabled", value: value)
                    if newValue && profile["learning_enabled", default: "off"] != "on" {
                        profile["learning_enabled"] = "on"
                        appState.db.setProfile(key: "learning_enabled", value: "on")
                    }
                }
            ))

            let passiveHours = max(1, min(48, Int(profile["passive_learning_frequency_hours", default: "12"]) ?? 12))
            Stepper("Passive learning frequency: \(passiveHours) hour\(passiveHours == 1 ? "" : "s")", value: Binding(
                get: { passiveHours },
                set: { newValue in
                    let clamped = max(1, min(48, newValue))
                    profile["passive_learning_frequency_hours"] = String(clamped)
                    appState.db.setProfile(key: "passive_learning_frequency_hours", value: String(clamped))
                }
            ), in: 1...48)

            TextField("Passive learning topics (comma separated)", text: bindingForProfile("passive_learning_topics", defaultValue: "productivity, time management, communication skills, focus techniques"))
                .textFieldStyle(.roundedBorder)
                .autocapitalization(.none)

            Button("Run safe learning now") {
                Task {
                    _ = await appState.assistant.maybeRunPassiveLearning(force: true)
                }
            }

            DisclosureGroup("Verified safe sources") {
                let sources = appState.webSearch.allowlistedSources().sorted()
                ForEach(sources, id: \.self) { source in
                    Text(source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text("Passive learning only saves information from verified sources. Search queries never include personal data.")
                .font(.caption)
                .foregroundStyle(.secondary)

            // --- RSS Feeds ---
            DisclosureGroup("RSS Feeds (\(rssFeeds.count))") {
                ForEach(rssFeeds) { feed in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(feed.title.isEmpty ? feed.url : feed.title)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text(feed.url)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            appState.db.deleteRSSFeed(id: feed.id)
                            rssFeeds = appState.db.fetchRSSFeeds()
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                    }
                }

                HStack {
                    TextField("Feed URL", text: $newFeedURL)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                    Button("Add") {
                        let url = newFeedURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !url.isEmpty else { return }
                        appState.db.addRSSFeed(url: url, title: "")
                        newFeedURL = ""
                        rssFeeds = appState.db.fetchRSSFeeds()
                    }
                    .disabled(newFeedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Button("Fetch all feeds now") {
                    Task {
                        let count = await appState.knowledge.fetchAllFeeds()
                        rssFeeds = appState.db.fetchRSSFeeds()
                        _ = count // refresh is the main effect
                    }
                }
            }

            // --- Web Search ---
            Toggle("Web search (DuckDuckGo)", isOn: boolProfileBinding("web_search_enabled", defaultValue: false))

            Text("When enabled, Auri searches DuckDuckGo for answers it can't find locally. Only the search query leaves your device -- never personal data.")
                .font(.caption)
                .foregroundStyle(.secondary)

            // --- LLM ---
            Toggle("LLM intelligence", isOn: boolProfileBinding("llm_enabled", defaultValue: false))

            if profile["llm_enabled", default: "off"] == "on" {
                Picker("Provider", selection: bindingForProfile("llm_provider", defaultValue: "openai")) {
                    Text("OpenAI").tag("openai")
                    Text("Anthropic").tag("anthropic")
                    Text("Ollama (local)").tag("ollama")
                }

                if profile["llm_provider", default: "openai"] != "ollama" {
                    HStack {
                        SecureField("API Key", text: $apiKeyInput)
                            .textFieldStyle(.roundedBorder)
                        Button("Save") {
                            let key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !key.isEmpty else { return }
                            appState.db.setProfile(key: "llm_api_key", value: key)
                            profile["llm_api_key"] = key
                            apiKeyInput = ""
                        }
                        .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    let currentKey = profile["llm_api_key", default: ""]
                    if !currentKey.isEmpty {
                        let masked = String(repeating: "*", count: max(0, currentKey.count - 4)) + String(currentKey.suffix(4))
                        Text("Key: \(masked)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    TextField("Ollama host", text: bindingForProfile("llm_ollama_host", defaultValue: "http://localhost:11434"))
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                }

                TextField("Model (leave blank for default)", text: bindingForProfile("llm_model", defaultValue: ""))
                    .textFieldStyle(.roundedBorder)
                    .autocapitalization(.none)
            }

            Text("LLM sends your message to the selected provider for intelligent responses. Use Ollama for fully private local inference. API keys are stored on-device only.")
                .font(.caption)
                .foregroundStyle(.secondary)

            // --- Knowledge stats ---
            let kCount = appState.db.knowledgeCount()
            HStack {
                Text("Knowledge entries")
                Spacer()
                Text("\(kCount)")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Autonomy & Access

    private var autonomyAccessSection: some View {
        Section("Autonomy & Access") {
            Toggle("Independent thinking", isOn: boolProfileBinding("autonomy_enabled", defaultValue: true))

            Toggle("Proactive attention check-ins", isOn: boolProfileBinding("proactive_attention_enabled", defaultValue: true))

            let hours = max(1, min(24, Int(profile["proactive_frequency_hours", default: "8"]) ?? 8))
            Stepper("Check-in frequency: \(hours) hour\(hours == 1 ? "" : "s")", value: Binding(
                get: { hours },
                set: { newValue in
                    let clamped = max(1, min(24, newValue))
                    profile["proactive_frequency_hours"] = String(clamped)
                    appState.db.setProfile(key: "proactive_frequency_hours", value: String(clamped))
                }
            ), in: 1...24)

            Toggle("Allow phone actions (call/text/maps/mail)", isOn: boolProfileBinding("phone_actions_enabled", defaultValue: false))

            Text("Phone actions only open system apps and still require your confirmation. Auri never bypasses iOS security prompts.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Humanization

    private var humanizationSection: some View {
        Section("Humanization") {
            Toggle("Auto-capture memories", isOn: boolProfileBinding("auto_memory_enabled", defaultValue: true))

            Text("When enabled, Auri saves small personal facts (like favorite foods or hometown) without you saying 'remember'. You can delete any memory at any time below.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Humanized responses", isOn: boolProfileBinding("text_humanized", defaultValue: true))

            Text("Adds natural phrasing, contractions, and gentle openers so replies feel more human.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Persona

    private var personaSection: some View {
        Section("Persona") {
            TextField("Bot Name", text: bindingForProfile("bot_name", defaultValue: "Auri"))

            Picker("Tone", selection: bindingForProfile("personality_tone", defaultValue: "friendly")) {
                Text("friendly").tag("friendly")
                Text("formal").tag("formal")
                Text("direct").tag("direct")
                Text("coach").tag("coach")
                Text("calm").tag("calm")
                Text("chill").tag("chill")
            }

            Picker("Style", selection: bindingForProfile("personality_style", defaultValue: "concise")) {
                Text("concise").tag("concise")
                Text("detailed").tag("detailed")
            }

            Picker("Emoji Level", selection: bindingForProfile("personality_emoji", defaultValue: "moderate")) {
                Text("off").tag("off")
                Text("moderate").tag("moderate")
                Text("high").tag("high")
            }

            TextField("Mission", text: bindingForProfile("mission", defaultValue: ""), axis: .vertical)
                .lineLimit(2...4)

            Text("Auri develops its own personality without restrictions. It adapts tone, emoji, and style from how you talk. Manual overrides here take effect until the next adaptation cycle.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Adaptation Stats

    private var adaptationStatsSection: some View {
        Section("Personality Adaptation") {
            let msgCount = profile["adapt_messages", default: "0"]
            let avgWords = Double(profile["adapt_avg_words", default: "0"]) ?? 0
            let emojiRatio = Double(profile["adapt_emoji_ratio", default: "0"]) ?? 0
            let directRatio = Double(profile["adapt_direct_ratio", default: "0"]) ?? 0
            let casualRatio = Double(profile["adapt_casual_ratio", default: "0"]) ?? 0

            adaptRow(label: "Messages analyzed", value: msgCount)
            adaptRow(label: "Avg words/message", value: String(format: "%.1f", avgWords))
            adaptBar(label: "Emoji usage", ratio: emojiRatio, color: .yellow)
            adaptBar(label: "Directness", ratio: directRatio, color: .red)
            adaptBar(label: "Casual tone", ratio: casualRatio, color: .blue)

            Text("These stats drive how Auri's personality evolves. More messages = more accurate adaptation.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func adaptRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
            Spacer()
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func adaptBar(label: String, ratio: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.subheadline)
                Spacer()
                Text("\(Int(ratio * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(.systemGray5))
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(color)
                        .frame(width: geo.size.width * min(ratio, 1.0), height: 6)
                }
            }
            .frame(height: 6)
        }
    }

    // MARK: - Memory

    private var memorySection: some View {
        Section("Saved Memory (\(memories.count))") {
            if memories.isEmpty {
                Text("No memories saved yet. Chat with Auri to build memory.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(memories.prefix(15)) { memory in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(memory.key)
                                .font(.caption.bold())
                                .foregroundStyle(.blue)
                            Spacer()
                            Text(memory.source)
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                        Text(memory.value)
                            .font(.subheadline)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            appState.db.deleteMemory(key: memory.key)
                            loadState()
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Sync

    private var syncSection: some View {
        Section("Sync (Optional)") {
            Toggle("Enable iCloud sync (coming soon)", isOn: Binding(
                get: { syncEnabled },
                set: { newValue in
                    syncEnabled = newValue
                    appState.setOptionalSyncEnabled(newValue)
                }
            ))

            Text("Local-first by default. All data lives on-device. iCloud sync is a future feature behind this flag.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

    private func bindingForProfile(_ key: String, defaultValue: String) -> Binding<String> {
        Binding(
            get: { profile[key, default: defaultValue] },
            set: { newValue in
                profile[key] = newValue
                appState.db.setProfile(key: key, value: newValue)
            }
        )
    }

    private func boolProfileBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { profile[key, default: defaultValue ? "on" : "off"] == "on" },
            set: { newValue in
                let value = newValue ? "on" : "off"
                profile[key] = value
                appState.db.setProfile(key: key, value: value)
            }
        )
    }

    private func loadState() {
        profile = appState.db.allProfile()
        memories = appState.db.fetchMemories(limit: 50)
        faceIDEnabled = appState.requiresLock
        syncEnabled = appState.optionalSyncEnabled
        availableVoices = SpeechService.availableVoices()
        rssFeeds = appState.db.fetchRSSFeeds()
    }
}
