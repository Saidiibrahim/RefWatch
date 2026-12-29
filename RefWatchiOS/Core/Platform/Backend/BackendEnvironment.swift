import CryptoKit
import Foundation

struct BackendEnvironment: Equatable {
  enum ConfigurationError: LocalizedError, Equatable {
    case invalidBaseURL
    case invalidClientId
    case incompleteStagingConfiguration

    var errorDescription: String? {
      switch self {
      case .invalidBaseURL: "RefWatch needs a valid secure API URL."
      case .invalidClientId: "RefWatch needs a valid WorkOS client ID."
      case .incompleteStagingConfiguration: "Configure the staging API and WorkOS client together."
      }
    }
  }

  let baseURL: URL
  let workOSClientId: String

  static func load(
    infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
    processEnvironment: [String: String]? = nil) throws -> BackendEnvironment
  {
    #if DEBUG
    let overrides = processEnvironment ?? ProcessInfo.processInfo.environment
    #else
    // A distributed app must use the client and API from the signed bundle.
    let overrides: [String: String] = [:]
    #endif
    func configured(_ key: String) -> String {
      self.value(for: key, in: infoDictionary, environment: overrides)
    }

    var rawURL = configured("BACKEND_API_BASE_URL")
    var clientId = configured("WORKOS_CLIENT_ID")
    #if DEBUG
    let stagedURL = configured("BACKEND_STAGING_API_BASE_URL")
    let stagedClient = configured("WORKOS_STAGING_CLIENT_ID")
    if !stagedURL.isEmpty || !stagedClient.isEmpty {
      guard !stagedURL.isEmpty, !stagedClient.isEmpty else {
        throw ConfigurationError.incompleteStagingConfiguration
      }
      (rawURL, clientId) = (stagedURL, stagedClient)
    }
    #endif
    guard let parts = URLComponents(string: rawURL),
          let host = parts.host, !host.isEmpty,
          parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
          parts.scheme == "https" || allowsLocalHTTP(parts),
          let url = parts.url
    else {
      throw ConfigurationError.invalidBaseURL
    }

    guard clientId.hasPrefix("client_"),
          !clientId.dropFirst(7).isEmpty,
          clientId.dropFirst(7).utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
          })
    else {
      throw ConfigurationError.invalidClientId
    }
    return BackendEnvironment(baseURL: url, workOSClientId: clientId)
  }

  var identityCacheKey: String {
    "RefWatch.workosIdentity.v1.\(self.scopeHash)"
  }

  func accountScope(for userId: UUID) -> String {
    "\(self.scopeHash).\(userId.uuidString.lowercased())"
  }

  private var scopeHash: String {
    let endpoint = self.baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let digest = SHA256.hash(data: Data("\(self.workOSClientId)\n\(endpoint)".utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private static func value(
    for key: String,
    in infoDictionary: [String: Any]?,
    environment: [String: String]) -> String
  {
    let value = [infoDictionary?[key] as? String, environment[key]]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty && !$0.contains("$(") }
    return value?.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) ?? ""
  }

  private static func allowsLocalHTTP(_ parts: URLComponents) -> Bool {
    #if DEBUG
    parts.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(parts.host ?? "")
    #else
    false
    #endif
  }
}
