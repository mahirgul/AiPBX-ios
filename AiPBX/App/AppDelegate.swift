import UIKit
import UserNotifications

public class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    public func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Clear any orphaned Keychain token from a prior uninstall before restoring session.
        SessionStore.clearIfFreshInstall()

        UNUserNotificationCenter.current().delegate = self
        Task { @MainActor in
            ChatNotifications.shared.registerCategory()
        }

        // PushKit first: a VoIP push that launched the app is delivered only
        // after the registry exists. Then sign back in with the saved session.
        PushRegistrationManager.shared.start()
        Task { @MainActor in
            await AppState.shared.restoreSessionIfNeeded()
        }

        // Request Push Notification Authorization
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, error in
            if granted {
                DispatchQueue.main.async {
                    application.registerForRemoteNotifications()
                }
                AppLogManager.shared.info("AppDelegate", "Remote notifications permission granted")
            } else if let error = error {
                AppLogManager.shared.warn("AppDelegate", "Push auth error: \(error.localizedDescription)")
            }
        }

        return true
    }

    public func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        PushRegistrationManager.shared.didReceiveApnsToken(deviceToken)
    }

    public func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        AppLogManager.shared.warn("AppDelegate", "Failed to register for remote notifications: \(error.localizedDescription)")
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let info = notification.request.content.userInfo
        let isRemote = notification.request.trigger is UNPushNotificationTrigger
        let action = info["action"] as? String ?? ""
        let systemEvent = info["system_event"] as? String ?? ""
        let target = ChatNotifications.parseNotificationTarget(from: info)

        Task { @MainActor in
            let appState = AppState.shared
            switch target {
            case .externalThread(let channel, let threadId):
                if appState.isExternalThreadActive(channel: channel, threadId: threadId) {
                    completionHandler([])
                    return
                }
                if isRemote && (systemEvent == "app_notice" || action == "external_message") && ChatWebSocketManager.shared.isConnected {
                    // Live WebSocket already received the external_message/app_notice and posted the local notification.
                    completionHandler([])
                    return
                }
                completionHandler([.banner, .sound, .badge])
            case .chat(let convId):
                if appState.activeConversationId == convId {
                    completionHandler([])
                    return
                }
                // Live WebSocket posts local notifications for regular & app_notice new_message events,
                // whereas call_started, group_created, and group_member_added rely on the APNs banner.
                if isRemote, action == "new_message", systemEvent != "call_started",
                   ChatWebSocketManager.shared.isConnected {
                    completionHandler([])
                    return
                }
                completionHandler([.banner, .sound, .badge])
            case .voicemail:
                if isRemote {
                    await appState.refreshVoicemail()
                }
                completionHandler([.banner, .sound, .badge])
            case .none:
                if isRemote, action == "new_message", systemEvent != "call_started",
                   ChatWebSocketManager.shared.isConnected {
                    completionHandler([])
                    return
                }
                completionHandler([.banner, .sound, .badge])
            }
        }
    }

    /// Handles inline Reply actions and notification taps (opening internal chat or external inbox threads).
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == ChatNotifications.replyActionId,
           let textResponse = response as? UNTextInputNotificationResponse {
            Task { @MainActor in
                await ChatNotifications.shared.handleReply(textResponse)
                completionHandler()
            }
            return
        }

        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let info = response.notification.request.content.userInfo
            Task { @MainActor in
                AppState.shared.handleNotificationTap(userInfo: info)
                completionHandler()
            }
            return
        }

        completionHandler()
    }
}
