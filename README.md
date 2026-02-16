# Auri iOS/iPadOS App (SwiftUI)

A **local-first, privacy-focused personal assistant** with an orb-first interface.

## Features

### Orb-first experience
- Full-screen **morphing fluid orb** on launch
- Tap-to-talk voice interaction (speech-to-text + spoken replies)
- Keyboard fallback input
- Proactive check-ins shown and spoken directly in the orb UI

### Personality + autonomy
- **Unrestricted personality** with evolving tone and style
- Mood system (chill, energetic, witty, focused, playful, sarcastic, supportive)
- Auto-adaptation from your message style (emoji/directness/casualness/length)
- Optional autonomy controls:
  - `enable autonomy` / `disable autonomy`
  - `enable proactive` / `disable proactive`
  - `check in every <n> hours`
  - `check in now`

### Memory + interests
- Stores user memory locally in SQLite
- Captures structured contact memory:
  - `remember contact mom=+15551234567`
- Learns hobbies/interests from conversation and can discuss them

### Task/Bill/Reminder operations
- Natural-language date handling (today, tomorrow, friday, in 3 hours, at 5pm, end of month)
- Tasks: add/list/complete/delete
- Bills: add/list/pay/delete
- Reminders: add/list/acknowledge/delete
- Search + status summaries

### Secure phone actions (explicit opt-in)
- Gated by `phone_actions_enabled` (default **off**)
- Opt-in commands:
  - `enable phone actions` / `disable phone actions`
  - `call <number or contact name>`
  - `text <number or contact name>`
  - `navigate to <place>`
  - `email <address>`
- Actions open system apps only and still respect iOS confirmation/security prompts

### Security & privacy
- Face ID / passcode lock
- All assistant data stored on-device (SQLite in Application Support)
- No external AI APIs required

## Xcode setup
1. Open `ClawdBotMobile.xcodeproj`
2. Set your Signing Team in Xcode if needed
3. Build & run on iOS 17+

Required frameworks:
- `LocalAuthentication.framework`
- `UserNotifications.framework`
- `EventKit.framework`
- `Speech.framework`
- `AVFoundation.framework`
- `SQLite3`

Required `Info.plist` keys:
- `NSFaceIDUsageDescription`
- `NSCalendarsUsageDescription`
- `NSCalendarsFullAccessUsageDescription`
- `NSSpeechRecognitionUsageDescription`
- `NSMicrophoneUsageDescription`

## Architecture
- **AssistantEngine.swift** — intents, personality, autonomy, proactive prompts, secure phone actions
- **Database.swift** — SQLite CRUD + profile + mood + interest logs
- **SpeechService.swift** — speech recognition + voice synthesis
- **DashboardView.swift** — orb UI and voice loop orchestration
- **SettingsView.swift** — autonomy/access controls and persona tuning
