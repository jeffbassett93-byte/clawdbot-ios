import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var isUnlocked: Bool = false
    @Published var requiresLock: Bool = true
    @Published var optionalSyncEnabled: Bool = false

    let db = ClawdDatabase.shared
    let notifications = NotificationService()
    let calendar = CalendarService()
    let biometrics = BiometricService()

    lazy var knowledge = KnowledgeService(db: db)
    lazy var webSearch = WebSearchService(db: db)
    lazy var llm = LLMService(db: db)

    lazy var assistant = AssistantEngine(
        db: db,
        notifications: notifications,
        calendar: calendar
    )

    private let faceIDKey = "clawdbot.faceid.enabled"
    private let optionalSyncKey = "clawdbot.optional.sync.enabled"

    func bootstrap() {
        db.initializeIfNeeded()

        let currentBotName = db.getProfile(key: "bot_name", default: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if currentBotName.isEmpty || currentBotName == "ClawdBot" {
            db.setProfile(key: "bot_name", value: "Auri")
        }

        if UserDefaults.standard.object(forKey: faceIDKey) == nil {
            UserDefaults.standard.set(true, forKey: faceIDKey)
        }
        requiresLock = UserDefaults.standard.bool(forKey: faceIDKey)
        optionalSyncEnabled = UserDefaults.standard.bool(forKey: optionalSyncKey)

        if !requiresLock {
            isUnlocked = true
        }
    }

    func setFaceIDEnabled(_ enabled: Bool) {
        requiresLock = enabled
        UserDefaults.standard.set(enabled, forKey: faceIDKey)

        if !enabled {
            isUnlocked = true
        }
    }

    func setOptionalSyncEnabled(_ enabled: Bool) {
        optionalSyncEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: optionalSyncKey)
    }

    func authenticateIfNeeded(reason: String) async {
        guard requiresLock else {
            isUnlocked = true
            return
        }

        isUnlocked = await biometrics.authenticate(reason: reason)
    }

    func lockIfNeeded() {
        if requiresLock {
            isUnlocked = false
        }
    }
}
