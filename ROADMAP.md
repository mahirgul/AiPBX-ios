# AiPBX iOS roadmap

The [iOS improvement plan](docs/ios-improvement-plan.md) holds the remaining
iOS work and its status. It lists automated tests on macOS/Xcode and TestFlight
preparation, which needs the Apple Developer signing setup.

## External messaging inbox

Unified External Inbox support (WhatsApp, Telegram, Messenger, SMS/MMS) is
implemented via `/api/mobile/external_inbox.php`, including conversation threads,
attachments, voice notes, templates, agent actions, and deep-linked APNs push
notifications that open the target external thread directly on tap.

Open proposals belong in [Ideas](IDEAS.md).

## Code maintenance

The source review found reusable SwiftUI components for avatars, search, status
badges and image previews under `AiPBX/Views/Components`. Use them for related
screens and keep CallKit, SIP and portal requests in their existing services.
`ApiClient` owns authenticated mobile HTTP requests. Check responses from the
oldest supported PBX when a mobile endpoint changes. The iOS workflow builds
with Xcode on macOS, where simulator and device behavior can be verified.
