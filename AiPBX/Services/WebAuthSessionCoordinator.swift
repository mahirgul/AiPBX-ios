import Foundation
import AuthenticationServices
import UIKit

/// Runs external OAuth flows through ASWebAuthenticationSession so third-party apps
/// registering the same custom URL scheme cannot intercept the OAuth callback code.
final class WebAuthSessionCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = WebAuthSessionCoordinator()
    private var activeSession: ASWebAuthenticationSession?

    func start(url: URL, callbackScheme: String, completion: @escaping (URL?, Error?) -> Void) {
        DispatchQueue.main.async {
            self.activeSession?.cancel()
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callbackUrl, error in
                self?.activeSession = nil
                completion(callbackUrl, error)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                completion(nil, NSError(domain: ASWebAuthenticationSessionErrorDomain, code: ASWebAuthenticationSessionError.presentationContextInvalid.rawValue))
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return active?.windows.first(where: { $0.isKeyWindow }) ?? active?.windows.first ?? ASPresentationAnchor()
    }
}
