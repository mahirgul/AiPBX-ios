import SwiftUI
import UIKit

@main
struct AiPBXApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var appState = AppState.shared
    @StateObject private var language = AppLanguage.shared
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("aipbx_disclaimer_accepted_v1") private var disclaimerAccepted: Bool = false

    var body: some Scene {
        WindowGroup {
            ZStack {
                Group {
                    if appState.isLoggedIn {
                        MainTabView()
                    } else {
                        LoginView()
                    }
                }
                // A new language rebuilds every screen with the new texts.
                .id(language.code)
                .environment(\.locale, Locale(identifier: language.code))
                .environmentObject(appState)
                .preferredColorScheme(.none) // Supports both Dark and Light mode automatically
                .onChange(of: language.code) { _ in
                    // The Reply action's titles follow the app language.
                    ChatNotifications.shared.registerCategory()
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        SipWebRtcEngine.shared.handleAppWillEnterForeground()
                        appState.handleAppDidBecomeActive()
                    } else if phase == .background {
                        appState.handleAppDidEnterBackground()
                    }
                }
                .onOpenURL { url in
                    appState.handleDeepLinkUrl(url)
                }
                .alert(
                    L("Mobile Sign-in"),
                    isPresented: Binding(
                        get: { appState.pendingLinkLogin != nil },
                        set: { if !$0 { appState.pendingLinkLogin = nil } }
                    ),
                    presenting: appState.pendingLinkLogin
                ) { pending in
                    Button(L("Cancel"), role: .cancel) {
                        appState.pendingLinkLogin = nil
                    }
                    Button(L("Sign In")) {
                        appState.confirmPendingLinkLogin(pending)
                    }
                } message: { pending in
                    let prompt = pending.isExternalAuth
                        ? L("Complete browser sign-in to the \"%@\" PBX?\n\nOnly confirm if you just started this sign-in yourself.", pending.host)
                        : L("Sign in to the \"%@\" PBX?\n\nOnly confirm if you opened this link from an e-mail sent by your organization or from the QR code on your own screen.", pending.host)
                    Text(prompt
                         + (appState.isLoggedIn ? "\n\n" + L("The open session is closed if this sign-in succeeds.") : ""))
                }
                .fullScreenCover(isPresented: Binding(
                    get: { !disclaimerAccepted },
                    set: { if !$0 { disclaimerAccepted = true } }
                )) {
                    FirstLaunchDisclaimerView(
                        isTurkish: language.code.lowercased().hasPrefix("tr"),
                        onAccept: { disclaimerAccepted = true }
                    )
                }
            }
            .alert(L("Microphone Access Required"), isPresented: $appState.showMicrophonePermissionAlert) {
                Button(L("Open Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button(L("Cancel"), role: .cancel) {}
            } message: {
                Text(L("AiPBX needs microphone access to make and receive calls. Enable Microphone in iOS Settings."))
            }
            .alert(L("Camera Access Required"), isPresented: $appState.showCameraPermissionAlert) {
                Button(L("Open Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button(L("Cancel"), role: .cancel) {}
            } message: {
                Text(L("AiPBX needs camera access to take photos. Enable Camera in iOS Settings."))
            }
        }
    }
}

private struct FirstLaunchDisclaimerView: View {
    let isTurkish: Bool
    let onAccept: () -> Void
    @State private var agreed: Bool = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 32))
                            .foregroundColor(.blue)
                        Text(isTurkish
                             ? "Lisans ve Telekom Sorumluluk Beyanı"
                             : "License & Telecom Disclaimer")
                            .font(.title3.bold())
                    }
                    .padding(.top, 8)

                    Text(isTurkish
                         ? "AiPBX iOS uygulaması, AiPBX Mobil Kaynak-Açık Lisansı 1.0 (Source-Available) altında hiçbir garanti olmaksızın \"OLDUĞU GİBİ\" (AS IS) sunulmaktadır. Uygulamayı kullanarak aşağıdaki şartları kabul etmiş sayılırsınız:"
                         : "AiPBX for iOS is provided \"AS IS\" under the AiPBX Mobile Source-Available License 1.0 without warranty of any kind. By using this application, you acknowledge and agree to the following:")
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    VStack(alignment: .leading, spacing: 14) {
                        disclaimerBullet(
                            icon: "phone.badge.exclamationmark",
                            title: isTurkish ? "Acil Çağrılar (112 / 911 / 999)" : "Emergency Calls (112 / 911 / 999)",
                            body: isTurkish
                                ? "Bu VoIP uygulaması internet ve santral erişimine bağlıdır; kesinti durumlarında acil çağrı yapamayabilir. Acil durumlar için her zaman telefonunuzun kendi hücresel (GSM) arama ekranını kullanın."
                                : "This VoIP softphone depends on internet and PBX connectivity and is not a replacement for cellular emergency calling. Always use your device's native cellular dialer for emergency calls."
                        )
                        disclaimerBullet(
                            icon: "lock.shield",
                            title: isTurkish ? "Veri Gizliliği (KVKK / GDPR)" : "Data Privacy (GDPR / KVKK)",
                            body: isTurkish
                                ? "Sesli görüşmeler, çağrı kayıtları ve mesajlar bağlandığınız santral sunucusu tarafından kurumunuzun veri gizliliği politikasına göre işlenir."
                                : "Voice calls, recordings, and messages are processed by the PBX server you connect to in accordance with your organization's privacy policies."
                        )
                        disclaimerBullet(
                            icon: "doc.text",
                            title: isTurkish ? "Garanti ve Sorumluluk Reddi" : "No Warranty & Limitation of Liability",
                            body: isTurkish
                                ? "Yazılım geliştiricileri ve katkıda bulunanlar, uygulamanın kullanımından doğabilecek doğrudan veya dolaylı zararlardan sorumlu tutulamaz."
                                : "The authors and contributors shall not be liable for any direct, indirect, or consequential damages arising from the use of this software."
                        )
                    }
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(12)

                    Toggle(isOn: $agreed) {
                        Text(isTurkish
                             ? "Yukarıdaki lisans, acil çağrı ve sorumluluk beyanını okudum ve kabul ediyorum."
                             : "I have read, understood, and accept the license, emergency calling, and responsibility disclaimer.")
                            .font(.footnote.weight(.semibold))
                    }
                    .padding(.vertical, 6)

                    Button(action: onAccept) {
                        HStack {
                            Spacer()
                            Text(isTurkish ? "Kabul Et ve Devam Et" : "Accept & Continue")
                                .font(.headline)
                            Spacer()
                        }
                        .padding(.vertical, 14)
                        .background(agreed ? Color.blue : Color.gray.opacity(0.4))
                        .foregroundColor(.white)
                        .cornerRadius(12)
                    }
                    .disabled(!agreed)
                }
                .padding(22)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationBarHidden(true)
        }
        .interactiveDismissDisabled(true)
    }

    private func disclaimerBullet(icon: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundColor(.blue)
                .font(.system(size: 18))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.bold())
                Text(body).font(.footnote).foregroundColor(.secondary)
            }
        }
    }
}
