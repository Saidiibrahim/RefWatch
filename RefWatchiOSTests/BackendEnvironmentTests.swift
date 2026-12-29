import Foundation
import XCTest
@testable import RefWatchiOS

@MainActor
final class BackendEnvironmentTests: XCTestCase {
  private let production = [
    "BACKEND_API_BASE_URL": "https://api.refwatch.test",
    "WORKOS_CLIENT_ID": "client_UnitProduction",
  ]

  func testLoad_whenOnlyProcessHasSettings_allowsInjectionOnlyInDebug() throws {
    #if DEBUG
    let local = [
      "WORKOS_STAGING_CLIENT_ID": "client_Debug",
      "BACKEND_STAGING_API_BASE_URL": "http://127.0.0.1:8787",
    ]
    let environment = try BackendEnvironment.load(infoDictionary: [:], processEnvironment: local)
    XCTAssertEqual(environment.workOSClientId, "client_Debug")
    XCTAssertEqual(environment.baseURL.absoluteString, "http://127.0.0.1:8787")
    #else
    XCTAssertThrowsError(try BackendEnvironment.load(infoDictionary: [:], processEnvironment: self.production)) {
      XCTAssertEqual($0 as? BackendEnvironment.ConfigurationError, .invalidBaseURL)
    }
    #endif
  }

  func testLoad_whenStagingPairIsPresent_keepsTheClientAndEndpointTogether() throws {
    var configuration = self.production
    configuration["WORKOS_STAGING_CLIENT_ID"] = "client_UnitStaging"
    configuration["BACKEND_STAGING_API_BASE_URL"] = "https://staging.refwatch.test"

    let environment = try BackendEnvironment.load(infoDictionary: configuration, processEnvironment: [:])
    #if DEBUG
    XCTAssertEqual(environment.workOSClientId, "client_UnitStaging")
    XCTAssertEqual(environment.baseURL.absoluteString, "https://staging.refwatch.test")
    #else
    XCTAssertEqual(environment.workOSClientId, "client_UnitProduction")
    XCTAssertEqual(environment.baseURL.absoluteString, "https://api.refwatch.test")
    #endif
  }

  func testLoad_whenOnlyStagingClientIsSet_cannotPairItWithProductionAPI() throws {
    var configuration = self.production
    configuration["WORKOS_STAGING_CLIENT_ID"] = "client_UnitStaging"
    #if DEBUG
    XCTAssertThrowsError(try BackendEnvironment.load(infoDictionary: configuration, processEnvironment: [:])) {
      XCTAssertEqual($0 as? BackendEnvironment.ConfigurationError, .incompleteStagingConfiguration)
    }
    #else
    let environment = try BackendEnvironment.load(infoDictionary: configuration, processEnvironment: [:])
    XCTAssertEqual(environment.workOSClientId, "client_UnitProduction")
    XCTAssertEqual(environment.baseURL.absoluteString, "https://api.refwatch.test")
    #endif
  }

  func testLoad_whenCredentialsOrInsecureRemoteURLAreProvided_rejectsConfiguration() {
    for url in ["https://user:password@api.refwatch.test", "http://api.refwatch.test"] {
      var configuration = self.production
      configuration["BACKEND_API_BASE_URL"] = url
      XCTAssertThrowsError(try BackendEnvironment.load(infoDictionary: configuration, processEnvironment: [:])) {
        XCTAssertEqual($0 as? BackendEnvironment.ConfigurationError, .invalidBaseURL)
      }
    }
  }
}
