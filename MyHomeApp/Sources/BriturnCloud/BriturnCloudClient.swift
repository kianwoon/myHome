import CryptoKit
import Foundation
import os
import Security

public enum BriturnCloudRegion: String, CaseIterable, Codable, Identifiable, Sendable {
    case us, eu, cn
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .us: return "United States"
        case .eu: return "Europe"
        case .cn: return "China"
        }
    }
}

public struct BriturnCloudAccount: Codable, Equatable {
    public let maskedEmail: String
    public let region: BriturnCloudRegion
    public let signedInAt: Date
}

struct BriturnCloudSession: Codable {
    let account: BriturnCloudAccount
    let token: String
    let apiURL: URL
}

public enum BriturnCloudError: LocalizedError {
    case invalidInput, invalidResponse, unauthorized, server(Int), storage, network, unsafeServer, unsupportedDevice, deviceOffline, commandUnconfirmed
    /// The host app supplied no usable config; carries the offending key name only.
    case notConfigured(String)

    /// Short, secret-free code for compact UIs.
    public var code: String {
        switch self {
        case .invalidInput: return "INVALID_INPUT"
        case .invalidResponse: return "INVALID_RESPONSE"
        case .unauthorized: return "UNAUTHORIZED"
        case .server(let value): return "SERVER_\(value)"
        case .storage: return "STORAGE"
        case .network: return "NETWORK"
        case .unsafeServer: return "UNSAFE_SERVER"
        case .unsupportedDevice: return "UNSUPPORTED_DEVICE"
        case .deviceOffline: return "DEVICE_OFFLINE"
        case .commandUnconfirmed: return "STATE_NOT_CONFIRMED"
        case .notConfigured(let key): return "CONFIG_INVALID_\(key)"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let key): return "Briturn is not configured (\(key))."
        case .commandUnconfirmed: return "The light did not confirm the requested change. Please try again."
        case .unsupportedDevice: return "This Briturn model does not support this cloud lighting control."
        case .deviceOffline: return "Briturn did not return a current device status. The light may be offline."
        case .invalidInput: return "Enter your Briturn email and password."
        case .invalidResponse: return "Briturn returned an unexpected response. Please try again."
        case .unauthorized: return "Your Briturn session has expired or was rejected. Sign in again in Settings → Cloud."
        case .server(let code): return "Briturn could not complete the request (code \(code)). Please try again."
        case .storage: return "The Briturn session could not be saved in Keychain. Please try again."
        case .network: return "Could not reach Briturn. Check your connection and try again."
        case .unsafeServer: return "Briturn returned an unsupported server address. The session was not saved."
        }
    }
}

protocol BriturnSessionStorage {
    func load() throws -> BriturnCloudSession?
    func save(_ session: BriturnCloudSession) throws
    func delete() throws
}

/// Used when no config was supplied: nothing is stored, nothing is signed in.
struct BriturnNoStorage: BriturnSessionStorage {
    func load() throws -> BriturnCloudSession? { nil }
    func save(_ session: BriturnCloudSession) throws { throw BriturnCloudError.notConfigured("keychainService") }
    func delete() throws {}
}

struct BriturnKeychainStorage: BriturnSessionStorage {
    let service: String

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "session"]
    }

    func load() throws -> BriturnCloudSession? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let session = try? JSONDecoder().decode(BriturnCloudSession.self, from: data) else {
            throw BriturnCloudError.storage
        }
        return session
    }

    func save(_ session: BriturnCloudSession) throws {
        let data = try JSONEncoder().encode(session)
        let status = SecItemUpdate(query as CFDictionary,
                                  [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw BriturnCloudError.storage
            }
        } else if status != errSecSuccess {
            throw BriturnCloudError.storage
        }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw BriturnCloudError.storage
        }
    }
}

protocol BriturnHTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

private final class BriturnRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // Login bodies must never be forwarded to a redirect destination.
        completionHandler(nil)
    }
}

private struct BriturnURLTransport: BriturnHTTPTransport {
    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        session = URLSession(configuration: config, delegate: BriturnRedirectPolicy(), delegateQueue: nil)
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw BriturnCloudError.invalidResponse }
        return (data, http)
    }
}

/// Briturn's Flutter email protocol. Passwords never enter persisted state.
/// `appSecure` (in config) is an app-wide protocol constant recovered from the
/// distributed Android app, not an account credential.
public actor BriturnCloudClient {
    private let transport: any BriturnHTTPTransport
    private let storage: any BriturnSessionStorage
    private let config: BriturnCloudConfig?
    private let now: () -> Date
    private var operationInProgress = false
    private var sessionWaiters: [CheckedContinuation<Void, Never>] = []
    private var serverClockOffset = 0
    private var lastClockSync: Date?
    /// The clock sync in flight, if any.
    private var clockSync: Task<Void, Error>?

    /// A nil config makes the client inert: no saved account, no devices, sign-in throws `notConfigured`.
    public init(config: BriturnCloudConfig?) {
        transport = BriturnURLTransport()
        storage = config.map { BriturnKeychainStorage(service: $0.keychainService) } ?? BriturnNoStorage()
        self.config = config
        now = Date.init
    }

    init(transport: any BriturnHTTPTransport, storage: any BriturnSessionStorage,
         config: BriturnCloudConfig?, now: @escaping () -> Date = Date.init) {
        self.transport = transport
        self.storage = storage
        self.config = config
        self.now = now
    }

    private func requireConfig() throws -> BriturnCloudConfig {
        guard let config else { throw BriturnCloudError.notConfigured("config") }
        return config
    }

    public func savedAccount() throws -> BriturnCloudAccount? {
        try storage.load()?.account
    }

    public func signOut() async throws {
        await acquireSessionOperation()
        defer { releaseSessionOperation() }
        try storage.delete()
    }

    public func signIn(email: String, password: String, region: BriturnCloudRegion) async throws -> BriturnCloudAccount {
        let config = try requireConfig()
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              !email.contains(where: { $0.isWhitespace }), !password.isEmpty else {
            throw BriturnCloudError.invalidInput
        }
        guard !operationInProgress else { throw BriturnCloudError.invalidResponse }
        operationInProgress = true
        defer { releaseSessionOperation() }
        do {
            // Ask the same configuration endpoint as the official app to align request time.
            let clock = try await post(path: "/app/sys/config", body: [:], region: region, timestamp: Int(now().timeIntervalSince1970))
            guard let configData = clock["data"] as? [String: Any],
                  let serverTime = configData["time"] as? NSNumber,
                  CFGetTypeID(serverTime) != CFBooleanGetTypeID(), serverTime.doubleValue > 0 else {
                throw BriturnCloudError.invalidResponse
            }
            let offset = Int(now().timeIntervalSince1970) - serverTime.intValue
            serverClockOffset = offset
            lastClockSync = now()
            let response = try await post(path: "/app/user/login",
                                          body: ["codeType": "EMAIL", "username": email,
                                                 "password": Self.md5(password).uppercased()],
                                          region: region, timestamp: Int(now().timeIntervalSince1970) - offset)
            guard let token = response["token"] as? String, !token.isEmpty,
                  let data = response["data"] as? [String: Any] else {
                throw BriturnCloudError.invalidResponse
            }
            let apiURL: URL
            if let raw = data["webApi"] as? String, !raw.isEmpty {
                guard let url = URL(string: raw), Self.isAllowedServer(url, config: config) else {
                    throw BriturnCloudError.unsafeServer
                }
                apiURL = url
            } else {
                var fallback = URLComponents()
                fallback.scheme = Self.secureScheme
                fallback.host = config.host(for: region)
                guard let url = fallback.url else { throw BriturnCloudError.unsafeServer }
                apiURL = url
            }
            let accountRegion = config.region(forHost: apiURL.host) ?? region
            let masked = "\(parts[0].prefix(1))…@\(parts[1])"
            let account = BriturnCloudAccount(maskedEmail: masked, region: accountRegion, signedInAt: now())
            try Task.checkCancellation()
            try storage.save(BriturnCloudSession(account: account, token: token, apiURL: apiURL))
            return account
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as BriturnCloudError {
            throw error
        } catch {
            // Never surface a server body, URL, request, password digest or token in errors.
            throw BriturnCloudError.network
        }
    }

    func acquireSessionOperation() async {
        if operationInProgress {
            await withCheckedContinuation { sessionWaiters.append($0) }
        } else { operationInProgress = true }
    }

    func releaseSessionOperation() {
        if sessionWaiters.isEmpty { operationInProgress = false }
        else { sessionWaiters.removeFirst().resume() }
    }

    /// `endsSession`: a refusal deletes the stored session. False for a request with others beside it: one
    /// of them may just have been given a new token, so its refusal has to be checked on its own first.
    func authenticatedPost(path: String, body: [String: Any], endsSession: Bool = true) async throws -> [String: Any] {
        try Task.checkCancellation()
        guard let saved = try storage.load() else { throw BriturnCloudError.unauthorized }
        let config = try requireConfig()
        guard Self.isAllowedServer(saved.apiURL, config: config),
              let region = config.region(forHost: saved.apiURL.host) else {
            throw BriturnCloudError.unsafeServer
        }
        do {
            try await syncClock(region: region)
            let response = try await post(path: path, body: body, region: region,
                                           timestamp: Int(now().timeIntervalSince1970) - serverClockOffset,
                                           token: saved.token)
            if let token = response["token"] as? String, !token.isEmpty, token != saved.token {
                try storage.save(BriturnCloudSession(account: saved.account, token: token, apiURL: saved.apiURL))
            }
            return response
        } catch BriturnCloudError.unauthorized {
            if endsSession { try storage.delete() }
            throw BriturnCloudError.unauthorized
        } catch let error as BriturnCloudError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw BriturnCloudError.network }
    }

    /// Aligns request time with the server's when that is due; requests sent together share one sync.
    private func syncClock(region: BriturnCloudRegion) async throws {
        if let lastClockSync, now().timeIntervalSince(lastClockSync) <= 300 { return }
        if let clockSync { return try await clockSync.value }
        let sync = Task {
            let clock = try await post(path: "/app/sys/config", body: [:], region: region,
                                       timestamp: Int(now().timeIntervalSince1970))
            guard let data = clock["data"] as? [String: Any], let time = data["time"] as? NSNumber,
                  CFGetTypeID(time) != CFBooleanGetTypeID(), time.doubleValue > 0 else {
                throw BriturnCloudError.invalidResponse
            }
            serverClockOffset = Int(now().timeIntervalSince1970) - time.intValue
            lastClockSync = now()
        }
        clockSync = sync
        defer { clockSync = nil }
        try await sync.value
    }

    public func syncDevices() async throws -> [BriturnCloudDevice] {
        await acquireSessionOperation()
        defer { releaseSessionOperation() }
        guard try storage.load() != nil else { return [] }
        let response = try await authenticatedPost(path: "/app/home/list", body: [:])
        guard let homes = response["data"] as? [[String: Any]] else { throw BriturnCloudError.invalidResponse }
        var devices: [String: BriturnCloudDevice] = [:]
        for home in homes {
            guard let homeID = BriturnCloudDevice.integer(home["homeId"]) else { throw BriturnCloudError.invalidResponse }
            let response = try await authenticatedPost(path: "/app/device/list", body: ["homeId": homeID])
            guard let items = response["data"] as? [[String: Any]] else { throw BriturnCloudError.invalidResponse }
            for item in items {
                let device = try BriturnCloudDevice(json: item, homeID: homeID)
                devices[device.canonicalID] = device
            }
            // Group names/membership are best-effort: any failure leaves lights ungrouped, never fails the sync.
            let groups = await fetchGroups(homeID: homeID)
            for (key, device) in devices where device.homeID == homeID {
                devices[key]?.groupName = groups[device.deviceID]?.name
                devices[key]?.groupID = groups[device.deviceID]?.id
            }
        }
        return devices.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Read-only: deviceId -> its named cloud group (id + name) for one home. Never throws; empty on
    /// any failure. Caller must already hold the session operation.
    func fetchGroups(homeID: Int) async -> [Int: BriturnCloudGroup] {
        guard let groups = try? await loadGroups(homeID: homeID) else { return [:] }
        return Self.resolveGroups(groups)
    }

    /// Both list calls, unlocked (the caller holds the session operation). Throws on a failed call.
    func loadGroups(homeID: Int) async throws -> [BriturnCloudGroup] {
        let body: [String: Any] = ["homeId": homeID]
        let groupList = try await authenticatedPost(path: BriturnGroupEndpoint.list, body: body)
        let relation = try await authenticatedPost(path: BriturnGroupEndpoint.relation, body: body)
        return Self.parseGroups(groupList: groupList, relation: relation)
    }

    /// deviceId -> group name; kept for callers that need only the name.
    static func resolveGroupNames(groupList: [String: Any], relation: [String: Any]) -> [Int: String] {
        resolveGroups(parseGroups(groupList: groupList, relation: relation)).mapValues(\.name)
    }

    /// Read-only discovery of where group/room membership lives. Only list/get style
    /// endpoints are called; each is independent and a failure is recorded, never thrown.
    public func probeGroups() async throws -> [String: Any] {
        await acquireSessionOperation()
        defer { releaseSessionOperation() }
        guard try storage.load() != nil else { return [:] }
        let homes = try await authenticatedPost(path: "/app/home/list", body: [:])
        guard let list = homes["data"] as? [[String: Any]],
              let homeID = list.lazy.compactMap({ BriturnCloudDevice.integer($0["homeId"]) }).first else {
            throw BriturnCloudError.invalidResponse
        }
        var result: [String: Any] = [:]
        func record(_ path: String, _ body: [String: Any]) async -> [String: Any]? {
            do {
                let response = try await authenticatedPost(path: path, body: body)
                result[path] = response
                return response
            } catch is CancellationError {
                return nil
            } catch {
                var failure: [String: Any] = ["error": (error as? BriturnCloudError)?.errorDescription ?? "request failed"]
                if case BriturnCloudError.server(let code)? = error as? BriturnCloudError { failure["code"] = code }
                result[path] = failure
                return nil
            }
        }
        let homeBody: [String: Any] = ["homeId": homeID]
        let groups = await record("/app/device/group/list", homeBody)
        _ = await record("/app/home/get", homeBody)
        if let device = await record("/app/device/list", homeBody) {
            result["/app/device/list (membership)"] = Self.membershipSummary(device["data"] as? [[String: Any]] ?? [])
        }
        if let all = await record("/app/device/list/all", homeBody) {
            result["/app/device/list/all (membership)"] = Self.membershipSummary(all["data"] as? [[String: Any]] ?? [])
        }
        if let groupID = (groups?["data"] as? [[String: Any]])?.lazy.compactMap({ $0["groupId"] }).first {
            _ = await record("/app/device/group/list (with groupId)", ["homeId": homeID, "groupId": groupID])
        }
        for path in Self.probeExtraPaths { _ = await record(path, homeBody) }
        return result
    }

    /// Other list/get endpoints seen in the Android app that could carry membership.
    static let probeExtraPaths = ["/app/device/relation/list", "/app/device/friendGroup/list", "/app/location/list"]

    /// Key names worth keeping per device when hunting for group/room membership.
    nonisolated(unsafe) private static let membershipKey = try! NSRegularExpression(
        pattern: "group|room|mesh|place|home|relation", options: .caseInsensitive)
    private static let probeIdentityKeys = ["deviceId", "macAddress", "mac"]

    /// Union of top-level and entityData keys over every entry, plus per-device values of
    /// membership-looking keys. Device id/mac are reduced to their last 4 characters.
    static func membershipSummary(_ items: [[String: Any]]) -> [String: Any] {
        func relevant(_ key: String) -> Bool {
            membershipKey.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) != nil
        }
        func tail(_ value: Any?) -> String { "…" + String(describing: value ?? "").suffix(4) }
        var topKeys = Set<String>(), dataKeys = Set<String>()
        var perDevice: [[String: Any]] = []
        for item in items {
            topKeys.formUnion(item.keys)
            let data = item["entityData"] as? [String: Any] ?? [:]
            dataKeys.formUnion(data.keys)
            var row: [String: Any] = ["device": tail(item["deviceId"] ?? item["macAddress"])]
            for (key, value) in item where relevant(key) && !probeIdentityKeys.contains(key) { row[key] = value }
            for (key, value) in data where relevant(key) { row["entityData." + key] = value }
            if row.count > 1 { perDevice.append(row) }
        }
        return ["count": items.count, "topLevelKeys": topKeys.sorted(), "entityDataKeys": dataKeys.sorted(),
                "membershipValues": perDevice]
    }

    /// The lights of one answered request and the states it gave; a light without one did not answer.
    public typealias StateBatch = @Sendable ([BriturnCloudDevice], [String: BriturnState]) async -> Void

    /// `onBatch` gets each request's answer as it arrives, also when another request fails (which is
    /// then thrown, after the rest have finished).
    public func queryStates(devices: [BriturnCloudDevice], onBatch: StateBatch? = nil) async throws -> [String: BriturnState] {
        await acquireSessionOperation()
        defer { releaseSessionOperation() }
        let read = await readUnlocked(devices: devices, onBatch: onBatch)
        if let failure = read.failure { throw failure }
        return read.states
    }

    /// The states of the lights whose request was answered. Throws only when none was, or when the
    /// session was rejected or the caller cancelled.
    public func answeredStates(devices: [BriturnCloudDevice]) async throws -> [String: BriturnState] {
        await acquireSessionOperation()
        defer { releaseSessionOperation() }
        return try await answeredUnlocked(devices: devices)
    }

    private func answeredUnlocked(devices: [BriturnCloudDevice],
                                  onBatch: StateBatch? = nil) async throws -> [String: BriturnState] {
        let read = await readUnlocked(devices: devices, onBatch: onBatch)
        if let failure = read.failure, read.states.isEmpty || Self.endsWork(failure) { throw failure }
        return read.states
    }

    /// A struct, not a tuple: a task group whose children return a tuple holding a `Result` loses every
    /// answer and can crash in an optimised build (Swift 6.4, reproduced on its own 2026-12-25).
    private struct BatchAnswer: Sendable {
        let batch: [BriturnCloudDevice]
        let result: Result<[String: BriturnState], Error>
    }

    /// A rejected session or a cancelled caller: what was read no longer matters.
    private static func endsWork(_ error: Error) -> Bool {
        if case BriturnCloudError.unauthorized = error { return true }
        return error is CancellationError
    }

    /// The cloud asks the lights of one request in turn, about 0.3 s each (live 2026-12-25: 26 lights
    /// took 7-11 s in one request, 1 s for most and 3.5 s for all in requests of 3 sent together).
    private func readUnlocked(devices: [BriturnCloudDevice],
                              onBatch: StateBatch? = nil) async -> (states: [String: BriturnState], failure: Error?) {
        // A Bluetooth-only light has no cloud state to read.
        let supported = devices.filter { $0.supportsLighting && !$0.isBluetoothOnly }
        // Bound cloud requests; never send a whole large installation in one call.
        let size = config?.stateRead?.lightsPerRequest ?? 32
        let batches = Dictionary(grouping: supported, by: \.entityType).values.flatMap { group in
            stride(from: 0, to: group.count, by: size).map { Array(group[$0..<min($0 + size, group.count)]) }
        }
        let started = Date()
        var states: [String: BriturnState] = [:]
        var failure: Error?
        var refused: [BriturnCloudDevice]?
        await withTaskGroup(of: BatchAnswer.self) { group in
            let limit = config?.stateRead?.parallelRequests ?? 1
            var next = 0
            var running = 0
            while true {
                while refused == nil, running < limit, next < batches.count {
                    let batch = batches[next]
                    next += 1
                    running += 1
                    group.addTask {
                        do {
                            return BatchAnswer(batch: batch, result: .success(try await self.queryBatch(batch, endsSession: false)))
                        } catch { return BatchAnswer(batch: batch, result: .failure(error)) }
                    }
                }
                guard let answer = await group.next() else { break }
                running -= 1
                switch answer.result {
                case .success(let answered):
                    states.merge(answered) { _, new in new }
                    await onBatch?(answer.batch, answered)
                case .failure(let error):
                    if case BriturnCloudError.unauthorized = error {
                        refused = answer.batch
                        failure = failure ?? BriturnCloudError.network   // for the lights left unread
                    } else {
                        failure = failure ?? error
                    }
                }
            }
        }
        if let refused {
            // Asked again on its own, with the newest token: only this answer decides about the session.
            do {
                let answered = try await queryBatch(refused, endsSession: true)
                states.merge(answered) { _, new in new }
                await onBatch?(refused, answered)
            } catch { failure = error }
        }
        Self.shapeLog.info("read timing: \(Int(Date().timeIntervalSince(started) * 1000), privacy: .public) ms, lights \(supported.count, privacy: .public), answered \(states.count, privacy: .public), requests \(batches.count, privacy: .public)")
        return (states, failure)
    }

    private func queryBatch(_ batch: [BriturnCloudDevice], endsSession: Bool) async throws -> [String: BriturnState] {
        let response = try await authenticatedPost(path: "/app/command/custom", body: [
            "entityType": batch[0].entityType, "type": "device.quest",
            "body": batch.map { ["id": $0.deviceID, "value": "818A8B96"] as [String: Any] }], endsSession: endsSession)
        guard let items = response["data"] as? [[String: Any]] else { throw BriturnCloudError.invalidResponse }
        var states: [String: BriturnState] = [:]
        for item in items {
            guard let id = BriturnCloudDevice.integer(item["id"]),
                  let device = batch.first(where: { $0.deviceID == id }),
                  let hex = item["state"] as? String,
                  let state = BriturnCloudPackets.parseState(hex) else { continue }
            states[device.canonicalID] = state
        }
        return states
    }

    /// `onlyIfOn` sends to the lights the pre-read shows on. A light it shows off gets nothing and is
    /// returned with that reading; one that cannot take the change is left out, not a failure of the rest.
    /// `onSettled` gets the lights that are finished as they are known: first those found off, then each
    /// answer of the read after the send. A light that never answers is in none of them.
    public func control(devices: [BriturnCloudDevice], on: Bool? = nil,
                        color: (red: Int, green: Int, blue: Int)? = nil,
                        brightness: Int? = nil, white: Bool = false, cct: Int? = nil,
                        knownStates: [String: BriturnState] = [:],
                        onlyIfOn: Bool = false,
                        onSettled: (@Sendable (Set<String>) async -> Void)? = nil) async throws -> [String: BriturnState] {
        guard !devices.isEmpty else { return [:] }
        guard onlyIfOn ? devices.contains(where: \.supportsLighting) : devices.allSatisfy(\.supportsLighting) else {
            throw BriturnCloudError.unsupportedDevice
        }
        // The cloud cannot reach a Bluetooth-only light: out of Bluetooth range it is offline.
        let devices = devices.filter { $0.supportsLighting && !$0.isBluetoothOnly }
        guard !devices.isEmpty else { throw BriturnCloudError.deviceOffline }
        let started = Date()
        await acquireSessionOperation()
        defer { releaseSessionOperation() }
        let locked = Date()
        var queried = locked, sent = locked
        defer {
            let ms = { (from: Date, to: Date) in Int(to.timeIntervalSince(from) * 1000) }
            Self.shapeLog.info("control timing: lock \(ms(started, locked), privacy: .public) ms, query-before \(ms(locked, queried), privacy: .public) ms, send \(ms(queried, sent), privacy: .public) ms, total \(ms(started, Date()), privacy: .public) ms, devices \(devices.count, privacy: .public)")
        }
        // Determine firmware and current white balance from the device, never guess. A plain on/off
        // packet does not depend on the current state, so a state already read for every light
        // (firmware does not change between taps) lets it go out without the ~1 s pre-read.
        let powerOnly = on != nil && color == nil && brightness == nil && !white && cct == nil && !onlyIfOn
        let cached = devices.compactMap { device in knownStates[device.canonicalID].map { (device.canonicalID, $0) } }
        let before = powerOnly && cached.count == devices.count
            ? Dictionary(cached, uniquingKeysWith: { first, _ in first })
            : try await answeredUnlocked(devices: devices)
        queried = Date()
        var reachable = devices.filter { before[$0.canonicalID] != nil }
        guard !reachable.isEmpty else { throw BriturnCloudError.deviceOffline }
        let skipped = onlyIfOn ? before.filter { !$0.value.on } : [:]
        reachable.removeAll { skipped[$0.canonicalID] != nil }
        if !skipped.isEmpty { await onSettled?(Set(skipped.keys)) }
        guard !reachable.isEmpty else { return skipped }
        var packets: [String: [[UInt8]]] = [:]
        for device in reachable {
            do {
                packets[device.canonicalID] = try BriturnCloudPackets.commands(
                    state: before[device.canonicalID]!, functions: device.functions,
                    on: on, color: color, brightness: brightness, white: white, cct: cct)
            } catch {
                guard onlyIfOn else { throw error }
            }
        }
        reachable.removeAll { packets[$0.canonicalID] == nil }
        guard !reachable.isEmpty else { throw BriturnCloudError.unsupportedDevice }
        let stageCount = packets.values.map(\.count).max() ?? 0
        for stage in 0..<stageCount {
            for group in Dictionary(grouping: reachable, by: \.entityType).values {
                let stageDevices = group.filter { (packets[$0.canonicalID]?.count ?? 0) > stage }
                for start in stride(from: 0, to: stageDevices.count, by: 32) {
                    let chunk = Array(stageDevices[start..<min(start + 32, stageDevices.count)])
                    _ = try await authenticatedPost(path: "/app/command/custom", body: [
                        "entityType": chunk[0].entityType, "type": "device.hex",
                        "body": chunk.map { ["id": $0.deviceID, "value": BriturnCloudPackets.hex(packets[$0.canonicalID]![stage])] as [String: Any] }])
                }
            }
        }
        sent = Date()
        // An accepted command is not proof of state. Re-query rather than optimistic success.
        let after: [String: BriturnState]
        // The command already went out: a failed or empty read-back means "not confirmed yet", not offline
        // (live 2026-12-14: an online light's read-back came back empty 0.7 s after the send).
        do {
            after = try await answeredUnlocked(devices: reachable) { _, states in
                await onSettled?(Set(states.filter { on == nil || $0.value.on == on }.keys))
            }
        } catch {
            throw Self.endsWork(error) ? error : BriturnCloudError.commandUnconfirmed
        }
        guard !after.isEmpty else { throw BriturnCloudError.commandUnconfirmed }
        let confirmed = after.filter { on == nil || $0.value.on == on }
        guard !confirmed.isEmpty else { throw BriturnCloudError.commandUnconfirmed }
        return confirmed.merging(skipped) { sent, _ in sent }
    }

    static let secureScheme = "https"

    static func isAllowedServer(_ url: URL, config: BriturnCloudConfig) -> Bool {
        url.scheme == secureScheme && config.region(forHost: url.host) != nil
            && url.user == nil && url.password == nil && url.port == nil
            && (url.path.isEmpty || url.path == "/") && url.query == nil && url.fragment == nil
    }

    static func md5(_ value: String) -> String {
        Insecure.MD5.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func signature(parameters: [String: String], appSecure: String) -> String {
        let order = ["appBVer", "appKey", "appVer", "lang", "os", "osSystem", "platform",
                     "sdkVersion", "time", "timeZoneId", "v"]
        return md5(order.map { parameters[$0] ?? "" }.joined() + "appSecure=" + appSecure)
    }

    func post(path: String, body: [String: Any], region: BriturnCloudRegion,
                      timestamp: Int, token: String? = nil) async throws -> [String: Any] {
        // Compatibility metadata from the Android app whose protocol was inspected (from config).
        let config = try requireConfig()
        var parameters = ["appBVer": config.appBuild, "appKey": config.appKey, "appVer": config.appVersion,
                          "lang": Locale.preferredLanguages.first ?? "en-US", "os": config.osName,
                          "osSystem": config.osVersion, "platform": config.platform, "sdkVersion": config.sdkVersion,
                          "time": String(timestamp), "timeZoneId": TimeZone.current.identifier, "v": config.apiVersion]
        parameters["sign"] = Self.signature(parameters: parameters, appSecure: config.appSecure)
        var components = URLComponents()
        components.scheme = Self.secureScheme
        components.host = config.host(for: region)
        components.path = path
        components.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw BriturnCloudError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(parameters["lang"], forHTTPHeaderField: "accept-language")
        if let token { request.setValue(token, forHTTPHeaderField: "token") }
        let (data, response) = try await transport.send(request)
        guard response.statusCode != 401 && response.statusCode != 403 else { throw BriturnCloudError.unauthorized }
        guard response.statusCode == 200, data.count <= 1_048_576,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = object["code"] as? NSNumber,
              CFGetTypeID(code) != CFBooleanGetTypeID(),
              code.doubleValue == Double(code.intValue) else {
            Self.logUnexpected(path: path, status: response.statusCode, data: data)
            throw BriturnCloudError.invalidResponse
        }
        guard code.intValue == 0 else { throw BriturnCloudError.server(code.intValue) }
        return object
    }

    /// How much of a server error's text the log keeps (the reply was ~560 bytes).
    private static let errorTextLimit = 600
    /// HTTP statuses from here up carry the server's own error text (live: 400 and 500 on wifi/add).
    private static let errorStatusFloor = 400
    private static let shapeLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? String(describing: BriturnCloudClient.self),
                                         category: "briturncloud")

    /// The shape of a reply that did not parse: HTTP status, size, top-level key names and the type
    /// of `code`/`msg`/`data`. Never a value: a body can carry tokens or account data.
    private static func logUnexpected(path: String, status: Int, data: Data) {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let keys = object.map { $0.keys.sorted().joined(separator: ",") } ?? "not a JSON object"
        let types = ["code", "msg", "data"].map { key in
            "\(key)=\(object?[key].map { String(describing: type(of: $0)) } ?? "absent")"
        }.joined(separator: " ")
        shapeLog.info("unexpected reply \(path, privacy: .public): HTTP \(status, privacy: .public), \(data.count, privacy: .public) bytes, keys [\(keys, privacy: .public)] \(types, privacy: .public)")
        // A server error's own text (code + msg) names what it rejected; the msg is the server's
        // error string, not account data, and is cut short.
        if status >= errorStatusFloor, let code = object?["code"] as? NSNumber, let msg = object?["msg"] as? String {
            shapeLog.info("server error \(path, privacy: .public): code \(code.intValue, privacy: .public) msg \(String(msg.prefix(errorTextLimit)), privacy: .public)")
        }
    }
}
