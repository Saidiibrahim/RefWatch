import AuthenticationServices
import UIKit

/// Presents AuthKit in an ephemeral system browser and returns the callback for validation.
@MainActor
final class WorkOSBrowserSession: NSObject, ASWebAuthenticationPresentationContextProviding {
  private let anchor: ASPresentationAnchor
  private var browser: ASWebAuthenticationSession?
  private var continuation: CheckedContinuation<URL, Error>?

  init(anchor: ASPresentationAnchor) {
    self.anchor = anchor
  }

  static func foregroundAnchor() -> ASPresentationAnchor? {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
      .flatMap(\.windows)
      .first(where: \.isKeyWindow)
  }

  func open(_ authorizationURL: URL, callbackScheme: String) async throws -> URL {
    try Task.checkCancellation()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        let completion: ASWebAuthenticationSession.CompletionHandler = { [weak self] url, error in
          Task { @MainActor in
            if let url {
              self?.finish(.success(url))
            } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
              self?.finish(.failure(WorkOSAuthError.canceled))
            } else {
              self?.finish(.failure(WorkOSAuthError.signInFailed))
            }
          }
        }
        let browser: ASWebAuthenticationSession
        if #available(iOS 17.4, *) {
          browser = ASWebAuthenticationSession(
            url: authorizationURL, callback: .customScheme(callbackScheme), completionHandler: completion)
        } else {
          browser = ASWebAuthenticationSession(
            url: authorizationURL, callbackURLScheme: callbackScheme, completionHandler: completion)
        }
        self.browser = browser
        browser.presentationContextProvider = self
        browser.prefersEphemeralWebBrowserSession = true
        if !browser.start() { finish(.failure(WorkOSAuthError.signInFailed)) }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.cancel() }
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    anchor
  }

  private func cancel() {
    let browser = self.browser
    finish(.failure(WorkOSAuthError.canceled))
    browser?.cancel()
  }

  private func finish(_ result: Result<URL, Error>) {
    let waiting = continuation
    continuation = nil
    browser = nil
    waiting?.resume(with: result)
  }
}
