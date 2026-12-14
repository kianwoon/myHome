import XCTest
@testable import HomeAgent

final class ModelProviderTests: XCTestCase {
    func testDefaultIsAppleOnDevice() {
        let config = ModelProviderConfig.initial(appleDisplayName: "Apple")
        XCTAssertEqual(config.selected.kind, .appleOnDevice)
        XCTAssertEqual(config.providers.count, 1)
        XCTAssertNil(config.selected.configurationProblem)
    }

    func testOnlyOffDeviceProvidersNeedSharingConsent() {
        XCTAssertFalse(ModelProvider.appleOnDevice(displayName: "Apple").needsSharingConsent)
        var custom = ModelProvider.openAICompatible(displayName: "Router", baseURL: "https://example.test/api/v1/", modelID: "m")
        XCTAssertTrue(custom.needsSharingConsent)
        custom.grantSharingConsent()
        XCTAssertFalse(custom.needsSharingConsent)
        custom.revokeSharingConsent()
        XCTAssertTrue(custom.needsSharingConsent)
    }

    func testConsentLapsesWhenTheBaseURLChanges() {
        var custom = ModelProvider.openAICompatible(displayName: "Router", baseURL: "https://example.test/api/v1", modelID: "m")
        custom.grantSharingConsent()
        custom.baseURL = "https://example.test/api/v1/"
        XCTAssertFalse(custom.needsSharingConsent, "a trailing slash is the same endpoint")
        custom.baseURL = "https://other.test/v1"
        XCTAssertTrue(custom.needsSharingConsent)
    }

    func testDataSavedBeforeConsentDecodesAsNotAgreed() throws {
        let saved = #"{"id":"x","displayName":"Router","kind":"openAICompatible","baseURL":"https://example.test/v1","modelID":"m","keychainAccount":"x"}"#
        let provider = try JSONDecoder().decode(ModelProvider.self, from: Data(saved.utf8))
        XCTAssertNil(provider.sharingConsentURL)
        XCTAssertTrue(provider.needsSharingConsent)
    }

    func testCodableRoundTripKeepsEverythingButNeverAKey() throws {
        var config = ModelProviderConfig.initial(appleDisplayName: "Apple")
        let custom = ModelProvider.openAICompatible(displayName: "Router", baseURL: "https://example.test/api/v1", modelID: "vendor/model-x")
        config.add(custom, select: true)

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ModelProviderConfig.self, from: data)
        XCTAssertEqual(decoded, config)
        XCTAssertEqual(decoded.selected, custom)
        XCTAssertEqual(decoded.selected.keychainAccount, custom.id)

        let text = String(decoding: data, as: UTF8.self).lowercased()
        XCTAssertFalse(text.contains("apikey"))
        XCTAssertFalse(text.contains("secret"))
    }

    func testRemoveFallsBackToAppleAndAppleCannotBeRemoved() {
        var config = ModelProviderConfig.initial(appleDisplayName: "Apple")
        let custom = ModelProvider.openAICompatible(displayName: "Router", baseURL: "https://example.test/v1", modelID: "m")
        config.add(custom, select: true)
        config.remove(id: custom.id)
        XCTAssertEqual(config.selected.kind, .appleOnDevice)
        config.remove(id: ModelProvider.appleOnDeviceID)
        XCTAssertEqual(config.providers.count, 1)
    }

    func testStaleSelectionFallsBackToApple() {
        var config = ModelProviderConfig.initial(appleDisplayName: "Apple")
        config.selectedID = "gone"
        XCTAssertEqual(config.selected.kind, .appleOnDevice)
    }

    func testConfigurationProblems() {
        let ok = ModelProvider.openAICompatible(displayName: "A", baseURL: "https://example.test/v1/", modelID: "m")
        XCTAssertNil(ok.configurationProblem)
        XCTAssertEqual(ok.resolvedBaseURL?.absoluteString, "https://example.test/v1")
        var bad = ok
        bad.baseURL = "not a url"
        XCTAssertEqual(bad.configurationProblem, .invalidBaseURL)
        bad.baseURL = "ftp://example.test"
        XCTAssertEqual(bad.configurationProblem, .invalidBaseURL)
        var noModel = ok
        noModel.modelID = "  "
        XCTAssertEqual(noModel.configurationProblem, .noModel)
    }

    func testUserDefaultsPersistence() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        var config = ModelProviderConfig.load(defaults: suite, key: "k", appleDisplayName: "Apple")
        XCTAssertEqual(config.providers.count, 1)
        config.add(.openAICompatible(displayName: "R", baseURL: "https://example.test/v1", modelID: "m"), select: true)
        config.save(to: suite, key: "k")
        XCTAssertEqual(ModelProviderConfig.load(defaults: suite, key: "k", appleDisplayName: "Apple"), config)
    }

    func testSettingsFromPlistDictionary() throws {
        let root: [String: Any] = ["agent": [
            "systemPrompt": "be brief", "maxSteps": 5, "maxToolCalls": 9, "requestTimeoutSeconds": 20.0, "spokenMaxCharacters": 120,
            "toolMessages": ["budgetReached": "b", "unknownTool": "u", "errorPrefix": "E:"],
            "presets": [["displayName": "P", "kind": "openAICompatible", "baseURL": "https://example.test/v1", "modelID": "m"]],
        ] as [String: Any]]
        let settings = try HomeAgentSettings(plistRoot: root, agentKey: "agent")
        XCTAssertEqual(settings.maxSteps, 5)
        XCTAssertEqual(settings.toolMessages.errorPrefix, "E:")
        let provider = try XCTUnwrap(settings.presets.first).makeProvider()
        XCTAssertEqual(provider.kind, .openAICompatible)
        XCTAssertEqual(provider.modelID, "m")
        XCTAssertNil(settings.maxTokens)

        XCTAssertThrowsError(try HomeAgentSettings(plistRoot: [:], agentKey: "agent")) { error in
            XCTAssertEqual(error as? HomeAgentSettings.LoadError, .missingConfiguration)
        }
        XCTAssertThrowsError(try HomeAgentSettings(plistRoot: ["agent": ["maxSteps": 1]], agentKey: "agent"))
    }
}
