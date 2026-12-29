import Foundation
import Network
import XCTest
@testable import RefWatchiOS

@MainActor
final class BackendRedirectTransportTests: XCTestCase {
  func testDataAndStreamingPosts_whenRedirected_doNotContactTheNewLocation() async throws {
    let ready = expectation(description: "Loopback origin is listening")
    let origin = try RedirectTestOrigin(ready: { ready.fulfill() })
    defer { origin.stop() }
    await fulfillment(of: [ready], timeout: 3)
    let port = try XCTUnwrap(origin.port)
    let transport = URLSessionBackendHTTPTransport()
    defer { transport.cancel() }

    let ordinary = self.makeRequest(port: port, path: "/ordinary")
    let (_, response) = try await transport.data(for: ordinary)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 307)
    XCTAssertEqual(response.url?.path, "/ordinary")

    let streamed = try await transport.stream(for: self.makeRequest(port: port, path: "/streamed"))
    XCTAssertEqual(streamed.response.statusCode, 308)
    XCTAssertEqual(streamed.response.url?.path, "/streamed")
    for try await _ in streamed.bytes {}

    XCTAssertEqual(origin.paths, ["/ordinary", "/streamed"], "The redirect endpoint received a request")
  }

  private func makeRequest(port: UInt16, path: String) -> URLRequest {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!, timeoutInterval: 5)
    request.httpMethod = "POST"
    request.setValue("Bearer synthetic-session", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(#"{"fixture":"synthetic match sheet"}"#.utf8)
    return request
  }
}

/// A loopback-only origin that answers with redirect instructions without forwarding anything itself.
private final class RedirectTestOrigin: @unchecked Sendable {
  private let listener: NWListener
  private let queue = DispatchQueue(label: "refwatch.test.redirect-origin")
  private var recordedPaths: [String] = []

  init(ready: @escaping @Sendable () -> Void) throws {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    self.listener = try NWListener(using: params)
    self.listener.stateUpdateHandler = {
      if case .ready = $0 {
        ready()
      }
    }
    self.listener.newConnectionHandler = { [weak self] connection in
      guard let self else { connection.cancel(); return }
      connection.start(queue: self.queue)
      self.readRequest(connection)
    }
    self.listener.start(queue: self.queue)
  }

  var port: UInt16? {
    self.listener.port?.rawValue
  }

  var paths: [String] {
    self.queue.sync { self.recordedPaths }
  }

  func stop() {
    self.listener.cancel()
  }

  private func readRequest(_ connection: NWConnection, received: Data = Data()) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] chunk, _, complete, error in
      guard let self, error == nil else { connection.cancel(); return }
      var bytes = received
      if let chunk {
        bytes.append(chunk)
      }
      guard bytes.count <= 8192 else { connection.cancel(); return }
      let newline = Data("\r\n".utf8)
      guard let lineEnd = bytes.range(of: newline) else {
        if complete {
          connection.cancel()
        } else {
          self.readRequest(connection, received: bytes)
        }
        return
      }
      guard let rawLine = String(data: bytes[..<lineEnd.lowerBound], encoding: .utf8) else {
        connection.cancel()
        return
      }
      let requestLine = rawLine.split(separator: " ")
      guard requestLine.count >= 2 else { connection.cancel(); return }
      let path = String(requestLine[1])
      self.recordedPaths.append(path)

      let headers: [String] = switch path {
      case "/ordinary": ["HTTP/1.1 307 Temporary Redirect", "Location: /followed"]
      case "/streamed": ["HTTP/1.1 308 Permanent Redirect", "Location: /followed"]
      default: ["HTTP/1.1 204 No Content"]
      }
      let response = (headers + ["Content-Length: 0", "Connection: close", "", ""]).joined(separator: "\r\n")
      connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
  }
}
