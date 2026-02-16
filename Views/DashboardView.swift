import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var speech = SpeechService()

    @State private var showMenu = false
    @State private var showTextInput = false
    @State private var textInput = ""
    @State private var displayText = ""
    @State private var permissionsGranted = false
    @State private var hasRunStartupAutonomy = false
    private let proactiveTicker = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    private let learningTicker = Timer.publish(every: 300, on: .main, in: .common).autoconnect()

    private var greeting: String {
        let time = DateCodec.greetingTime
        let name = appState.db.getMemory(key: "user_name")
        if let name, !name.isEmpty { return "Good \(time), \(name)" }
        return "Good \(time)"
    }

    private var statusLabel: String {
        switch speech.voiceState {
        case .idle:       return ""
        case .listening:  return "Listening…"
        case .processing: return "Thinking…"
        case .speaking:   return "Speaking…"
        }
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.02, green: 0.02, blue: 0.06), .black],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer()
                stateLabel
                orbSection
                displayArea
                Spacer()
                bottomBar
            }

            if showTextInput { textInputOverlay }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showMenu) { menuSheet }
        .onChange(of: speech.voiceState) { oldVal, newVal in
            if oldVal == .listening && newVal == .processing { processVoiceInput() }
        }
        .onReceive(proactiveTicker) { _ in
            guard speech.voiceState == .idle else { return }
            guard let proactive = appState.assistant.maybeProactivePrompt(force: false), !proactive.isEmpty else { return }
            displayText = proactive
            speech.speak(proactive)
        }
        .onReceive(learningTicker) { _ in
            guard speech.voiceState == .idle else { return }
            Task {
                _ = await appState.assistant.maybeRunPassiveLearning(force: false)
            }
        }
        .task {
            speech.loadProfileSettings(from: appState.db)
            permissionsGranted = await speech.requestPermissions()
            guard !hasRunStartupAutonomy else { return }
            hasRunStartupAutonomy = true
            if let proactive = appState.assistant.maybeProactivePrompt(force: false), !proactive.isEmpty {
                displayText = proactive
                speech.speak(proactive)
            }
            _ = await appState.assistant.maybeRunPassiveLearning(force: false)
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack {
            Button { showMenu = true } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(width: 44, height: 44)
            }
            Spacer()
            Text(greeting)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.4))
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal)
    }

    // MARK: - State Label

    private var stateLabel: some View {
        Group {
            if !statusLabel.isEmpty {
                Text(statusLabel)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
                    .transition(.opacity)
            }
        }
        .frame(height: 20)
        .padding(.bottom, 12)
        .animation(.easeInOut(duration: 0.25), value: speech.voiceState)
    }

    // MARK: - Orb

    private var orbSection: some View {
        OrbView(
            state: speech.voiceState,
            audioLevel: speech.audioLevel,
            size: 260
        )
        .contentShape(Circle())
        .onTapGesture { handleOrbTap() }
    }

    // MARK: - Display

    private var displayArea: some View {
        VStack(spacing: 8) {
            Spacer().frame(height: 28)

            if speech.voiceState == .listening && !speech.transcript.isEmpty {
                Text(speech.transcript)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                    .lineLimit(3)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if !displayText.isEmpty {
                Text(displayText)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                    .lineLimit(5)
                    .transition(.opacity)
            }
        }
        .frame(height: 110)
        .animation(.easeInOut(duration: 0.3), value: speech.voiceState)
        .animation(.easeInOut(duration: 0.3), value: displayText)
    }

    // MARK: - Bottom Bar

    private var bottomBar: some View {
        HStack {
            Button { withAnimation { showTextInput = true } } label: {
                Image(systemName: "keyboard")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(width: 44, height: 44)
            }
            Spacer()
            if speech.voiceState == .idle && displayText.isEmpty {
                Text("Tap the orb to speak")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.2))
            }
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    // MARK: - Text Input Overlay

    private var textInputOverlay: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                TextField("Type a message…", text: $textInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { sendTextMessage() }

                Button { sendTextMessage() } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.blue)
                }
                .disabled(textInput.trimmingCharacters(in: .whitespaces).isEmpty)

                Button { withAnimation { showTextInput = false } } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.gray)
                }
            }
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - Menu Sheet

    private var menuSheet: some View {
        NavigationStack {
            List {
                NavigationLink {
                    ChatView().environmentObject(appState)
                } label: { Label("Chat History", systemImage: "bubble.left.and.bubble.right") }

                NavigationLink {
                    TasksView().environmentObject(appState)
                } label: { Label("Tasks", systemImage: "checklist") }

                NavigationLink {
                    BillsView().environmentObject(appState)
                } label: { Label("Bills", systemImage: "creditcard") }

                NavigationLink {
                    RemindersView().environmentObject(appState)
                } label: { Label("Reminders", systemImage: "bell") }

                NavigationLink {
                    SettingsView().environmentObject(appState)
                } label: { Label("Settings", systemImage: "gear") }
            }
            .navigationTitle("Menu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showMenu = false }
                }
            }
        }
    }

    // MARK: - Actions

    private func handleOrbTap() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        switch speech.voiceState {
        case .idle:
            if permissionsGranted {
                displayText = ""
                speech.startListening()
            } else {
                Task {
                    permissionsGranted = await speech.requestPermissions()
                    if permissionsGranted {
                        displayText = ""
                        speech.startListening()
                    } else {
                        displayText = "Microphone access needed. Tap the keyboard to type instead."
                    }
                }
            }
        case .listening:
            speech.stopListening()
        case .speaking:
            speech.stopSpeaking()
        case .processing:
            break
        }
    }

    private func processVoiceInput() {
        let text = speech.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            speech.reset()
            return
        }
        processMessage(text)
    }

    private func sendTextMessage() {
        let text = textInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        textInput = ""
        withAnimation { showTextInput = false }
        processMessage(text)
    }

    private func processMessage(_ text: String) {
        // Handle async feed fetch specially
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if lower == "fetch feeds" || lower == "update feeds" || lower == "pull feeds" {
            displayText = "Fetching feeds..."
            Task {
                let count = await appState.knowledge.fetchAllFeeds()
                let reply = appState.assistant.handleUserInput(text)
                let full = count > 0 ? "Absorbed \(count) new article\(count == 1 ? "" : "s"). \(reply)" : reply
                displayText = full
                speech.speak(full)
            }
            return
        }

        // Use async path so web search + LLM fallbacks work
        displayText = "Thinking..."
        Task {
            let response = await appState.assistant.handleUserInputAsync(text)
            displayText = response
            speech.speak(response)
        }
    }
}
