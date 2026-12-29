import Foundation
import XCTest
@testable import RefWatchiOS

@MainActor
final class BackendStreamingTransportTests: XCTestCase {
  func testStream_whenUpstreamIsStillOpen_deliversTheFirstShortLine() async {
    let transport = URLSessionBackendHTTPTransport(protocolClasses: [OpenSSEProtocol.self])
    let firstLine = expectation(description: "SSE line delivered before upstream closes")
    let consumer = Task {
      do {
        let response = try await transport.stream(for: URLRequest(url: URL(string: "https://sse.refwatch.test")!))
        for try await data in response.bytes {
          XCTAssertEqual(String(data: data, encoding: .utf8), "event: response.output_text.delta\n")
          firstLine.fulfill()
          return
        }
      } catch is CancellationError {
        return
      } catch {
        XCTFail("Fixture stream failed: \(error)")
        firstLine.fulfill()
      }
    }
    defer {
      consumer.cancel()
      transport.cancel()
    }
    await fulfillment(of: [firstLine], timeout: 3)
  }
}

private final class OpenSSEProtocol: URLProtocol, @unchecked Sendable {
  override static func canInit(with request: URLRequest) -> Bool {
    request.url?.host == "sse.refwatch.test"
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    let response = HTTPURLResponse(
      url: request.url!,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "text/event-stream"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("event: response.output_text.delta\n".utf8))
  }

  override func stopLoading() {}
}
