# AiPBX iOS App

- **App Store:** [Download on the App Store](https://apps.apple.com/app/aipbx/id6852439546)
- **Platform:** iOS 16.0+ (iPhone and iPad)
- **Built with:** SwiftUI, JavaScriptCore (in-process JsSIP signaling), native WebRTC (`WebRTC.xcframework`), CallKit, `URLSessionWebSocketTask`, Combine
- **Bundle ID:** `mhrgl.AiPBX.bid`
- **Version:** this repository's root `VERSION` (`project.yml` / `AiPBX.xcodeproj` stay synced)
- **Build:** GitHub Actions (`macos-26-intel`, Xcode)
- **Main Server Repository:** [AiPBX](https://github.com/mahirgul/AiPBX)
- **Android App Repository:** [AiPBX-Android](https://github.com/mahirgul/AiPBX-Android)

A native iOS client for an AiPBX server: audio and video calls over native WebRTC with in-process JavaScriptCore SIP signaling (no out-of-process `WKWebView`), internal & external chat, voicemail, call history, and the company directory. It talks only to the user's own PBX.

## Screens (five tabs)

1. **Keypad:** 3x4 DTMF keypad and dialling, SIP registration status (connected, connecting, not connected); the call screen (`ActiveCallView`) with mute, keypad, speaker, hold and a call timer; iOS system call and lock screen integration (`CallKit`, `AudioSessionManager`).
2. **History:** the PBX call records (`/api/mobile/call_history.php`), filters for all, missed, incoming and outgoing, call back with one tap.
3. **Contacts:** the PBX directory (`/api/mobile/contacts.php`) with presence and role badges; call or chat with one tap.
4. **Chat:** direct and group chats over `URLSessionWebSocketTask` (messages, typing, presence), group management, filters for all, direct and groups, plus a unified **External Inbox** (`Internal | External` switcher when WhatsApp, Telegram, Messenger, or SMS plugins are enabled) with inline image/audio playback, live voice-note recording, highlighted internal agent transfer notes, and claim/transfer/resolve workflows. Tap an image to open the native full-screen viewer;
   pinch to zoom, pan while zoomed, double-tap to toggle zoom, or use the share sheet after download.
5. **PBX:** do-not-disturb (`/api/mobile/features.php`), call forwarding (always, busy, no answer) with ring time (10–45 s), the in-app log viewer (`LogViewerView`, `AppLogManager`) with export through the share sheet.

## Push Notifications (APNs + PushKit VoIP)

The iOS counterpart of Android's FCM layer. After sign-in the app registers two tokens with the PBX through `/api/mobile/fcm_token.php` (`push_type = apns`):

- **APNs token:** internal & external chat messages (with deep-linking and server-computed `aps.badge` unread counts), being added to a group, and test notifications. The notification's **Reply** field works without opening the app.
- **PushKit VoIP token:** incoming calls. The call rings at once on the CallKit screen; in the background the app renews its session and registers with SIP, and the PBX sends the INVITE once it sees the mobile registration. If "Answer" is pressed before the INVITE arrives, the call is answered as soon as it does.

The session (server + 30-day token) is kept in the Keychain; when iOS starts the app for a push while it is closed, it signs in again through `/api/mobile/refresh.php`. Signing out removes the tokens from the server.

**Two ways to configure APNs on the server (*System → Push Notifications*):**

1. **Zero-config via AiPBX Push Relay (for the official App Store app):** Use the open-source, stateless **AiPBX Push Relay** (`push.aipbx.bid`, source in [AiPBX-push-relay](https://github.com/mahirgul/AiPBX-push-relay)) — no Apple Developer account or `.p8` key required.
2. **Direct APNs credentials (for self-signed or commercial white-label builds):** Enter your own Apple Developer credentials under *System → Push Notifications → APNs*:
   - Apple Developer → Keys → a **.p8 key** with "Apple Push Notifications service (APNs)", its **Key ID**, and your **Team ID**.
   - The **bundle ID** the app is signed with (default `mhrgl.AiPBX.bid`); the App ID needs the *Push Notifications* capability.
   - **Environment:** *Sandbox* for builds signed with a development profile, *Production* for App Store / TestFlight / ad hoc / enterprise.

The unsigned IPA of CI has no `aps-environment` entitlement; to receive pushes the app must be re-signed with a profile that has the push capability (free-account AltStore/Sideloadly signatures usually cannot).

## Automatic Build (GitHub Actions)

`.github/workflows/build.yml` builds the app on GitHub's macOS runners (`macos-26-intel`):

- **Triggers:** pushes and pull requests to `main`, or manual run via *Run workflow*.
- **Artifacts:**
  - `AiPBX-unsigned.ipa`: an unsigned device build for local re-signing/sideloading workflows (ordinary users should install the official signed build from the [App Store](https://apps.apple.com/app/aipbx/id6852439546)).
  - `AiPBX-Simulator.zip`: an `.app` to drag into the Xcode simulator.

The client has its own repository, version and release workflow. Publishing a server release does
not build or publish an iOS store version. Release events in this repository (or the manual
`release_tag` input) can attach build artifacts to the selected GitHub Release.

## Building on a Mac

```bash
git clone https://github.com/mahirgul/AiPBX-ios.git
cd AiPBX-ios
brew install xcodegen && xcodegen generate   # optional: AiPBX.xcodeproj is in the repository
open AiPBX.xcodeproj
```

## License & Commercial White-Label

This repository is licensed under the **[AiPBX Mobile Source-Available License 1.0](LICENSE)** (the [AiPBX server](https://github.com/mahirgul/AiPBX) and [plugins](https://github.com/mahirgul/AiPBX-plugins) repositories remain MIT):

- **Official store app — free for everyone:** Individuals and businesses may freely use the official AiPBX app published on the Apple App Store and Google Play with their own AiPBX server.
- **Source code — open for inspection, evaluation & contributions:** You may view, audit, and compile the source locally for personal use, internal technical evaluation on a test PBX prior to commercial licensing, testing, or contributing pull requests back upstream (see [CONTRIBUTING.md](CONTRIBUTING.md)).
- **Rebranding, white-label & store publishing — commercial license required:** Rebranding the app, changing the name/logo/bundle ID, publishing builds to the Apple App Store or Google Play, or distributing custom builds as part of a commercial VoIP/PBX service requires a **Commercial / White-Label License** from Mahir Gül (with no lock-in: versions published during an active license term may remain in the stores if not renewed). Commercial licensees use their own Apple Developer / Google Play accounts and APNs/Firebase push credentials.

Licensing fees are kept modest and all revenue goes directly back into covering store/push costs and ongoing open-source development of AiPBX. For licensing inquiries, contact **Mahir Gül** at [mahirgul@gmail.com](mailto:mahirgul@gmail.com) or via [mhrgl.com](https://mhrgl.com).

## ☁️ Cloud Infrastructure Partner

[![UpCloud](https://img.shields.io/badge/UpCloud-$250_Free_Credit-7b1fa2?style=flat&logo=cloud&logoColor=white)](https://signup.upcloud.com/?promo=affiliate-aipbx250&amp;utm_source=aipbx&amp;utm_medium=affiliate&amp;utm_campaign=affiliate-aipbx250)

Host your own private [AiPBX](https://github.com/mahirgul/AiPBX) server on **[UpCloud](https://signup.upcloud.com/?promo=affiliate-aipbx250&amp;utm_source=aipbx&amp;utm_medium=affiliate&amp;utm_campaign=affiliate-aipbx250)** with high-speed MaxIOPS block storage. Get **$250 in free cloud credits** with promo code `affiliate-aipbx250`.

