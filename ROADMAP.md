# AiPBX iOS roadmap

The [iOS improvement plan](docs/ios-improvement-plan.md) holds the remaining
iOS work and its status. It lists automated tests on macOS/Xcode and TestFlight
preparation, which needs the Apple Developer signing setup.

Open proposals belong in [Ideas](IDEAS.md).

## Code maintenance

The source review found reusable SwiftUI components for avatars, search, status
badges and image previews under `AiPBX/Views/Components`. Use them for related
screens and keep CallKit, SIP and portal requests in their existing services.
`ApiClient` owns authenticated mobile HTTP requests. Check responses from the
oldest supported PBX when a mobile endpoint changes. The iOS workflow builds
with Xcode on macOS, where simulator and device behavior can be verified.
