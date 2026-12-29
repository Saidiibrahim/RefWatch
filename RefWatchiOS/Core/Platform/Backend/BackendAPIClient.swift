import Foundation

enum BackendHTTPMethod: String {
  case delete = "DELETE"
  case get = "GET"
  case post = "POST"
  case put = "PUT"
}

struct BackendHTTPStream {
  let response: HTTPURLResponse
  let bytes: AsyncThrowingStream<Data, Error>
}

protocol BackendHTTPTransport {
  func data(for request: URLRequest) async throws -> (Data, URLResponse)
  func stream(for request: URLRequest) async throws -> BackendHTTPStream
}

private nonisolated final class RefWatchRejectsRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void)
  {
    // API requests contain a session and may carry private account data.
    completionHandler(nil)
  }
}

final class URLSessionBackendHTTPTransport: BackendHTTPTransport {
  private static let redirects = RefWatchRejectsRedirects()
  private let session: URLSession

  init(protocolClasses: [AnyClass]? = nil) {
    let configuration = URLSessionConfiguration.ephemeral
    if let protocolClasses { configuration.protocolClasses = protocolClasses }
    session = URLSession(configuration: configuration)
  }

  deinit { session.finishTasksAndInvalidate() }

  func cancel() { session.invalidateAndCancel() }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    try await session.data(for: request, delegate: Self.redirects)
  }

  func stream(for request: URLRequest) async throws -> BackendHTTPStream {
    let (source, response) = try await session.bytes(for: request, delegate: Self.redirects)
    guard let httpResponse = response as? HTTPURLResponse else {
      throw BackendAPIError.invalidResponse
    }
    let stream = AsyncThrowingStream<Data, Error> { continuation in
      let task = Task {
        do {
          var buffer = Data()
          buffer.reserveCapacity(4096)
          for try await byte in source {
            try Task.checkCancellation()
            buffer.append(byte)
            if byte == 0x0A || buffer.count >= 4096 {
              continuation.yield(buffer)
              buffer.removeAll(keepingCapacity: true)
            }
          }
          if buffer.isEmpty == false { continuation.yield(buffer) }
          continuation.finish()
        } catch is CancellationError {
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
    return BackendHTTPStream(response: httpResponse, bytes: stream)
  }
}

final class BackendAPIClient {
  private struct ErrorEnvelope: Decodable {
    let message: String?
    let error: String?
    let requestedAt: Date?

    private enum CodingKeys: String, CodingKey { case message, error, requestedAt }

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: CodingKeys.self)
      message = try? fields.decode(String.self, forKey: .message)
      error = try? fields.decode(String.self, forKey: .error)
      requestedAt = try? fields.decode(Date.self, forKey: .requestedAt)
    }
  }

  private let baseURL: URL
  private let tokenProvider: any SessionTokenProviding
  private let transport: any BackendHTTPTransport
  private let encoder: JSONEncoder
  private let decoder: JSONDecoder

  init(
    baseURL: URL,
    tokenProvider: any SessionTokenProviding,
    transport: any BackendHTTPTransport = URLSessionBackendHTTPTransport(),
    encoder: JSONEncoder = BackendAPIClient.makeEncoder(),
    decoder: JSONDecoder = BackendAPIClient.makeDecoder())
  {
    self.baseURL = baseURL
    self.tokenProvider = tokenProvider
    self.transport = transport
    self.encoder = encoder
    self.decoder = decoder
  }

  func send<Response: Decodable>(
    _ responseType: Response.Type = Response.self,
    path: String,
    method: BackendHTTPMethod = .get,
    queryItems: [URLQueryItem] = [],
    body: (any Encodable)? = nil,
    idempotencyKey: String? = nil) async throws -> Response
  {
    let request = try await makeRequest(
      path: path,
      method: method,
      queryItems: queryItems,
      body: body,
      idempotencyKey: idempotencyKey,
      accept: "application/json")
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await transport.data(for: request)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as BackendAPIError {
      throw error
    } catch {
      throw BackendAPIError.transport(message: error.localizedDescription)
    }
    try checkCurrentSession()
    try validate(response: response, data: data)
    do {
      return try decoder.decode(Response.self, from: data)
    } catch {
      throw BackendAPIError.decoding(message: error.localizedDescription)
    }
  }

  func sendWithoutResponse(
    path: String,
    method: BackendHTTPMethod,
    queryItems: [URLQueryItem] = [],
    body: (any Encodable)? = nil,
    idempotencyKey: String? = nil) async throws
  {
    let request = try await makeRequest(
      path: path,
      method: method,
      queryItems: queryItems,
      body: body,
      idempotencyKey: idempotencyKey,
      accept: "application/json")
    do {
      let (data, response) = try await transport.data(for: request)
      try checkCurrentSession()
      try validate(response: response, data: data)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as BackendAPIError {
      throw error
    } catch {
      throw BackendAPIError.transport(message: error.localizedDescription)
    }
  }

  func stream(
    path: String,
    method: BackendHTTPMethod = .post,
    queryItems: [URLQueryItem] = [],
    body: (any Encodable)? = nil,
    accept: String = "text/event-stream") async throws -> BackendHTTPStream
  {
    let request = try await makeRequest(
      path: path,
      method: method,
      queryItems: queryItems,
      body: body,
      idempotencyKey: nil,
      accept: accept)
    do {
      let stream = try await transport.stream(for: request)
      try checkCurrentSession()
      let status = stream.response.statusCode
      guard (200..<300).contains(status) else {
        let data = status == 403 ? await boundedErrorBody(stream.bytes) : nil
        try checkCurrentSession()
        throw mapHTTPError(status: status, data: data)
      }
      return stream
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as BackendAPIError {
      throw error
    } catch {
      throw BackendAPIError.transport(message: error.localizedDescription)
    }
  }

  private func makeRequest(
    path: String,
    method: BackendHTTPMethod,
    queryItems: [URLQueryItem],
    body: (any Encodable)?,
    idempotencyKey: String?,
    accept: String) async throws -> URLRequest
  {
    guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
      throw BackendAPIError.invalidRequest
    }
    let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
    let requestPath = path.hasPrefix("/") ? path : "/\(path)"
    components.path = basePath + requestPath
    components.queryItems = queryItems.isEmpty ? nil : queryItems
    guard let url = components.url else { throw BackendAPIError.invalidRequest }

    try checkCurrentSession()
    let token: String
    do {
      token = try await tokenProvider.sessionToken()
    } catch is CancellationError {
      throw CancellationError()
    } catch WorkOSAuthError.temporarilyUnavailable {
      throw BackendAPIError.localAuthenticationUnavailable(
        message: WorkOSAuthError.temporarilyUnavailable.errorDescription)
    } catch {
      throw BackendAPIError.unauthenticated(message: nil)
    }
    try checkCurrentSession()

    var request = URLRequest(url: url)
    request.httpMethod = method.rawValue
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(accept, forHTTPHeaderField: "Accept")
    if let idempotencyKey, idempotencyKey.isEmpty == false {
      request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
    }
    if let body {
      do {
        request.httpBody = try encoder.encode(BackendAnyEncodable(body))
      } catch {
        throw BackendAPIError.encoding(message: error.localizedDescription)
      }
    }
    return request
  }

  private func checkCurrentSession() throws {
    try Task.checkCancellation()
    do {
      try tokenProvider.assertCurrentSession()
    } catch {
      throw BackendAPIError.unauthenticated(message: nil)
    }
  }

  private func validate(response: URLResponse, data: Data) throws {
    guard let response = response as? HTTPURLResponse else {
      throw BackendAPIError.invalidResponse
    }
    guard (200..<300).contains(response.statusCode) else {
      throw mapHTTPError(status: response.statusCode, data: data)
    }
  }

  private func boundedErrorBody(_ bytes: AsyncThrowingStream<Data, Error>) async -> Data? {
    var body = Data()
    do {
      for try await chunk in bytes {
        guard chunk.count <= 16_384 - body.count else { return nil }
        body.append(chunk)
      }
      return body
    } catch {
      return nil
    }
  }

  private func mapHTTPError(status: Int, data: Data?) -> BackendAPIError {
    let envelope = data.flatMap { try? decoder.decode(ErrorEnvelope.self, from: $0) }
    let message = envelope?.message ?? envelope?.error
    switch status {
    case 401:
      tokenProvider.handleAccountDenial(.sessionRejected)
      return .accountDenied(.sessionRejected)
    case 403:
      if let code = envelope?.error,
         let denial = BackendAccountDenial(code: code, requestedAt: envelope?.requestedAt)
      {
        tokenProvider.handleAccountDenial(denial)
        return .accountDenied(denial)
      }
      return .forbidden(message: message)
    case 400, 409, 422: return .validation(message: message, details: data)
    default: return .server(status: status, message: message)
    }
  }

  static func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }

  static func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let standard = ISO8601DateFormatter()
    standard.formatOptions = [.withInternetDateTime]
    decoder.dateDecodingStrategy = .custom { decoder in
      let container = try decoder.singleValueContainer()
      let value = try container.decode(String.self)
      if let date = fractional.date(from: value) ?? standard.date(from: value) { return date }
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO-8601 date: \(value)")
    }
    return decoder
  }
}

private struct BackendAnyEncodable: Encodable {
  private let encodeValue: (Encoder) throws -> Void

  init(_ value: any Encodable) {
    encodeValue = { encoder in
      try value.encode(to: encoder)
    }
  }

  func encode(to encoder: Encoder) throws {
    try encodeValue(encoder)
  }
}
