import XCTest
@testable import HomeAgent

/// Serves canned replies and keeps the requests it saw. Bodies arrive as a stream, not httpBody.
final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest, Data) -> (Int, Data))?
    nonisolated(unsafe) static var requests: [(request: URLRequest, body: Data)] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            defer { buffer.deallocate(); stream.close() }
            while stream.hasBytesAvailable {
                let count = stream.read(buffer, maxLength: 4096)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
        }
        Self.requests.append((request, body))
        let (status, data) = Self.handler?(request, body) ?? (500, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class OpenAICompatibleTransportTests: XCTestCase {
    private let fakeKey = "sk-fake-0123456789abcdef"
    private var keys = MemoryKeyStore()
    private var provider = ModelProvider.openAICompatible(displayName: "Router", baseURL: "https://example.test/api/v1/", modelID: "vendor/model-x")

    override func setUp() {
        StubURLProtocol.requests = []
        StubURLProtocol.handler = nil
        keys = MemoryKeyStore()
        provider = ModelProvider.openAICompatible(displayName: "Router", baseURL: "https://example.test/api/v1/", modelID: "vendor/model-x")
        keys.keys[provider.keychainAccount ?? ""] = fakeKey
    }

    private func makeTransport(maxTokens: Int? = nil) -> OpenAICompatibleTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return OpenAICompatibleTransport(provider: provider, keys: keys, session: URLSession(configuration: configuration),
                                         requestTimeout: 7, maxTokens: maxTokens)
    }

    private func json(_ object: Any) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }

    private let tools = [AgentToolDefinition(name: "lights", description: "d",
                                             parameters: .object(["type": .string("object"), "properties": .object([:])]))]

    func testRequestMapping() async throws {
        StubURLProtocol.handler = { _, _ in (200, self.json(["choices": [["message": ["content": "hi"], "finish_reason": "stop"]]])) }
        let history: [AgentMessage] = [
            .system("sys"), .user("go"),
            .assistant(text: "", toolCalls: [AgentToolCall(id: "c1", name: "lights", arguments: ["room": .string("study")])], reasoning: nil),
            .tool(callID: "c1", name: "lights", content: "ok")]
        _ = try await makeTransport(maxTokens: 321).complete(history, tools: tools)

        let seen = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(seen.request.url?.absoluteString, "https://example.test/api/v1/" + OpenAICompatibleTransport.endpointPath)
        XCTAssertEqual(seen.request.httpMethod, "POST")
        XCTAssertEqual(seen.request.value(forHTTPHeaderField: "authorization"), "Bearer " + fakeKey)
        XCTAssertEqual(seen.request.timeoutInterval, 7)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: seen.body) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "vendor/model-x")
        XCTAssertEqual(body["max_completion_tokens"] as? Int, 321)
        XCTAssertEqual(body["tool_choice"] as? String, "auto")
        let wireTools = try XCTUnwrap(body["tools"] as? [[String: Any]])
        XCTAssertEqual((wireTools.first?["function"] as? [String: Any])?["name"] as? String, "lights")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["system", "user", "assistant", "tool"])
        let call = try XCTUnwrap((messages[2]["tool_calls"] as? [[String: Any]])?.first)
        XCTAssertEqual(call["id"] as? String, "c1")
        XCTAssertEqual((call["function"] as? [String: Any])?["arguments"] as? String, "{\"room\":\"study\"}")
        XCTAssertEqual(messages[3]["tool_call_id"] as? String, "c1")
    }

    func testResponseMappingToolCallsAndUsage() async throws {
        StubURLProtocol.handler = { _, _ in
            (200, self.json(["choices": [["finish_reason": "tool_calls", "message": [
                "content": NSNull(), "reasoning_content": "thinking",
                "tool_calls": [["id": "abc", "type": "function", "function": ["name": "lights", "arguments": "{\"level\":40}"]]]]]],
                             "usage": ["prompt_tokens": 11, "completion_tokens": 5]]))
        }
        let turn = try await makeTransport().complete([.user("go")], tools: tools)
        XCTAssertEqual(turn.toolCalls, [AgentToolCall(id: "abc", name: "lights", arguments: ["level": .number(40)])])
        XCTAssertEqual(turn.reasoning, "thinking")
        XCTAssertEqual(turn.finishReason, "tool_calls")
        XCTAssertEqual(turn.usage, AgentUsage(promptTokens: 11, completionTokens: 5))
        XCTAssertEqual(turn.wire, .native)
    }

    func testResponseMappingTextStripsThinking() async throws {
        StubURLProtocol.handler = { _, _ in (200, self.json(["choices": [["message": ["content": "<think>hmm</think>Lights are on."]]]])) }
        let turn = try await makeTransport().complete([.user("go")], tools: tools)
        XCTAssertEqual(turn.text, "Lights are on.")
        XCTAssertTrue(turn.toolCalls.isEmpty)
    }

    func testEmptyAndTruncatedReplies() async {
        StubURLProtocol.handler = { _, _ in (200, self.json(["choices": [["message": ["content": ""], "finish_reason": "length"]]])) }
        do { _ = try await makeTransport().complete([.user("go")], tools: tools); XCTFail("expected failure") }
        catch { XCTAssertEqual(error as? ProviderFailure, .outOfTokens) }
        StubURLProtocol.handler = { _, _ in (200, self.json(["choices": [["message": ["content": ""], "finish_reason": "stop"]]])) }
        do { _ = try await makeTransport().complete([.user("go")], tools: tools); XCTFail("expected failure") }
        catch { XCTAssertEqual(error as? ProviderFailure, .emptyReply) }
    }

    func testErrorsNeverContainTheKeyOrTheResponseBody() async {
        let echoed = "echoing Bearer \(fakeKey) in the error page"
        for (status, expected) in [(401, ProviderFailure.rejectedKey(status: 401)), (429, .rateLimited), (500, .serverError(status: 500))] {
            StubURLProtocol.handler = { _, _ in (status, Data(echoed.utf8)) }
            do {
                _ = try await makeTransport().complete([.user("go")], tools: tools)
                XCTFail("expected failure")
            } catch {
                XCTAssertEqual(error as? ProviderFailure, expected)
                for text in [String(describing: error), error.localizedDescription, "\(error)"] {
                    XCTAssertFalse(text.contains(fakeKey))
                    XCTAssertFalse(text.contains("error page"))
                }
            }
        }
    }

    func testMissingKeyUnsafeKeyAndBadConfigSendNothing() async {
        keys.keys[provider.keychainAccount ?? ""] = nil
        XCTAssertEqual(makeTransport().unavailableFailure, .missingKey)
        keys.keys[provider.keychainAccount ?? ""] = "bad\nkey"
        XCTAssertEqual(makeTransport().unavailableFailure, .keyNotHeaderSafe)
        do { _ = try await makeTransport().complete([.user("go")], tools: tools); XCTFail("expected failure") }
        catch { XCTAssertEqual(error as? ProviderFailure, .keyNotHeaderSafe) }
        provider.baseURL = nil
        XCTAssertEqual(makeTransport().unavailableFailure, .invalidBaseURL)
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testConversationHeaderIsSentOnlyWhenConfiguredAndStaysStable() async throws {
        let header = "X-Test-Conversation"
        StubURLProtocol.handler = { _, _ in (200, self.json(["choices": [["message": ["content": "hi"]]]])) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let transport = OpenAICompatibleTransport(provider: provider, keys: keys, session: URLSession(configuration: configuration),
                                                  requestTimeout: 7, conversationHeader: header, conversationID: "conv-9")
        _ = try await transport.complete([.user("go")], tools: [])
        _ = try await transport.complete([.user("go")], tools: [])
        XCTAssertEqual(StubURLProtocol.requests.map { $0.request.value(forHTTPHeaderField: header) }, ["conv-9", "conv-9"])

        StubURLProtocol.requests = []
        let fresh = OpenAICompatibleTransport(provider: provider, keys: keys, session: URLSession(configuration: configuration),
                                              requestTimeout: 7, conversationHeader: header)
        _ = try await fresh.complete([.user("go")], tools: [])
        let minted = try XCTUnwrap(StubURLProtocol.requests.first?.request.value(forHTTPHeaderField: header))
        XCTAssertNotEqual(minted, "conv-9", "no caller id = a new conversation")

        StubURLProtocol.requests = []
        _ = try await makeTransport().complete([.user("go")], tools: [])
        XCTAssertNil(StubURLProtocol.requests.first?.request.value(forHTTPHeaderField: header), "no header name configured = none sent")
    }

    func testAgentSettingsReadTheOptionalConversationHeader() throws {
        var agent: [String: Any] = [
            "systemPrompt": "be brief", "maxSteps": 5, "maxToolCalls": 9, "requestTimeoutSeconds": 20.0, "spokenMaxCharacters": 120,
            "toolMessages": ["budgetReached": "b", "unknownTool": "u", "errorPrefix": "E:"], "presets": [[String: Any]](),
        ]
        XCTAssertNil(try HomeAgentSettings(plistRoot: ["agent": agent], agentKey: "agent").conversationHeader,
                     "an older plist without the key still loads")
        agent["conversationHeader"] = "X-Test-Conversation"
        XCTAssertEqual(try HomeAgentSettings(plistRoot: ["agent": agent], agentKey: "agent").conversationHeader, "X-Test-Conversation")
    }

    func testProviderWithoutKeychainAccountSendsNoAuthorization() async throws {
        provider.keychainAccount = nil
        StubURLProtocol.handler = { _, _ in (200, self.json(["choices": [["message": ["content": "hi"]]]])) }
        _ = try await makeTransport().complete([.user("go")], tools: [])
        let seen = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertNil(seen.request.value(forHTTPHeaderField: "authorization"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: seen.body) as? [String: Any])
        XCTAssertNil(body["tools"])
        XCTAssertNil(body["max_completion_tokens"])
    }

    func testRunnerEndToEndOverTheWire() async throws {
        var step = 0
        StubURLProtocol.handler = { _, _ in
            step += 1
            if step == 1 {
                return (200, self.json(["choices": [["message": ["content": "", "tool_calls": [
                    ["id": "t1", "type": "function", "function": ["name": "lights", "arguments": "{}"]]]]]]]))
            }
            return (200, self.json(["choices": [["message": ["content": "All on."]]]]))
        }
        let tool = RecordingTool(name: "lights", outcome: .success("ok"))
        let reply = try await HomeAgentRunner(transport: makeTransport(), settings: Fixtures.settings(), tools: [tool]).run("lights on")
        XCTAssertEqual(reply.spokenText, "All on.")
        XCTAssertEqual(reply.toolCallsUsed, 1)
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }
}
