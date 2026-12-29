import RefWatchCore
import SwiftUI
import XCTest
@testable import RefWatch_Watch_App

@MainActor
final class TimerFaceFactoryTests: XCTestCase {
  func testTimerActions_whenUsingFaceModel_updateTheSameMatch() async {
    let match = MatchViewModel(haptics: NoopHaptics())
    match.createMatch()
    match.startMatch()
    defer { match.resetMatch() }
    let face: any TimerFaceModel = match

    face.pauseMatch()
    XCTAssertTrue(match.isPaused)
    face.resumeMatch()
    XCTAssertFalse(match.isPaused)
    face.beginStoppage()
    XCTAssertTrue(match.isInStoppage)
    face.endStoppage()
    XCTAssertFalse(match.isInStoppage)

    // Let any snapshots queued by pause or resume arrive.
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    XCTAssertFalse(match.isPaused)
    XCTAssertFalse(match.isInStoppage)
  }

  func testBuild_whenSwitchingFaces_keepsThePausedMatchAndItsPeriod() {
    let match = MatchViewModel(haptics: NoopHaptics())
    match.createMatch()
    match.startMatch()
    match.pauseMatch()
    defer { match.resetMatch() }
    let id = match.currentMatch?.id
    let period = match.currentPeriod
    XCTAssertNotNil(id)

    for style in TimerFaceStyle.allCases {
      _ = TimerFaceFactory.view(for: style, model: match).environment(\.haptics, NoopHaptics())
      XCTAssertTrue(match.isPaused, style.rawValue)
      XCTAssertEqual(match.currentMatch?.id, id, style.rawValue)
      XCTAssertEqual(match.currentPeriod, period, style.rawValue)
    }
  }

  func testLayout_whenShowingScoreboard_alsoShowsThePeriod() {
    for style in [TimerFaceStyle.standard, .proStoppage] {
      XCTAssertTrue(style.showsScoreboard)
      XCTAssertTrue(style.showsPeriodIndicator)
    }
  }

  func testLayout_whenGlancing_keepsOnlyTheTimer() {
    XCTAssertFalse(TimerFaceStyle.glance.showsScoreboard)
    XCTAssertFalse(TimerFaceStyle.glance.showsPeriodIndicator)
  }
}
