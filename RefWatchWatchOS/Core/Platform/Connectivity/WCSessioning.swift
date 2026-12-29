//
//  WCSessioning.swift
//  RefWatchWatchOS
//
//  Lightweight wrapper over WCSession to enable dependency injection in tests.
//

import Foundation
import RefWatchCore
#if canImport(WatchConnectivity)
import WatchConnectivity

protocol WCSessioning: AnyObject {
  var isReachable: Bool { get }
  var delegate: WCSessionDelegate? { get set }
  var receivedApplicationContext: [String: Any] { get }
  var canTransferFiles: Bool { get }
  var outstandingCompletedMatches: Set<WatchMatchDelivery.Key> { get }
  func activate()
  func sendMessage(_ message: [String: Any], errorHandler: @escaping (Error) -> Void)
  func transferUserInfo(_ userInfo: [String: Any])
  func transferCompletedMatch(_ url: URL, key: WatchMatchDelivery.Key)
}

final class WCSessionWrapper: WCSessioning {
  static let shared = WCSessionWrapper()
  private let underlying = WCSession.default

  var isReachable: Bool { self.underlying.isReachable }
  var delegate: WCSessionDelegate? {
    get { self.underlying.delegate }
    set { self.underlying.delegate = newValue }
  }

  var receivedApplicationContext: [String: Any] { self.underlying.receivedApplicationContext }
  var canTransferFiles: Bool {
    self.underlying.activationState == .activated && self.underlying.isCompanionAppInstalled
  }

  var outstandingCompletedMatches: Set<WatchMatchDelivery.Key> {
    Set(self.underlying.outstandingFileTransfers.compactMap { transfer in
      WatchMatchDelivery.Message.completedMatch.key(from: transfer.file.metadata ?? [:])
    })
  }

  func activate() { self.underlying.activate() }

  func sendMessage(_ message: [String: Any], errorHandler: @escaping (Error) -> Void) {
    self.underlying.sendMessage(message, replyHandler: nil, errorHandler: errorHandler)
  }

  func transferUserInfo(_ userInfo: [String: Any]) {
    self.underlying.transferUserInfo(userInfo)
  }

  func transferCompletedMatch(_ url: URL, key: WatchMatchDelivery.Key) {
    self.underlying.transferFile(url, metadata: WatchMatchDelivery.Message.completedMatch.metadata(for: key))
  }
}
#endif
