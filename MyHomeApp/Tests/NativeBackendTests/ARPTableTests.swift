import XCTest
@testable import NativeBackend

final class ARPTableTests: XCTestCase {
    /// macOS `arp -an` shape: no leading zeros in MACs, incomplete rows, a
    /// multicast row, and a row with a hyphenated MAC.
    private let canned = """
    ? (192.0.2.1) at 0:1a:2b:3c:4d:5e on en0 ifscope [ethernet]
    ? (192.0.2.10) at aa:bb:cc:0:11:22 on en0 ifscope [ethernet]
    ? (192.0.2.20) at (incomplete) on en0 ifscope [ethernet]
    ? (192.0.2.30) at AA-BB-CC-00-11-22 on en0 ifscope [ethernet]
    ? (224.0.0.251) at 1:0:5e:0:0:fb on en0 ifscope permanent [ethernet]
    not a row at all
    """

    func testParseNormalisesMACsAndDropsIncompleteRows() {
        let entries = ARPTable.parse(canned)
        XCTAssertEqual(entries, [
            ARPEntry(ip: "192.0.2.1", mac: "00:1a:2b:3c:4d:5e"),
            ARPEntry(ip: "192.0.2.10", mac: "aa:bb:cc:00:11:22"),
            ARPEntry(ip: "192.0.2.30", mac: "aa:bb:cc:00:11:22"),
            ARPEntry(ip: "224.0.0.251", mac: "01:00:5e:00:00:fb")
        ])
    }

    func testMACToIPMapKeepsTheFirstRow() {
        let map = ARPTable.addressByMAC(ARPTable.parse(canned))
        XCTAssertEqual(map["aa:bb:cc:00:11:22"], "192.0.2.10")
        XCTAssertEqual(map["00:1a:2b:3c:4d:5e"], "192.0.2.1")
        XCTAssertEqual(map.count, 3)
    }

    func testNormalizeMACAcceptsEveryStyleAndRejectsJunk() {
        XCTAssertEqual(ARPTable.normalizeMAC("AABBCCDDEEFF"), "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(ARPTable.normalizeMAC("aabb.ccdd.eeff"), "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(ARPTable.normalizeMAC(" a:b:c:d:e:f "), "0a:0b:0c:0d:0e:0f")
        XCTAssertNil(ARPTable.normalizeMAC("aa:bb:cc:dd:ee"))
        XCTAssertNil(ARPTable.normalizeMAC("aa:bb:cc:dd:ee:gg"))
        XCTAssertNil(ARPTable.normalizeMAC("100:1:2:3:4:5"))
        XCTAssertNil(ARPTable.normalizeMAC("aa::cc:dd:ee:ff"))
        XCTAssertNil(ARPTable.normalizeMAC(""))
    }

    func testResolveFollowsLanRecoverySemantics() {
        let table = ARPTable.parse(canned)
        let mac = "AA:BB:CC:00:11:22"
        // Listed at two addresses, one of them current: nothing to change.
        XCTAssertEqual(ARPTable.resolve(mac: mac, currentIP: "192.0.2.10", entries: table), .unchanged)
        // Listed at two addresses, neither current: ambiguous, change nothing.
        XCTAssertEqual(ARPTable.resolve(mac: mac, currentIP: "192.0.2.99", entries: table), .unchanged)
        // Exactly one other address: moved.
        XCTAssertEqual(ARPTable.resolve(mac: "0:1a:2b:3c:4d:5e", currentIP: "192.0.2.77", entries: table),
                       .moved("192.0.2.1"))
        // No address yet counts as "not current".
        XCTAssertEqual(ARPTable.resolve(mac: "0:1a:2b:3c:4d:5e", currentIP: nil, entries: table), .moved("192.0.2.1"))
        // Unknown MAC: a sweep may help. An unparsable MAC is unknown too.
        XCTAssertEqual(ARPTable.resolve(mac: "de:ad:be:ef:00:01", currentIP: "192.0.2.5", entries: table), .needsSweep)
        XCTAssertEqual(ARPTable.resolve(mac: "junk", currentIP: "192.0.2.5", entries: table), .needsSweep)
    }

    func testAddressesAreDeduplicatedInTableOrder() {
        let entries = [ARPEntry(ip: "192.0.2.3", mac: "aa:aa:aa:aa:aa:aa"),
                       ARPEntry(ip: "192.0.2.2", mac: "aa:aa:aa:aa:aa:aa"),
                       ARPEntry(ip: "192.0.2.3", mac: "aa:aa:aa:aa:aa:aa")]
        XCTAssertEqual(ARPTable.addresses(for: "AA:AA:AA:AA:AA:AA", in: entries), ["192.0.2.3", "192.0.2.2"])
    }
}

final class SubnetSweeperTests: XCTestCase {
    private let ifconfig = """
    en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
    \tinet 192.0.2.50 netmask 0xffffff00 broadcast 192.0.2.255
    en1: flags=8863<UP> mtu 1500
    \tinet 198.51.100.7 netmask 0xfffffc00 broadcast 198.51.103.255
    """

    func testParsesTheNetworkFromMacOSHexMasks() {
        XCTAssertEqual(IPv4Network.parse(ifconfig: ifconfig, holding: "192.0.2.50"),
                       IPv4Network(base: IPv4Network.address("192.0.2.0")!, prefix: 24))
        let wide = IPv4Network.parse(ifconfig: ifconfig, holding: "198.51.100.7")
        XCTAssertEqual(wide?.prefix, 22)
        XCTAssertEqual(wide.map { IPv4Network.text($0.base) }, "198.51.100.0")
        XCTAssertNil(IPv4Network.parse(ifconfig: ifconfig, holding: "203.0.113.1"))
    }

    func testParsesDottedAndCIDRStyles() {
        let dotted = "inet 192.0.2.9  netmask 255.255.255.128  broadcast 192.0.2.127"
        XCTAssertEqual(IPv4Network.parse(ifconfig: dotted, holding: "192.0.2.9")?.prefix, 25)
        XCTAssertEqual(IPv4Network.parse(ifconfig: "inet 192.0.2.9/26 brd 192.0.2.63", holding: "192.0.2.9")?.prefix, 26)
        XCTAssertNil(IPv4Network.parse(ifconfig: "inet 192.0.2.9 netmask 0xff00ff00", holding: "192.0.2.9"))
    }

    func testHostsExcludeNetworkAndBroadcast() {
        let network = IPv4Network(base: IPv4Network.address("192.0.2.0")!, prefix: 30)
        XCTAssertEqual(network.hosts.map(IPv4Network.text), ["192.0.2.1", "192.0.2.2"])
        XCTAssertEqual(IPv4Network(base: IPv4Network.address("192.0.2.0")!, prefix: 24).hosts.count, 254)
    }

    private func sweeper(maxHosts: Int, sent: SentLog) -> UDPSubnetSweeper {
        var config = Fixture.config().recovery
        config.sweepMaxHosts = maxHosts
        config.sweepIntervalSeconds = 0
        config.sweepSettleSeconds = 0
        return UDPSubnetSweeper(config: config, runner: NoRunner(), send: { host, port in sent.add(host, port) })
    }

    func testSweepProbesEveryHostExceptOwnAndNeverTheTuyaPorts() async {
        let sent = SentLog()
        let network = IPv4Network(base: IPv4Network.address("192.0.2.0")!, prefix: 29)
        let probed = await sweeper(maxHosts: 1024, sent: sent).sweep(network, own: "192.0.2.3")
        XCTAssertEqual(probed, 5)
        XCTAssertEqual(sent.hosts, ["192.0.2.1", "192.0.2.2", "192.0.2.4", "192.0.2.5", "192.0.2.6"])
        XCTAssertEqual(Set(sent.ports), [Fixture.config().recovery.sweepPort])
    }

    func testSweepRefusesASubnetLargerThanTheConfiguredMaximum() async {
        let sent = SentLog()
        let network = IPv4Network(base: IPv4Network.address("192.0.2.0")!, prefix: 24)
        let probed = await sweeper(maxHosts: 100, sent: sent).sweep(network, own: nil)
        XCTAssertEqual(probed, 0)
        XCTAssertTrue(sent.hosts.isEmpty)
    }
}

private struct NoRunner: CommandRunning {
    func run(_ command: [String], timeoutSeconds: Double) async -> String { "" }
}

private final class SentLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(String, Int)] = []

    func add(_ host: String, _ port: Int) {
        lock.lock(); entries.append((host, port)); lock.unlock()
    }

    var hosts: [String] { lock.lock(); defer { lock.unlock() }; return entries.map { $0.0 } }
    var ports: [Int] { lock.lock(); defer { lock.unlock() }; return entries.map { $0.1 } }
}
