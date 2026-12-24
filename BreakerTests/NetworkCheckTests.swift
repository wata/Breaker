import Foundation
import Testing
@testable import Breaker

struct NetworkCheckTests {
    typealias Finding = NetworkCheck.Finding

    // MARK: - 表の各行

    @Test func healthyNetworkIsOK() {
        #expect(NetworkCheck.finding(in: Self.health()) == nil)
        #expect(NetworkCheck.status(of: Self.health()) == .ok)
    }

    @Test func unsatisfiedPathIsOffline() {
        #expect(NetworkCheck.finding(in: Self.health(pathStatus: .unsatisfied)) == .offline)
    }

    /// VPN のオンデマンドなどは使えばつながるので、オフラインにしない
    @Test func pathRequiringConnectionIsNotOffline() {
        #expect(NetworkCheck.finding(in: Self.health(pathStatus: .requiresConnection)) == nil)
    }

    @Test func silentRouterWithoutInternetIsRouterNotResponding() {
        let health = Self.health(routerPing: Self.ping(received: 0), internetPing: Self.ping(received: 0), internetAccess: .unreachable(reason: "Timed out"))
        #expect(NetworkCheck.finding(in: health) == .routerNotResponding(routerAddress: "192.168.1.1"))
        #expect(NetworkCheck.status(of: health).note == "192.168.1.1")
    }

    /// ルーターのアドレスが無い経路（IPv6 だけ・VPN だけ）は確かめる先が無いので、ルーターのせいにしない
    @Test func missingRouterWithoutInternetIsInternetUnreachable() {
        let health = Self.health(routerAddress: nil, routerPing: nil, internetPing: Self.ping(received: 0), internetAccess: .unreachable(reason: "Timed out"))
        #expect(NetworkCheck.finding(in: health) == .internetUnreachable)
    }

    /// 外部への ICMP を落とすネットワークでも、到達できていればロスとして要確認にしない
    @Test func blockedExternalPingIsIgnoredWhenReachable() {
        let health = Self.health(internetPing: Self.ping(received: 0), internetAccess: .reachable)
        #expect(NetworkCheck.finding(in: health) == nil)
    }

    @Test func respondingRouterWithoutInternetIsInternetUnreachable() {
        let health = Self.health(internetPing: Self.ping(received: 0), internetAccess: .unreachable(reason: "Timed out"))
        #expect(NetworkCheck.finding(in: health) == .internetUnreachable)
    }

    @Test func failedLookupWhileInternetAnswersIsDNSNotResponding() {
        #expect(NetworkCheck.finding(in: Self.health(dnsLookup: .failed(reason: "Timed out"))) == .dnsNotResponding)
    }

    /// 外部 ping も返らないなら DNS のせいとは言えない
    @Test func failedLookupWithoutPingRepliesIsNotDNSNotResponding() {
        let health = Self.health(internetPing: Self.ping(received: 0, lossRate: 1, average: nil), dnsLookup: .failed(reason: "Timed out"))
        #expect(NetworkCheck.finding(in: health) != .dnsNotResponding)
    }

    @Test func captivePortalNeedsSignIn() {
        #expect(NetworkCheck.finding(in: Self.health(internetAccess: .captivePortal)) == .captivePortal)
    }

    /// 10% ちょうどからロスとし、100ms ちょうどはまだ遅延にしない
    @Test func lossAndLatencyThresholds() {
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(lossRate: 0.09))) == nil)
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(lossRate: 0.1))) == .packetLoss)
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(average: 100))) == nil)
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(average: 100.1))) == .highLatency)
    }

    @Test func lossTakesPriorityOverLatency() {
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(lossRate: 0.5, average: 300))) == .packetLoss)
    }

    /// RSSI は -70 未満、SNR は 20 未満で弱いとする
    @Test func weakWiFiThresholds() {
        #expect(NetworkCheck.finding(in: Self.health(wifi: Self.wifi(rssi: -70, noise: -95))) == nil)
        #expect(NetworkCheck.finding(in: Self.health(wifi: Self.wifi(rssi: -71, noise: -95))) == .weakWiFiSignal)
        #expect(NetworkCheck.finding(in: Self.health(wifi: Self.wifi(rssi: -60, noise: -80))) == nil)
        #expect(NetworkCheck.finding(in: Self.health(wifi: Self.wifi(rssi: -60, noise: -79))) == .weakWiFiSignal)
    }

    @Test func failedSpeedTestKeepsReasonAsNote() {
        let health = Self.health(lastSpeedTest: SpeedTestRecord(date: Date(timeIntervalSince1970: 0), outcome: .failed(reason: "Timed out")))
        #expect(NetworkCheck.finding(in: health) == .speedTestFailed(reason: "Timed out"))
        #expect(NetworkCheck.status(of: health).note == "Timed out")
        #expect(!NetworkCheck.status(of: health).isFailed)
    }

    /// 速度の値そのものは判定しない（遅くても正常）
    @Test func slowSpeedTestIsOK() {
        let speed = SpeedTestRecord.Speed(downloadBitsPerSecond: 1_000, uploadBitsPerSecond: 1_000, responsiveness: 1_000, baseRoundTripMilliseconds: 500)
        #expect(NetworkCheck.finding(in: Self.health(lastSpeedTest: SpeedTestRecord(date: Date(timeIntervalSince1970: 0), outcome: .succeeded(speed)))) == nil)
    }

    /// 計測中の応答性が 300 RPM 未満なら、使っている最中に遅延が膨らむ（Bufferbloat）。応答性の無い計測は判定しない
    @Test func lowResponsivenessThreshold() {
        let record = { (responsiveness: Double?) in
            SpeedTestRecord(
                date: Date(timeIntervalSince1970: 0),
                outcome: .succeeded(SpeedTestRecord.Speed(downloadBitsPerSecond: 3e8, uploadBitsPerSecond: 3e8, responsiveness: responsiveness, baseRoundTripMilliseconds: 14))
            )
        }
        #expect(NetworkCheck.finding(in: Self.health(lastSpeedTest: record(300))) == nil)
        #expect(NetworkCheck.finding(in: Self.health(lastSpeedTest: record(299))) == .lowResponsiveness(isOnTwoPointFourGigahertz: false))
        #expect(NetworkCheck.finding(in: Self.health(lastSpeedTest: record(nil))) == nil)
    }

    /// 5 GHz への切り替えは、2.4 GHz の Wi-Fi で通信しているときだけ勧める。有線なら Wi-Fi が 2.4 GHz につながっていても関係ない
    @Test func lowResponsivenessSuggestsFiveGigahertz() {
        let speed = SpeedTestRecord.Speed(downloadBitsPerSecond: 3e7, uploadBitsPerSecond: 5e7, responsiveness: 180, baseRoundTripMilliseconds: 14)
        let record = SpeedTestRecord(date: Date(timeIntervalSince1970: 0), outcome: .succeeded(speed))
        let status = { (interface: NetworkHealth.Interface, band: NetworkHealth.WiFiInfo.Band) in
            NetworkCheck.status(of: Self.health(interface: interface, wifi: Self.wifi(rssi: -40, noise: -93, band: band), lastSpeedTest: record))
        }
        #expect(status(.wifi, .twoPointFourGigahertz).note != nil)
        #expect(status(.wifi, .fiveGigahertz).note == nil)
        #expect(status(.wiredEthernet, .twoPointFourGigahertz).note == nil)
        #expect(status(.wiredEthernet, .twoPointFourGigahertz).isAbnormal)
    }

    /**
     IPv6 はロス無く速いのに IPv4 だけ遅いときは、遅延が大きいより先に IPv4 の経路を指す（KDDI 系で IPv4 が 150 ms、IPv6 が 14 ms だった実例）。
     IPv6 の無い回線（受信0）や、IPv6 も同じくらい遅いときは比べない
     */
    @Test func slowIPv4Route() {
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(average: 150), internetIPv6Ping: Self.ping(average: 14))) == .slowIPv4Route)
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(average: 60), internetIPv6Ping: Self.ping(average: 14))) == .slowIPv4Route)
        // 50 ms 未満・2倍未満・差が 30 ms 未満はどれも IPv4 だけの問題とはしない
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(average: 49), internetIPv6Ping: Self.ping(average: 10))) == nil)
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(average: 90), internetIPv6Ping: Self.ping(average: 50))) == nil)
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(average: 55), internetIPv6Ping: Self.ping(average: 27))) == nil)
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(average: 150), internetIPv6Ping: Self.ping(received: 0, lossRate: 1, average: nil))) == .highLatency)
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(average: 150), internetIPv6Ping: Self.ping(average: 120))) == .highLatency)
    }

    /// IPv4 だけ遅いのは揺れやすいので、2回続けたときだけ要確認にする。1回目はほかの問題があればそちらを出す
    @Test func slowIPv4RouteNeedsTwoChecksInARow() async {
        let history = NetworkCheckHistory(lastWakeDate: { nil })
        let slow = Self.health(internetPing: Self.ping(average: 150), internetIPv6Ping: Self.ping(average: 14))
        let normal = Self.health(internetPing: Self.ping(average: 13), internetIPv6Ping: Self.ping(average: 12))
        let slowStatus = NetworkCheck.Finding.slowIPv4Route.status
        func record(_ health: NetworkHealth) async -> ItemStatus {
            await history.record(health: health, finding: NetworkCheck.finding(in: health), now: .now)
        }
        #expect(await record(slow) == NetworkCheck.finding(in: slow, checksIPv4Route: false)?.status ?? .ok)
        #expect(await record(slow) == slowStatus)
        #expect(await record(normal) == .ok)
        #expect(await record(slow) != slowStatus)
        #expect(await history.latest?.finding == .slowIPv4Route)
    }

    // MARK: - 優先順位と除外

    @Test func offlineTakesPriorityOverWeakWiFi() {
        let health = Self.health(pathStatus: .unsatisfied, wifi: Self.wifi(rssi: -90, noise: -95))
        #expect(NetworkCheck.finding(in: health) == .offline)
    }

    @Test func routerFailureTakesPriorityOverDNSAndWarnings() {
        let health = Self.health(
            routerPing: Self.ping(received: 0),
            internetPing: Self.ping(received: 0, lossRate: 1, average: nil),
            internetIPv6Ping: nil,
            dnsLookup: .failed(reason: "Timed out"),
            internetAccess: .unreachable(reason: "Timed out"),
            wifi: Self.wifi(rssi: -90, noise: -95)
        )
        #expect(NetworkCheck.finding(in: health) == .routerNotResponding(routerAddress: "192.168.1.1"))
    }

    /// ICMP を落とすルーターでも、インターネットに届いていれば失敗にしない
    @Test func silentRouterWithReachableInternetIsOK() {
        #expect(NetworkCheck.finding(in: Self.health(routerPing: Self.ping(received: 0), internetAccess: .reachable)) == nil)
    }

    /// 計測は回線を飽和させるので、ping と到達確認から出す問題は計測中は見ない
    @Test func speedTestSuppressesPingAndReachabilityFindings() {
        let unreachable = Self.health(
            routerPing: Self.ping(received: 0),
            internetPing: Self.ping(received: 0, lossRate: 1, average: nil),
            internetIPv6Ping: nil,
            internetAccess: .unreachable(reason: "Timed out"),
            isTestingSpeed: true
        )
        #expect(NetworkCheck.finding(in: unreachable) == nil)
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(lossRate: 0.5), isTestingSpeed: true)) == nil)
        #expect(NetworkCheck.finding(in: Self.health(internetPing: Self.ping(average: 500), isTestingSpeed: true)) == nil)
    }

    @Test func speedTestStillReportsOfflineAndDNS() {
        #expect(NetworkCheck.finding(in: Self.health(pathStatus: .unsatisfied, isTestingSpeed: true)) == .offline)
        #expect(NetworkCheck.finding(in: Self.health(dnsLookup: .failed(reason: "Timed out"), isTestingSpeed: true)) == .dnsNotResponding)
    }

    // MARK: - 接続系の失敗

    @Test func onlyConnectionFindingsAreConnectionFailures() {
        let connection: [Finding] = [.offline, .routerNotResponding(routerAddress: "192.168.1.1"), .internetUnreachable, .dnsNotResponding]
        let others: [Finding] = [.captivePortal, .packetLoss, .highLatency, .weakWiFiSignal, .slowIPv4Route, .lowResponsiveness(isOnTwoPointFourGigahertz: true), .speedTestFailed(reason: "x")]
        #expect(connection.allSatisfy { $0.isConnectionFailure })
        #expect(connection.allSatisfy { $0.status.isFailed })
        #expect(!others.contains { $0.isConnectionFailure })
        #expect(others.allSatisfy { if case .warning = $0.status { true } else { false } })
    }

    // MARK: - 訳

    @Test func reasonsHaveJapaneseTranslations() {
        let japanese = Locale(identifier: "ja_JP")
        let pairs: [(LocalizedStringResource, String)] = [
            ("Offline", "オフライン"),
            ("Router not responding", "ルーターが応答しません"),
            ("Can't reach the internet", "インターネットに接続できません"),
            ("DNS not responding", "DNS が応答しません"),
            ("Sign-in required", "ネットワークへのログインが必要です"),
            ("Packet loss", "パケットロスがあります"),
            ("High latency", "遅延が大きくなっています"),
            ("Weak Wi-Fi signal", "Wi-Fi の電波が弱くなっています"),
            ("Speed test failed", "速度を計測できませんでした"),
            ("IPv4 is slower than IPv6", "IPv4 が IPv6 より遅くなっています"),
            ("The IPv4 route (such as PPPoE) may be congested", "IPv4 の経路（PPPoE など）が混んでいるかもしれません"),
            ("Latency rises under load", "通信中に遅延が大きくなります"),
            ("Switching to 5 GHz Wi-Fi may help", "5 GHz の Wi-Fi に切り替えると改善するかもしれません"),
        ]
        for (resource, expected) in pairs {
            #expect(String(localized: resource, language: japanese) == expected)
        }
    }

    // MARK: - 作るもの

    private static func ping(received: Int = 10, lossRate: Double = 0, average: Double? = 20) -> NetworkHealth.PingResult {
        NetworkHealth.PingResult(destination: "1.1.1.1", receivedCount: received, lossRate: lossRate, averageMilliseconds: average)
    }

    private static func wifi(rssi: Int, noise: Int, band: NetworkHealth.WiFiInfo.Band = .fiveGigahertz) -> NetworkHealth.WiFiInfo {
        NetworkHealth.WiFiInfo(
            interfaceName: "en0",
            ssid: nil,
            rssi: rssi,
            noise: noise,
            channelNumber: 36,
            band: band,
            channelWidth: 80,
            phyMode: "802.11ax",
            transmitRate: 600
        )
    }

    /// 既定はすべて正常な値
    private static func health(
        pathStatus: NetworkHealth.PathStatus = .satisfied,
        interface: NetworkHealth.Interface = .wifi,
        routerAddress: String? = "192.168.1.1",
        routerPing: NetworkHealth.PingResult? = ping(),
        internetPing: NetworkHealth.PingResult? = ping(),
        internetIPv6Ping: NetworkHealth.PingResult? = nil,
        dnsLookup: NetworkHealth.DNSLookup? = .resolved(milliseconds: 10),
        internetAccess: NetworkHealth.InternetAccess? = .reachable,
        wifi: NetworkHealth.WiFiInfo? = wifi(rssi: -50, noise: -95),
        lastSpeedTest: SpeedTestRecord? = nil,
        isTestingSpeed: Bool = false
    ) -> NetworkHealth {
        NetworkHealth(
            pathStatus: pathStatus,
            interface: interface,
            isExpensive: false,
            isConstrained: false,
            routerAddress: routerAddress,
            dnsServers: ["192.168.1.1"],
            routerPing: routerPing,
            internetPing: internetPing,
            internetIPv6Ping: internetIPv6Ping,
            dnsLookup: dnsLookup,
            internetAccess: internetAccess,
            wifi: wifi,
            lastSpeedTest: lastSpeedTest,
            isTestingSpeed: isTestingSpeed
        )
    }
}
