import XCTest
@testable import HomeAgent

@MainActor
final class HomeAgentRunnerTests: XCTestCase {
    func testToolCallThenFinalAnswer() async throws {
        let tool = RecordingTool(name: "lights", outcome: .success("3 lights on"))
        let call = AgentToolCall(id: "c1", name: "lights", arguments: ["room": .string("study")])
        let transport = ScriptedTransport([AgentTurn(text: "", toolCalls: [call]), AgentTurn(text: "Study lights are on.")])
        let runner = HomeAgentRunner(transport: transport, settings: Fixtures.settings(), tools: [tool])

        let reply = try await runner.run("turn on the study lights")

        XCTAssertEqual(reply.spokenText, "Study lights are on.")
        XCTAssertEqual(reply.toolCallsUsed, 1)
        XCTAssertEqual(tool.calls, [["room": .string("study")]])
        XCTAssertTrue(reply.detailText.contains("lights: 3 lights on"))
        // The second turn saw the system prompt, the utterance, the assistant call and the tool result.
        XCTAssertEqual(transport.seen[1].count, 4)
        XCTAssertEqual(transport.seen[1].last, .tool(callID: "c1", name: "lights", content: "3 lights on"))
        XCTAssertEqual(transport.seenTools[0].map(\.name), ["lights"])
        XCTAssertEqual(transport.requestTimeout, 9)
    }

    func testHistoryGoesBetweenSystemPromptAndUtterance() async throws {
        let transport = ScriptedTransport([AgentTurn(text: "Yes, those too.")])
        let runner = HomeAgentRunner(transport: transport, settings: Fixtures.settings(), tools: [])
        let history: [AgentMessage] = [.user("lights on"), .assistant("Lights are on.")]

        _ = try await runner.run("and the fan?", history: history)

        XCTAssertEqual(transport.seen[0], [.system("system prompt"), .user("lights on"), .assistant("Lights are on."),
                                           .user("and the fan?")])
        // Without history the request is just prompt and utterance.
        let bare = ScriptedTransport([AgentTurn(text: "Ok.")])
        _ = try await HomeAgentRunner(transport: bare, settings: Fixtures.settings(), tools: []).run("hi")
        XCTAssertEqual(bare.seen[0], [.system("system prompt"), .user("hi")])
    }

    func testFailedToolIsReportedToTheModelNotThrown() async throws {
        let tool = RecordingTool(name: "lights", outcome: .failure(ToolBoom()))
        let transport = ScriptedTransport([
            AgentTurn(text: "", toolCalls: [AgentToolCall(id: "c1", name: "lights", arguments: [:])]),
            AgentTurn(text: "Could not.")])
        let reply = try await HomeAgentRunner(transport: transport, settings: Fixtures.settings(), tools: [tool]).run("go")
        XCTAssertEqual(transport.seen[1].last, .tool(callID: "c1", name: "lights", content: "ERR: boom"))
        XCTAssertEqual(reply.toolCallsUsed, 1)
    }

    func testUnknownToolAndBudget() async throws {
        let tool = RecordingTool(name: "lights", outcome: .success("ok"))
        let calls = [AgentToolCall(id: "a", name: "lights", arguments: [:]), AgentToolCall(id: "b", name: "lights", arguments: [:]),
                     AgentToolCall(id: "c", name: "ghost", arguments: [:])]
        let transport = ScriptedTransport([AgentTurn(text: "", toolCalls: calls), AgentTurn(text: "Done.")])
        let reply = try await HomeAgentRunner(transport: transport, settings: Fixtures.settings(maxToolCalls: 1), tools: [tool]).run("go")
        XCTAssertEqual(tool.calls.count, 1)
        XCTAssertEqual(reply.toolCallsUsed, 1)
        let results = transport.seen[1].compactMap { message -> String? in
            if case .tool(_, _, let content) = message { return content }
            return nil
        }
        XCTAssertEqual(results, ["ok", "ERR: budget spent", "ERR: no such tool ghost"])
    }

    func testStepLimit() async {
        let call = AgentToolCall(id: "c", name: "lights", arguments: [:])
        let transport = ScriptedTransport(Array(repeating: AgentTurn(text: "", toolCalls: [call]), count: 5))
        let runner = HomeAgentRunner(transport: transport, settings: Fixtures.settings(maxSteps: 3),
                                     tools: [RecordingTool(name: "lights", outcome: .success("ok"))])
        do {
            _ = try await runner.run("loop")
            XCTFail("expected stepsExhausted")
        } catch {
            XCTAssertEqual(error as? HomeAgentError, .stepsExhausted(limit: 3))
        }
        XCTAssertEqual(transport.seen.count, 3)
    }

    func testUnavailableTransportAndEmptyReply() async {
        let transport = ScriptedTransport([])
        transport.unavailableReason = "not configured"
        do {
            _ = try await HomeAgentRunner(transport: transport, settings: Fixtures.settings(), tools: []).run("hi")
            XCTFail("expected unavailable")
        } catch {
            XCTAssertEqual(error as? AgentTransportError, .unavailable("not configured"))
        }
        let blank = ScriptedTransport([AgentTurn(text: "  ")])
        do {
            _ = try await HomeAgentRunner(transport: blank, settings: Fixtures.settings(), tools: []).run("hi")
            XCTFail("expected emptyReply")
        } catch {
            XCTAssertEqual(error as? HomeAgentError, .emptyReply)
        }
    }

    func testSpokenTextIsFirstParagraphCutAtSentence() {
        let settings = Fixtures.settings(spokenMax: 30)
        XCTAssertEqual(settings.spoken(from: "Done.\n\nDetails follow here."), "Done.")
        XCTAssertEqual(settings.spoken(from: "First one. Second one is longer than the cap"), "First one.")
        XCTAssertEqual(Fixtures.settings().spoken(from: "A long sentence stays whole without a cap."), "A long sentence stays whole without a cap.")
    }

    func testEngineFactoryRefusesOpenAIProviderWithoutKey() {
        let provider = ModelProvider.openAICompatible(displayName: "X", baseURL: "http://localhost:1/v1", modelID: "m")
        XCTAssertThrowsError(try AgentEngineFactory.makeEngine(for: provider, settings: Fixtures.settings(), keys: MemoryKeyStore(),
                                                               session: .shared)) { error in
            XCTAssertEqual(error as? ProviderFailure, .missingKey)
        }
    }
}
