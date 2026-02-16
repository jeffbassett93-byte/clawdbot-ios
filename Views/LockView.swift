import SwiftUI

struct LockView: View {
    @EnvironmentObject private var appState: AppState
    @State private var pulse = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(.systemBackground), Color.blue.opacity(0.08)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 28) {
                Spacer()

                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(.blue)
                    .symbolEffect(.pulse, options: .repeating, value: pulse)
                    .onAppear { pulse = true }

                VStack(spacing: 8) {
                    Text("Auri")
                        .font(.largeTitle.bold())
                    Text("Your private assistant is locked")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.impactOccurred()
                    Task {
                        await appState.authenticateIfNeeded(reason: "Unlock your private Auri assistant")
                    }
                } label: {
                    Label("Unlock with Face ID", systemImage: "faceid")
                        .font(.headline)
                        .frame(maxWidth: 260)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)

                Text("All data stays on this device")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()
                Spacer()
            }
            .padding()
        }
    }
}
