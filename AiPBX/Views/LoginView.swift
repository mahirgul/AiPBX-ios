import SwiftUI
import AuthenticationServices

public struct LoginView: View {
    @EnvironmentObject private var appState: AppState

    @State private var serverUrl: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var isSecured: Bool = true
    @State private var isPinging: Bool = false
    @State private var pingStatusText: String? = nil
    @State private var isShowingScanner: Bool = false
    @State private var pendingScannedQr: String? = nil
    @State private var otpCode: String = ""

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.groupedCanvas
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 22) {
                        // Header / Logo
                        VStack(spacing: 10) {
                            ZStack {
                                Circle()
                                    .fill(AppTheme.brand)
                                    .frame(width: 78, height: 78)
                                    .shadow(color: AppTheme.brand.opacity(0.28), radius: 10, y: 4)

                                Image(systemName: "phone.bubble.left.fill")
                                    .font(.system(size: 36, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            .padding(.top, 32)

                            Text("AiPBX")
                                .font(.system(size: 28, weight: .bold, design: .rounded))

                            Text(L("Business Communication Platform"))
                                .font(.subheadline)
                                .foregroundColor(.secondary)

                            LanguageMenu()
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(AppTheme.cardSurface))
                                .overlay(Capsule().stroke(AppTheme.cardBorder, lineWidth: 0.5))
                        }

                        // Error Banner
                        if let error = appState.errorMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(AppTheme.dangerRed)
                                Text(error)
                                    .font(.footnote)
                                    .foregroundColor(AppTheme.dangerRed)
                                Spacer()
                            }
                            .padding(12)
                            .background(AppTheme.dangerRedSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .padding(.horizontal, AppTheme.horizontalPadding)
                        }

                        // Form Card
                        AppCardSurface(padding: 18) {
                            VStack(spacing: 16) {
                                // Server URL Field
                                VStack(alignment: .leading, spacing: 6) {
                                    Label(L("PBX Server Address"), systemImage: "server.rack")
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.secondary)

                                    HStack {
                                        TextField("https://pbx.example.com", text: $serverUrl)
                                            .font(.system(size: 14.5))
                                            .autocapitalization(.none)
                                            .disableAutocorrection(true)
                                            .keyboardType(.URL)

                                        if isPinging {
                                            ProgressView()
                                                .scaleEffect(0.8)
                                        } else {
                                            Button(action: testPing) {
                                                Text("Test")
                                                    .font(.caption2.bold())
                                                    .padding(.horizontal, 9)
                                                    .padding(.vertical, 5)
                                                    .background(AppTheme.brandSoft)
                                                    .foregroundColor(AppTheme.brand)
                                                    .clipShape(Capsule())
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 44)
                                    .background(AppTheme.controlFill)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                    if let pingStatus = pingStatusText {
                                        Text(pingStatus)
                                            .font(.caption2.weight(.medium))
                                            .foregroundColor(pingStatus.hasPrefix("✓") ? AppTheme.callGreen : AppTheme.warningAmber)
                                    }
                                }

                                // Username / Extension Field
                                VStack(alignment: .leading, spacing: 6) {
                                    Label(L("Extension or Username"), systemImage: "person.fill")
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.secondary)

                                    TextField(L("e.g. 101"), text: $username)
                                        .font(.system(size: 14.5))
                                        .autocapitalization(.none)
                                        .disableAutocorrection(true)
                                        .padding(.horizontal, 12)
                                        .frame(height: 44)
                                        .background(AppTheme.controlFill)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }

                                // Password Field
                                VStack(alignment: .leading, spacing: 6) {
                                    Label(L("Password"), systemImage: "lock.fill")
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.secondary)

                                    HStack {
                                        if isSecured {
                                            SecureField(L("Enter your password"), text: $password)
                                                .font(.system(size: 14.5))
                                        } else {
                                            TextField(L("Enter your password"), text: $password)
                                                .font(.system(size: 14.5))
                                                .autocapitalization(.none)
                                                .disableAutocorrection(true)
                                        }

                                        Button(action: { isSecured.toggle() }) {
                                            Image(systemName: isSecured ? "eye.slash" : "eye")
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 44)
                                    .background(AppTheme.controlFill)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }

                                // Remember Me Toggle
                                Toggle(L("Remember Me"), isOn: $appState.rememberMe)
                                    .font(.subheadline)
                                    .tint(AppTheme.brand)
                                    .padding(.top, 2)

                                // Login Button
                                Button(action: performLogin) {
                                    HStack {
                                        if appState.isLoading {
                                            ProgressView()
                                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                                .padding(.trailing, 4)
                                        }
                                        Text(appState.isLoading ? L("Signing in...") : L("Sign In"))
                                            .font(.system(size: 15.5, weight: .semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 48)
                                    .background(AppTheme.brand)
                                    .foregroundColor(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .shadow(color: AppTheme.brand.opacity(0.25), radius: 6, y: 3)
                                }
                                .buttonStyle(.plain)
                                .disabled(appState.isLoading || username.isEmpty || password.isEmpty)
                                .opacity((username.isEmpty || password.isEmpty) ? 0.55 : 1.0)
                                .padding(.top, 4)

                                // Divider
                                HStack {
                                    Rectangle()
                                        .fill(AppTheme.divider)
                                        .frame(height: 0.5)
                                    Text(L("or"))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    Rectangle()
                                        .fill(AppTheme.divider)
                                        .frame(height: 0.5)
                                }
                                .padding(.vertical, 2)

                                // Google Login Button
                                Button(action: performGoogleLogin) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "g.circle.fill")
                                            .font(.title3)
                                            .foregroundColor(AppTheme.dangerRed)
                                        Text(L("Sign in with Google"))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                                    .background(AppTheme.controlFill)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(AppTheme.cardBorder, lineWidth: 0.5)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(appState.isLoading || serverUrl.isEmpty)

                                // Quick sign-in with a QR code button
                                Button(action: { isShowingScanner = true }) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "qrcode.viewfinder")
                                            .font(.title3)
                                            .foregroundColor(AppTheme.brand)
                                        Text(L("Sign in with QR Code"))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(AppTheme.brand)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                                    .background(AppTheme.brandSoft)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(AppTheme.brand.opacity(0.22), lineWidth: 0.5)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(appState.isLoading)
                            }
                        }
                        .padding(.horizontal, AppTheme.horizontalPadding)

                        // Version Footnote
                        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
                        if !appVersion.isEmpty {
                            Text("v\(appVersion) · Asterisk 22 WebRTC")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .padding(.bottom, 28)
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .clipped()
            }
            .navigationBarHidden(true)
            .sheet(isPresented: $isShowingScanner, onDismiss: {
                if let scanned = pendingScannedQr {
                    pendingScannedQr = nil
                    handleScannedQrCode(scanned)
                }
            }) {
                NavigationStack {
                    QRCodeScannerView { scannedCode in
                        pendingScannedQr = scannedCode
                        isShowingScanner = false
                    }
                    .navigationTitle(L("Scan QR Code"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L("Cancel")) {
                                isShowingScanner = false
                            }
                        }
                    }
                }
            }
            .onAppear {
                self.serverUrl = appState.baseUrl
                self.username = appState.savedUsername
            }
            .alert(L("Two-step verification"), isPresented: Binding(
                get: { appState.otpPromptMessage != nil },
                set: { if !$0 { appState.otpPromptMessage = nil } }
            )) {
                TextField("123456", text: $otpCode)
                    .keyboardType(.numberPad)
                Button(L("Sign in")) {
                    let code = otpCode.trimmingCharacters(in: .whitespacesAndNewlines)
                    otpCode = ""
                    Task {
                        _ = await appState.login(serverUrl: serverUrl, username: username, pass: password, otp: code)
                    }
                }
                Button(L("Cancel"), role: .cancel) { otpCode = "" }
            } message: {
                Text(appState.otpPromptMessage ?? "")
            }
        }
    }

    private func handleScannedQrCode(_ code: String) {
        guard let parsed = appState.parseScannedQrPayload(code) else {
            appState.errorMessage = L("Invalid or incompatible AiPBX QR code.")
            return
        }
        let normalized = parsed.serverUrl
        let qrToken = parsed.qrToken

        // Match against either the server already entered in this form or the previously saved PBX.
        let current = appState.cleanUrl(serverUrl) ?? appState.cleanUrl(appState.baseUrl) ?? ""
        if normalized.caseInsensitiveCompare(current) != .orderedSame {
            // A PBX different from the entered/saved server: ask the user first.
            appState.pendingLinkLogin = AppState.PendingLinkLogin(serverUrl: normalized, token: qrToken)
            return
        }
        self.serverUrl = normalized
        Task {
            let success = await appState.loginWithQr(serverUrl: normalized, qrToken: qrToken)
            if !success && appState.errorMessage == nil {
                appState.errorMessage = L("QR code sign-in failed.")
            }
        }
    }

    private func performLogin() {
        guard !username.isEmpty, !password.isEmpty else { return }
        Task {
            _ = await appState.login(serverUrl: serverUrl, username: username, pass: password)
        }
    }

    private func performGoogleLogin() {
        guard let flow = appState.startExternalAuth(serverUrl: serverUrl),
              let authUrl = ApiClient.shared.httpsEndpoint(
                  baseUrl: flow.serverUrl,
                  path: "/auth/google",
                  queryItems: [
                      URLQueryItem(name: "mobile", value: "1"),
                      URLQueryItem(name: "platform", value: "ios"),
                      URLQueryItem(name: "state", value: flow.stateNonce)
                  ]
              ) else {
            appState.errorMessage = L("Please enter a valid PBX server address.")
            return
        }
        // Use ASWebAuthenticationSession so another installed app registering aipbx:// cannot hijack the OAuth callback.
        WebAuthSessionCoordinator.shared.start(url: authUrl, callbackScheme: "aipbx") { callbackUrl, error in
            Task { @MainActor in
                if let url = callbackUrl {
                    appState.handleDeepLinkUrl(url)
                } else if let nsErr = error as NSError?,
                          !(nsErr.domain == ASWebAuthenticationSessionErrorDomain && nsErr.code == ASWebAuthenticationSessionError.canceledLogin.rawValue) {
                    appState.errorMessage = L("Google sign-in failed.")
                }
            }
        }
    }

    private func testPing() {
        guard !serverUrl.isEmpty else { return }
        isPinging = true
        pingStatusText = nil
        Task {
            do {
                let info = try await ApiClient.shared.ping(baseUrl: serverUrl)
                await MainActor.run {
                    self.isPinging = false
                    self.pingStatusText = "✓ " + L("Connection OK: %@ %@", info.service ?? "PBX", info.version ?? "")
                }
            } catch {
                await MainActor.run {
                    self.isPinging = false
                    self.pingStatusText = L("✗ Could not reach the server")
                }
            }
        }
    }
}

// MARK: - AVFoundation QR Scanner View
import AVFoundation
import AudioToolbox

struct QRCodeScannerView: UIViewControllerRepresentable {
    var onScan: (String) -> Void
    @Environment(\.presentationMode) var presentationMode

    func makeUIViewController(context: Context) -> ScannerViewController {
        let controller = ScannerViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: ScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    class Coordinator: NSObject, ScannerViewControllerDelegate {
        let parent: QRCodeScannerView
        private var didEmit = false

        init(parent: QRCodeScannerView) {
            self.parent = parent
        }

        func didFindCode(_ code: String) {
            guard !didEmit else { return }
            didEmit = true
            parent.onScan(code)
            parent.presentationMode.wrappedValue.dismiss()
        }
    }
}

protocol ScannerViewControllerDelegate: AnyObject {
    func didFindCode(_ code: String)
}

final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    weak var delegate: ScannerViewControllerDelegate?
    private var captureSession: AVCaptureSession?
    private var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let session = AVCaptureSession()
        guard let videoCaptureDevice = AVCaptureDevice.default(for: .video) else { return }
        guard let videoInput = try? AVCaptureDeviceInput(device: videoCaptureDevice) else { return }

        if session.canAddInput(videoInput) {
            session.addInput(videoInput)
        } else {
            return
        }

        let metadataOutput = AVCaptureMetadataOutput()
        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            metadataOutput.metadataObjectTypes = [.qr]
        } else {
            return
        }

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.frame = view.layer.bounds
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        self.previewLayer = preview
        self.captureSession = session

        DispatchQueue.global(qos: .userInitiated).async {
            session.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.layer.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if captureSession?.isRunning == true {
            captureSession?.stopRunning()
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        if let metadataObject = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
           let stringValue = metadataObject.stringValue {
            AudioServicesPlaySystemSound(SystemSoundID(kSystemSoundID_Vibrate))
            captureSession?.stopRunning()
            delegate?.didFindCode(stringValue)
        }
    }
}

