import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var appState: AppState

    @State private var input = ""
    @State private var messages: [ChatMessage] = []
    @State private var isThinking = false
    @State private var showScrollButton = false

    private let quickActions = [
        ("status", "chart.bar"),
        ("list tasks", "checklist"),
        ("bills", "creditcard"),
        ("reminders", "bell"),
        ("help", "questionmark.circle"),
        ("tell me a joke", "face.smiling"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(messages) { message in
                                chatBubble(message)
                                    .id(message.id)
                                    .transition(.asymmetric(
                                        insertion: .opacity.combined(with: .move(edge: .bottom)),
                                        removal: .opacity
                                    ))
                            }

                            if isThinking {
                                thinkingIndicator
                                    .id("thinking")
                            }
                        }
                        .padding()
                        .padding(.bottom, 8)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: messages.count) { _, _ in
                        scrollToBottom(proxy)
                    }
                    .onChange(of: isThinking) { _, _ in
                        if isThinking {
                            withAnimation { proxy.scrollTo("thinking", anchor: .bottom) }
                        }
                    }
                }

                if showScrollButton {
                    Button {
                        showScrollButton = false
                    } label: {
                        Image(systemName: "chevron.down.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.blue)
                            .background(Circle().fill(.ultraThinMaterial))
                    }
                    .padding()
                }
            }

            Divider()

            quickActionBar

            inputBar
        }
        .navigationTitle("Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    moodBadge
                    Image(systemName: "mic.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            messages = appState.db.fetchChatMessages(limit: 300)
            if messages.isEmpty {
                _ = appState.assistant.handleUserInput("hello")
                messages = appState.db.fetchChatMessages(limit: 300)
            }
        }
    }

    // MARK: - Subviews

    private var moodBadge: some View {
        let mood = appState.db.latestMood() ?? "chill"
        let moodObj = BotMood(rawValue: mood) ?? .chill
        return Text(moodObj.emoji)
            .font(.title3)
            .help("Auri mood: \(moodObj.rawValue)")
    }

    private var thinkingIndicator: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(.blue.opacity(0.5))
                    .frame(width: 8, height: 8)
                    .scaleEffect(isThinking ? 1.0 : 0.5)
                    .animation(
                        .easeInOut(duration: 0.5)
                        .repeatForever()
                        .delay(Double(i) * 0.15),
                        value: isThinking
                    )
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(.blue.opacity(0.08)))
    }

    private var quickActionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickActions, id: \.0) { action, icon in
                    Button {
                        sendMessage(action)
                    } label: {
                        Label(action, systemImage: icon)
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .tint(.blue)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
        .background(.ultraThinMaterial)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("Message Auri...", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 20).fill(Color(.systemGray6)))
                .lineLimit(1...5)
                .onSubmit { sendMessage(input) }

            Button {
                sendMessage(input)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(
                        input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? .gray : .blue
                    )
            }
            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    // MARK: - Bubble

    private func chatBubble(_ msg: ChatMessage) -> some View {
        let isBot = msg.role == "assistant"
        return HStack(alignment: .bottom, spacing: 6) {
            if isBot {
                Text("🤖")
                    .font(.caption)
                    .padding(.bottom, 4)
            }

            if !isBot { Spacer(minLength: 40) }

            VStack(alignment: isBot ? .leading : .trailing, spacing: 4) {
                Text(msg.message)
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                Text(timeLabel(msg.createdAt))
                    .font(.caption2)
                    .foregroundStyle(.secondary.opacity(0.7))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isBot
                          ? Color(.systemGray6)
                          : Color.blue.opacity(0.85))
            )
            .foregroundColor(isBot ? Color.primary : Color.white)

            if isBot { Spacer(minLength: 40) }
        }
    }

    // MARK: - Actions

    private func sendMessage(_ raw: String) {
        let message = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }

        input = ""

        withAnimation(.easeOut(duration: 0.15)) {
            messages = appState.db.fetchChatMessages(limit: 300)
        }

        isThinking = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            _ = appState.assistant.handleUserInput(message)
            withAnimation(.easeOut(duration: 0.2)) {
                messages = appState.db.fetchChatMessages(limit: 300)
                isThinking = false
            }
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        if let last = messages.last {
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }

    private func timeLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        if Calendar.current.isDateInToday(date) {
            formatter.dateFormat = "h:mm a"
        } else {
            formatter.dateFormat = "MMM d, h:mm a"
        }
        return formatter.string(from: date)
    }
}
