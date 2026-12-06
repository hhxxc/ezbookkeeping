import Foundation

/// 本地账本（手机本机持久副本）——「本地优先」读模型。
///
/// 背景：纯壳 App 此前每次打开/记账后都等 NAS 网络往返（外网隧道仅 8Mbps），
/// 首页要转圈很久、记完账回首页也卡。现在所有按月浏览的读取都先命中本机副本，
/// 网络只在后台刷新（stale-while-revalidate）。
///
/// 磁盘布局（Documents/ledger/）：
///  - `2026-12.json`  单月完整交易（by_month 拉取结果；同步成功整月覆盖，服务器为准）
///  - `overview.json` 首页 6 区间收支快照（冷启动汇总卡先用旧值垫底）
///
/// 注意：筛选/搜索结果不入库（局部结果不能覆盖整月）。
@MainActor
final class LocalLedgerStore {
    static let shared = LocalLedgerStore()

    // MARK: - 模型

    private struct MonthPayload: Codable {
        var year: Int
        var month: Int
        var savedAt: Date
        var items: [Transaction]
    }

    private struct OverviewPayload: Codable {
        var savedAt: Date
        /// OverviewPeriod.rawValue -> 金额（分）
        var income: [String: Int64]
        var expense: [String: Int64]
    }

    // MARK: - 内存索引

    /// "2026-12" -> 当月交易；`loadedKeys` 同时记录「读过盘但没有文件」的月份，
    /// 避免每次读取都做一次无效 stat
    private var months: [String: [Transaction]] = [:]
    private var loadedKeys: Set<String> = []
    private var overviewCache: OverviewPayload?
    private var overviewLoaded = false

    // MARK: - IO

    /// 串行后台队列：落盘不占主线程（同步按钮转圈期间列表滑动不掉帧）
    private let ioQueue = DispatchQueue(label: "nestkeep.ledger.io", qos: .utility)

    private static let dirURL: URL = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ledger", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func key(_ year: Int, _ month: Int) -> String {
        String(format: "%d-%02d", year, month)
    }

    private static func monthURL(_ year: Int, _ month: Int) -> URL {
        dirURL.appendingPathComponent(key(year, month) + ".json")
    }

    private static var overviewURL: URL { dirURL.appendingPathComponent("overview.json") }

    /// 保留的月份文件数（更早的自动清掉，避免 Documents 无限增长）
    private static let keepMonths = 24

    // MARK: - 交易读取/写入

    /// 读某月本地副本；nil = 本机没有这个月的完整数据（首次安装 / 从未翻到过该月）
    func items(year: Int, month: Int) -> [Transaction]? {
        let k = Self.key(year, month)
        if loadedKeys.contains(k) { return months[k] }
        loadedKeys.insert(k)
        guard let data = try? Data(contentsOf: Self.monthURL(year, month)),
              let payload = try? Self.decoder.decode(MonthPayload.self, from: data),
              payload.year == year, payload.month == month else {
            months[k] = nil
            return nil
        }
        months[k] = payload.items
        return payload.items
    }

    /// 整月覆盖（网络拉取成功后调用；删除单条也走这里）
    func saveMonth(_ items: [Transaction], year: Int, month: Int) {
        let k = Self.key(year, month)
        months[k] = items
        loadedKeys.insert(k)
        let payload = MonthPayload(year: year, month: month, savedAt: Date(), items: items)
        let url = Self.monthURL(year, month)
        ioQueue.async {
            guard let data = try? JSONEncoder.ledger.encode(payload) else { return }
            try? data.write(to: url, options: .atomic)
        }
        trimIfNeeded()
    }

    /// 删除单条（服务端删除成功后调用；按交易自身日期定位所在月份）
    func removeTransaction(id: String, at date: Date) {
        let comps = Calendar.current.dateComponents([.year, .month], from: date)
        guard let y = comps.year, let m = comps.month,
              let existing = items(year: y, month: m) else { return }
        saveMonth(existing.filter { $0.id != id }, year: y, month: m)
    }

    /// 合并刚创建成功的交易（AI 识图等批量落库后调用）：按交易日期并入对应月份，
    /// 首页下一帧即可从本机副本渲染，不必等 5 秒防抖 + 整月网络拉取。
    /// 随后后台同步会用服务端整月数据覆盖（以服务端为准）。
    ///
    /// 只合并进**已有缓存**的月份：没有缓存说明本机没有该月完整数据，
    /// 不能拿单笔交易造出「残缺月份」，否则首页会误把局部当全部。
    func insertTransactions(_ txs: [Transaction]) {
        guard !txs.isEmpty else { return }
        let cal = Calendar.current
        var grouped: [String: (year: Int, month: Int, items: [Transaction])] = [:]
        for tx in txs {
            let comps = cal.dateComponents([.year, .month], from: tx.date)
            guard let y = comps.year, let m = comps.month else { continue }
            let k = Self.key(y, m)
            var bucket = grouped[k] ?? (year: y, month: m, items: [])
            bucket.items.append(tx)
            grouped[k] = bucket
        }
        for bucket in grouped.values {
            guard let existing = items(year: bucket.year, month: bucket.month) else { continue }
            let newIds = Set(bucket.items.map(\.id))
            var merged = existing.filter { !newIds.contains($0.id) }
            merged.append(contentsOf: bucket.items)
            merged.sort { $0.time > $1.time }
            saveMonth(merged, year: bucket.year, month: bucket.month)
        }
    }

    // MARK: - 首页汇总快照

    func cachedOverview() -> (income: [String: Int64], expense: [String: Int64], savedAt: Date)? {
        if !overviewLoaded {
            overviewLoaded = true
            if let data = try? Data(contentsOf: Self.overviewURL),
               let payload = try? Self.decoder.decode(OverviewPayload.self, from: data) {
                overviewCache = payload
            }
        }
        guard let c = overviewCache else { return nil }
        return (c.income, c.expense, c.savedAt)
    }

    func saveOverview(income: [String: Int64], expense: [String: Int64]) {
        let payload = OverviewPayload(savedAt: Date(), income: income, expense: expense)
        overviewCache = payload
        overviewLoaded = true
        let url = Self.overviewURL
        ioQueue.async {
            guard let data = try? JSONEncoder.ledger.encode(payload) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - 同步时间

    private static let lastSyncKey = "nestkeep.ledger.lastSyncAt"

    var lastSyncAt: Date? {
        get { UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastSyncKey) }
    }

    // MARK: - 清理

    /// 只留最近 N 个月文件（文件名 yyyy-MM 可直接字典序排；触发频率极低）
    private func trimIfNeeded() {
        guard loadedKeys.count > Self.keepMonths + 4 else { return }
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: Self.dirURL, includingPropertiesForKeys: nil) else { return }
        let monthFiles = files
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != "overview.json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in monthFiles.dropFirst(Self.keepMonths) {
            try? fm.removeItem(at: old)
        }
    }

    // MARK: - JSON

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
}

private extension JSONEncoder {
    /// 本地账本统一编码器（日期用 Unix 秒，体积小、跨版本稳）
    static let ledger: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()
}
