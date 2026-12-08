import Foundation

/// 速度計測の最新の状態。`SpeedTestScheduler` は MainActor にあるので、Source からは値の写しで受け取る
struct SpeedTestSnapshot: Hashable, Sendable {
    let lastRecord: SpeedTestRecord?
    let isMeasuring: Bool

    static let idle = SpeedTestSnapshot(lastRecord: nil, isMeasuring: false)
}

/**
 ネットワークの状態を測り、項目を1つ返す。`ItemDiscovery` は全 Source を待って一覧を作るので、
 時間のかかるチェック（ping・DNS・到達確認）は並行に走らせ、どれも6秒ほどで打ち切られる長さに収める
 */
struct NetworkSource: ItemSource {
    typealias SpeedTestProvider = @Sendable () async -> SpeedTestSnapshot

    /**
     外部への ping の宛先。DNS が壊れていても届くよう、名前ではなくアドレスにする。
     ISP と1つの事業者の間の経路だけが遠回りしていることがある（KDDI 系の回線で 1.1.1.1 だけ 100 ms を超えた）ので、
     事業者の違う宛先を並べ、一番よく届いたものを回線の様子とする
     */
    static let internetPingDestinations = ["1.1.1.1", "8.8.8.8"]
    /**
     IPv6 で打つ宛先。日本の光回線では IPv6（IPoE）は空いていても、IPv4 だけ混む PPPoE を通ることがあり、
     IPv4 の宛先を並べても回線そのものとの違いが分からないので、IPv4 の1つ目と同じ事業者の IPv6 のアドレスと比べる
     */
    static let internetIPv6PingDestination = "2606:4700:4700::1111"

    let kind = MonitoredItem.Kind.network

    private let pathMonitor: any PathMonitoring
    private let gatewayReader: any GatewayReading
    private let pinger: any Pinging
    private let dnsResolver: any DNSResolving
    private let internetProbe: any InternetProbing
    private let wifiReader: any WiFiReading
    private let speedTest: SpeedTestProvider
    private let history: NetworkCheckHistory
    private let now: @Sendable () -> Date

    /// `AppModel` は起動中ずっと同じ Source を使い続けるので、揺れ止めの記録（`history`）もその間引き継がれる
    init(
        pathMonitor: any PathMonitoring = PathMonitor(),
        gatewayReader: any GatewayReading = GatewayReader(),
        pinger: any Pinging = Ping(),
        dnsResolver: any DNSResolving = DNSResolver(),
        internetProbe: any InternetProbing = InternetProbe(),
        wifiReader: any WiFiReading = WiFiReader(),
        speedTest: @escaping SpeedTestProvider = { .idle },
        history: NetworkCheckHistory = NetworkCheckHistory(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.pathMonitor = pathMonitor
        self.gatewayReader = gatewayReader
        self.pinger = pinger
        self.dnsResolver = dnsResolver
        self.internetProbe = internetProbe
        self.wifiReader = wifiReader
        self.speedTest = speedTest
        self.history = history
        self.now = now
    }

    func items() async throws -> [MonitoredItem] {
        let health = try await measure()
        let status = await history.record(health: health, finding: NetworkCheck.finding(in: health), now: now())
        return [MonitoredItem(key: "health", name: kind.title, status: status, detail: .network(health))]
    }

    /// 速度計測を自動で走らせてよいかを決めるのに使う。まだ一度も測っていなければ nil
    func latestCheck() async -> NetworkCheckHistory.Check? {
        await history.latest
    }

    /**
     オフライン（経路が unsatisfied）なら、ping・DNS・到達確認はどれも失敗すると分かっているので走らせない。
     ゲートウェイと Wi-Fi はすぐ読めて、Wi-Fi の電源や電波の様子はオフラインの原因を探す手がかりになるので読む。
     速度の計測は回線を飽和させて ping や到達確認を悪くするので、確認の前後どちらかで計測中なら計測中として判定させる
     */
    private func measure() async throws -> NetworkHealth {
        let path = await pathMonitor.current()
        let gateway = gatewayReader.read()
        let speedBefore = await speedTest()
        var routerPing: NetworkHealth.PingResult?
        var internetPing: NetworkHealth.PingResult?
        var internetIPv6Ping: NetworkHealth.PingResult?
        var dnsLookup: NetworkHealth.DNSLookup?
        var internetAccess: NetworkHealth.InternetAccess?
        if path.status != .unsatisfied {
            async let router = pingRouter(gateway.routerAddress)
            async let internet = pingInternet()
            async let internetIPv6 = pinger.ping(Self.internetIPv6PingDestination)
            async let lookup = dnsResolver.lookup()
            async let access = internetProbe.probe()
            (routerPing, internetPing, internetIPv6Ping, dnsLookup, internetAccess) = try await (router, internet, internetIPv6, lookup, access)
        }
        // オフラインの経路は使っているインターフェイスが無い（none）ので、そのときも Wi-Fi を読む
        let wifi = path.interface == .wifi || path.status == .unsatisfied ? wifiReader.read() : nil
        let speedAfter = await speedTest()
        return NetworkHealth(
            pathStatus: path.status,
            interface: path.interface,
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained,
            routerAddress: gateway.routerAddress,
            dnsServers: gateway.dnsServers,
            routerPing: routerPing,
            internetPing: internetPing,
            internetIPv6Ping: internetIPv6Ping,
            dnsLookup: dnsLookup,
            internetAccess: internetAccess,
            wifi: wifi,
            lastSpeedTest: speedAfter.lastRecord,
            isTestingSpeed: speedBefore.isMeasuring || speedAfter.isMeasuring
        )
    }

    private func pingInternet() async throws -> NetworkHealth.PingResult? {
        try await withThrowingTaskGroup(of: (Int, NetworkHealth.PingResult).self) { group in
            for (index, destination) in Self.internetPingDestinations.enumerated() {
                group.addTask { (index, try await pinger.ping(destination)) }
            }
            // 終わった順ではなく宛先の順に並べる。同じ結果のとき選ぶ宛先が毎回変わらないようにするため
            var results = [NetworkHealth.PingResult?](repeating: nil, count: Self.internetPingDestinations.count)
            for try await (index, result) in group {
                results[index] = result
            }
            return Self.bestInternetPing(of: results.compactMap { $0 })
        }
    }

    /**
     ロスが少ないものを先に選ぶ（ロスがあると届いた分だけの平均になり、遅延を比べても当てにならない）。
     同じなら先に並んだものを選ぶ
     */
    static func bestInternetPing(of results: [NetworkHealth.PingResult]) -> NetworkHealth.PingResult? {
        results.min { lhs, rhs in
            (lhs.lossRate, lhs.averageMilliseconds ?? .infinity) < (rhs.lossRate, rhs.averageMilliseconds ?? .infinity)
        }
    }

    /// ルーターのアドレスが無い（経路が VPN だけなど）ときは打つ先が無いので、測っていない（nil）とする
    private func pingRouter(_ address: String?) async throws -> NetworkHealth.PingResult? {
        if let address {
            try await pinger.ping(address)
        } else {
            nil
        }
    }
}

/**
 接続系の失敗の揺れ止め。Wi-Fi の切り替えや一時的な取りこぼしで通知しないよう、2回続けたときだけ失敗にする。
 スリープ明けはつながり直す途中で失敗しやすいので、明けて最初の1回は数えない。
 IPv4 だけ遅いかも、1回の ping の平均は数十 ms 揺れて基準の前後を行き来するので、2回続けたときだけ要確認にする
 */
actor NetworkCheckHistory {
    private let lastWakeDate: @Sendable () -> Date?

    init(lastWakeDate: @escaping @Sendable () -> Date? = { WakeMonitor.shared.lastWakeDate }) {
        self.lastWakeDate = lastWakeDate
    }

    struct Check: Hashable, Sendable {
        let health: NetworkHealth
        /// 揺れ止めをかける前の判定。速度計測を見送るかはこちらで決める（1回の失敗でも回線は不安定）
        let finding: NetworkCheck.Finding?
    }

    /// 失敗にするのに要る、続けて見た接続系の失敗の回数
    static let failureThreshold = 2

    private(set) var latest: Check?
    private var consecutiveFailures = 0
    /// 直前のチェックで IPv4 だけ遅かったか
    private var wasIPv4Slow = false
    private var lastCheckDate: Date?

    func record(health: NetworkHealth, finding: NetworkCheck.Finding?, now: Date) -> ItemStatus {
        let isAfterWake = if
            let lastCheckDate,
            let wakeDate = lastWakeDate()
        {
            wakeDate > lastCheckDate
        } else {
            false
        }
        lastCheckDate = now
        latest = Check(health: health, finding: finding)
        let isIPv4Slow = finding == .slowIPv4Route
        defer { wasIPv4Slow = isIPv4Slow }
        // 1回目は IPv4 の判定を除いて、ほかに問題が無いかで決める
        let finding = isIPv4Slow && !wasIPv4Slow ? NetworkCheck.finding(in: health, checksIPv4Route: false) : finding
        guard let finding, finding.isConnectionFailure else {
            consecutiveFailures = 0
            return finding?.status ?? .ok
        }
        // 眠る前の失敗と明けてからの失敗は別の出来事なので、続けて数えない
        consecutiveFailures = isAfterWake ? 0 : consecutiveFailures + 1
        if consecutiveFailures >= Self.failureThreshold {
            return finding.status
        }
        return .warning(
            reason: String(localized: "Checking connection…", comment: "Reason of the network item when a connection check failed once and is being confirmed. The tentative cause is shown separately"),
            note: finding.status.reason
        )
    }
}
