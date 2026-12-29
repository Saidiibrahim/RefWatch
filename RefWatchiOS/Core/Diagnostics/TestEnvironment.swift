//
//  TestEnvironment.swift
//  RefWatchiOS
//
//  Small helper to detect XCTest runs without pulling in XCTest.
//

import Foundation

enum TestEnvironment {
  #if DEBUG
  private static let uiTestAuthStateKey = "REFWATCH_UI_TEST_AUTH_STATE"
  private static let matchSheetImportModeKey = "REFWATCH_UI_TEST_MATCH_SHEET_IMPORT_MODE"
  private static let uiTestProcessKey = "REFWATCH_UI_TEST_PROCESS"
  private static let uiTestLaunchArgument = "--refwatch-ui-testing"

  static var isRunningTests: Bool {
    let env = ProcessInfo.processInfo.environment
    return env["XCTestConfigurationFilePath"] != nil
      || env["XCTestSessionIdentifier"] != nil
  }

  static var isRunningUnitTests: Bool {
    // The host app is initialized before XCTest loads the test bundle, so inspecting
    // Bundle.allBundles here misclassifies the first test in each runner as production.
    self.isRunningTests && self.isRunningUITests == false
  }

  private static var isRunningUITests: Bool {
    let processInfo = ProcessInfo.processInfo
    return processInfo.environment[self.uiTestProcessKey] == "1"
      && processInfo.arguments.contains(self.uiTestLaunchArgument)
  }

  static var launchesSignedInUITestShell: Bool {
    self.isRunningUITests
      && ProcessInfo.processInfo.environment[self.uiTestAuthStateKey] == "signed_in"
  }

  static var launchesUITestShell: Bool {
    guard self.isRunningUITests else { return false }
    let value = ProcessInfo.processInfo.environment[self.uiTestAuthStateKey]
    return value == "signed_in" || value == "signed_out"
  }

  static var matchSheetImportUITestMode: MatchSheetImportUITestMode? {
    guard self.isRunningUITests else { return nil }
    return MatchSheetImportUITestMode(
      rawValue: ProcessInfo.processInfo.environment[self.matchSheetImportModeKey] ?? "")
  }
  #else
  static var isRunningTests: Bool {
    false
  }

  static var isRunningUnitTests: Bool {
    false
  }

  static var launchesSignedInUITestShell: Bool {
    false
  }

  static var launchesUITestShell: Bool {
    false
  }

  static var matchSheetImportUITestMode: MatchSheetImportUITestMode? {
    nil
  }
  #endif
}
