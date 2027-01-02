import Foundation
import Combine
import Network
import Darwin

/// 全局设置：服务器地址（可离线修改，类似 Web 壳的诊断页设置），持久化到 UserDefaults。
/// 支持可选的「局域网地址」：当手机和服务器在同一局域网（如家里 Wi-Fi）且该地址可达时，
/// 自动改用局域网地址请求（更快），否则自动回退到主服务器地址（外网入口）。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// 主服务器地址（外网入口，用户配置的持久化地址）
    @Published private(set) var primaryServerURL: URL
    /// 可选的局域网直连地址（如 http://192.168.31.198:9180）
    @Published private(set) var lanServerURL: URL?
    /// 当前是否正在使用局域网地址
    @Published private(set) var isUsingLAN = false

    /// 实际请求使用的服务器地址：局域网可达时用局域网地址，否则回退主服务器地址
    var serverURL: URL {
        if isUsingLAN, let lan = lanServerURL {
            return lan
        }
        return primaryServerURL
    }

    private let serverKey = "nestkeep.serverURL"
    private let lanKey = "nestkeep.lanServerURL"

    /// 历史遗留的占位/本地测试地址的 host。
    /// 命中即丢弃本地保存值、回落到构建期注入的默认入口——避免用户很久以前手填过
    /// 一次测试地址后被 UserDefaults 长期"锁死"，明明换了正式包还是连旧地址上。
    ///
    /// 只列绝不该出现在生产配置里的几项；**局域网地址（192.168./10./172.16-31）
    /// 故意不列**——用户完全可能真在用内网直连，不能一刀切清掉。
    private static let placeholderHosts: Set<String> = [
        "example-server.invalid",
        "localhost",
        "127.0.0.1",
        "0.0.0.0",
    ]

    private let pathMonitor = NWPathMonitor()
    private var pathSatisfied = true
    private var pathUsesWiFi = true
    private var lanCheckGeneration = 0
    private var lanProbeRetryCount = 0

    private lazy var probeSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 1.5
        cfg.timeoutIntervalForResource = 2.5
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    init() {
        let saved = UserDefaults.standard.string(forKey: serverKey)

        func isPlaceholder(_ url: URL) -> Bool {
            guard let host = url.host?.lowercased(), !host.isEmpty else { return true }
            return Self.placeholderHosts.contains(host)
        }

        if let saved, let url = Self.normalizeServerURL(saved), !isPlaceholder(url) {
            // 顺手修复历史脏数据（如 "https://https://..."）
            self.primaryServerURL = url
            if url.absoluteString != saved {
                UserDefaults.standard.set(url.absoluteString, forKey: serverKey)
            }
        } else if let saved,
                  let rescued = Self.normalizeServerURL(Self.stripNonASCII(saved)),
                  !isPlaceholder(rescued) {
            // 抢救：粘贴带入的全角符号/中文标点等非 ASCII 脏字符剥掉后地址可用，
            // 直接自动修复并写回（2026-10-20 实例：地址尾部粘了全角 ），
            // 所有请求 DNS 解析失败，而检查更新页因 GitHub 源兜底显示「已是最新」，
            // 极具迷惑性，排查成本很高）
            self.primaryServerURL = rescued
            UserDefaults.standard.set(rescued.absoluteString, forKey: serverKey)
        } else {
            // 本地存的是占位符/测试地址，或根本没存过 → 清掉脏值，用默认外网入口
            if saved != nil {
                UserDefaults.standard.removeObject(forKey: serverKey)
            }
            self.primaryServerURL = URL(string: "https://example-server.invalid")!
        }

        if let savedLan = UserDefaults.standard.string(forKey: lanKey),
           let lanUrl = Self.normalizeLanServerURL(savedLan) {
            self.lanServerURL = lanUrl
        } else {
            self.lanServerURL = nil
        }

        // 网络变化（切 Wi-Fi / 离开家 / 回公司）时重新判定是否走局域网
        pathMonitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                self.pathSatisfied = path.status == .satisfied
                self.pathUsesWiFi = path.usesInterfaceType(.wifi)
                self.lanProbeRetryCount = 0
                self.refreshLANSelection()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "nestkeep.network.monitor"))

        DispatchQueue.main.async { [weak self] in
            self?.refreshLANSelection()
        }
    }

    @MainActor
    func setServerURL(_ string: String) {
        guard let url = Self.normalizeServerURL(string) else { return }
        primaryServerURL = url
        UserDefaults.standard.set(url.absoluteString, forKey: serverKey)
    }

    /// 服务端下发的局域网地址（自动发现，无需用户手动填写）；保存在本地供离线/回前台重判
    func setDiscoveredLanServerURL(_ string: String?) {
        let apply = { [weak self] in
            guard let self else { return }
            let trimmed = (string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = Self.normalizeLanServerURL(trimmed) else { return }
            if self.lanServerURL == url { return }
            self.lanServerURL = url
            UserDefaults.standard.set(url.absoluteString, forKey: self.lanKey)
            self.isUsingLAN = false
            self.lanProbeRetryCount = 0
            self.refreshLANSelection()
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    /// 设置/清除局域网地址（传空字符串清除）。保存后立即尝试切换。
    func setLanServerURL(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            lanServerURL = nil
            UserDefaults.standard.removeObject(forKey: lanKey)
            isUsingLAN = false
            refreshLANSelection()
            return
        }
        guard let url = Self.normalizeLanServerURL(trimmed) else { return }
        lanServerURL = url
        UserDefaults.standard.set(url.absoluteString, forKey: lanKey)
        isUsingLAN = false
        lanProbeRetryCount = 0
        refreshLANSelection()
    }

    /// 重新判定当前是否应使用局域网地址（App 启动/回前台/网络变化时调用）
    func refreshLANSelection() {
        let work = { [weak self] in
            guard let self else { return }
            self.lanCheckGeneration += 1
            let generation = self.lanCheckGeneration

            guard let lan = self.lanServerURL else {
                self.isUsingLAN = false
                return
            }

            guard self.pathSatisfied, self.isOnSameSubnet(asLanHost: lan.host ?? "") else {
                self.isUsingLAN = false
                return
            }

            var req = URLRequest(url: lan.appendingPathComponent("healthz.json"))
            req.timeoutInterval = 1.5
            req.cachePolicy = .reloadIgnoringLocalCacheData
            self.probeSession.dataTask(with: req) { [weak self] _, response, _ in
                let reachable = (response as? HTTPURLResponse).map { (200..<500).contains($0.statusCode) } ?? false
                DispatchQueue.main.async {
                    guard let self, self.lanCheckGeneration == generation else { return }
                    if reachable {
                        self.lanProbeRetryCount = 0
                    } else if self.lanProbeRetryCount < 3 {
                        // 首次连接局域网 IP 会弹系统「本地网络」权限，授权可能慢于首次探测；短暂重试
                        self.lanProbeRetryCount += 1
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                            self?.refreshLANSelection()
                        }
                    }
                    if self.isUsingLAN != reachable {
                        self.isUsingLAN = reachable
                    }
                }
            }.resume()
        }

        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    /// 本机 IPv4 是否与局域网服务器在同一 /24 网段（避免离开家后白白探测 1.5 秒）。
    /// 局域网地址填非 IPv4（如 .local 主机名）时，只在 Wi-Fi 下尝试探测。
    private func isOnSameSubnet(asLanHost host: String) -> Bool {
        let parts = host.split(separator: ".")
        let isIPv4 = parts.count == 4 && parts.allSatisfy { part in
            guard let value = Int(part) else { return false }
            return (0...255).contains(value)
        }

        if !isIPv4 {
            return pathUsesWiFi
        }

        let prefix = parts.prefix(3).joined(separator: ".")
        return localIPv4Addresses().contains { ip in
            let ipParts = ip.split(separator: ".")
            return ipParts.count == 4 && ipParts.prefix(3).joined(separator: ".") == prefix
        }
    }

    private func localIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return result }
        defer { freeifaddrs(ifaddrPtr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
               let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                               &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if !ip.isEmpty {
                        result.append(ip)
                    }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return result
    }

    /// 归一化用户输入的主服务器地址：
    /// - 去首尾空白
    /// - 重复 scheme（如 "https://https://x"）折叠为一个
    /// - 无 scheme 时自动补 "https://"
    /// - 必须能解析出 host 才接受
    static func normalizeServerURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        // 折叠重复 scheme：只要开头连续出现 http(s):// 就剥到只剩一个
        while true {
            let lower = s.lowercased()
            if lower.hasPrefix("https://https://") {
                s = String(s.dropFirst("https://".count))
            } else if lower.hasPrefix("http://http://") {
                s = String(s.dropFirst("http://".count))
            } else {
                break
            }
        }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "https://" + s
        }
        // 强制 HTTPS：用户填 http:// 时统一升级为 https://。
        // 明文 HTTP 会被 ATS 拦截（Info.plist 未开 NSAllowsArbitraryLoads），
        // 与其请求必然失败，不如在入口处直接升级，避免用户困惑。
        if s.lowercased().hasPrefix("http://") {
            s = "https://" + s.dropFirst("http://".count)
        }
        // 服务器地址必须是纯 ASCII：URL(string:) 对 host 里的全角括号/中文标点等
        // 脏字符会 percent-encode 后放行（host 非空、校验全过、absoluteString 也
        // 变成纯 ASCII），但 DNS 永远解析不出来（hostname could not be found）。
        // 因此必须校验归一化后的原始串 s（而非 url.absoluteString），在入口处拒绝，
        // 避免存进一个永远连不上的地址
        guard s.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        guard let url = URL(string: s), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// 归一化局域网地址：允许明文 http（局域网直连常见），无 scheme 时默认补 http。
    static func normalizeLanServerURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        while true {
            let lower = s.lowercased()
            if lower.hasPrefix("https://https://") {
                s = String(s.dropFirst("https://".count))
            } else if lower.hasPrefix("http://http://") {
                s = String(s.dropFirst("http://".count))
            } else {
                break
            }
        }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "http://" + s
        }
        guard s.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        guard let url = URL(string: s), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// 剥掉字符串里的非 ASCII 字符（用于抢救粘贴带入脏字符的历史地址）
    private static func stripNonASCII(_ s: String) -> String {
        String(s.filter { $0.isASCII })
    }
}
