import SwiftUI
import Combine

/// 汇总卡在背景图模式下给文字加投影（对应 Web `.has-bg` 的 `text-shadow`）
struct HomeShadow: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active {
            content.shadow(color: Color.black.opacity(0.35), radius: 2, x: 0, y: 1)
        } else {
            content
        }
    }
}

/// 账单筛选条件（对齐 Web 手机端账单筛选面板）
struct TransactionFilter: Equatable {
    /// 交易类型：0=全部，与 Go TransactionType 一致（1余额调整/2收入/3支出/4转账）
    var type: Int = 0
    var categoryIds: [String] = []
    var accountIds: [String] = []
    var startDate: Date?
    var endDate: Date?
    /// 排序字段：""=默认（数字关键词搜索时后端金额精确命中置顶），time / amount 为显式排序
    var sortBy: String = ""
    /// 排序方向：asc / desc
    var sortOrder: String = "desc"
    /// 金额筛选（后端格式）：""=不限；lt,v / gt,v / bt,v1,v2 —— 单位分
    var amountFilter: String = ""

    var isActive: Bool {
        type > 0 || !categoryIds.isEmpty || !accountIds.isEmpty || startDate != nil || endDate != nil || !amountFilter.isEmpty
    }

    /// 生效条件数量（用于筛选按钮角标）
    var activeCount: Int {
        var n = 0
        if type > 0 { n += 1 }
        if !categoryIds.isEmpty { n += 1 }
        if !accountIds.isEmpty { n += 1 }
        if startDate != nil || endDate != nil { n += 1 }
        return n
    }

    mutating func reset() { self = TransactionFilter() }
}

/// 首页「日期范围」的 6 个区间（顺序与手机端 Web 的 `overview-transaction-list` 一致）。
/// `key` 即后端 `amounts.json` 的 query 类型名（见 `TransactionAmountsRequestType`）。
enum OverviewPeriod: String, CaseIterable, Identifiable {
    case today
    case yesterday
    case thisWeek
    case thisMonth
    case lastMonth
    case thisYear

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "今天"
        case .yesterday: return "昨天"
        case .thisWeek: return "本周"
        case .thisMonth: return "本月"
        case .lastMonth: return "上月"
        case .thisYear: return "今年"
        }
    }

    /// 图标徽章配色（取自 Web 的低饱和图表色板）
    var color: Color {
        switch self {
        case .today: return Color(hex: "#26A69A")
        case .yesterday: return Color(hex: "#8E7CC3")
        case .thisWeek: return Color(hex: "#5B8DB8")
        case .thisMonth: return Color(hex: "#DD9437")
        case .lastMonth: return Color(hex: "#879BAB")
        case .thisYear: return Color(hex: "#5DA65C")
        }
    }

    var icon: String {
        switch self {
        case .today: return "sun.max.fill"
        case .yesterday: return "moon.fill"
        case .thisWeek: return "square.grid.2x2.fill"
        case .thisMonth: return "calendar"
        case .lastMonth: return "arrow.counterclockwise.circle.fill"
        case .thisYear: return "square.stack.3d.up.fill"
        }
    }
}

/// 某个区间的起止（Unix **秒**，与 Web 的 startTime/endTime 同口径）
struct OverviewDateRange {
    let start: Int
    let end: Int
}

/// 统一中文返回按钮：隐藏系统返回键（设备语言非中文时显示英文 "Back"），
/// 左上角自绘「‹ 返回」。仅用于 NavigationView 内系统 push 的二级页。
struct ChineseBackButtonModifier: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(true)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 15, weight: .semibold))
                            Text("返回")
                                .font(.system(size: 16))
                        }
                    }
                }
            }
    }
}

extension View {
    /// 二级页统一中文返回（见 ChineseBackButtonModifier）
    func chineseBackButton() -> some View { modifier(ChineseBackButtonModifier()) }
}

/// 隐藏系统返回键后 SwiftUI 会一并禁用边缘左滑返回手势，这里全局恢复：
/// 代理 interactivePopGestureRecognizer，仅在栈深 >1 时允许手势（官方常见做法）。
extension UINavigationController: UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}

/// 区间详情页上下文（fullScreenCover(item:) 需要 Identifiable）
struct RangeDetailContext: Identifiable {
    let period: OverviewPeriod
    let range: OverviewDateRange
    var id: String { period.rawValue }
}

/// 账单行的渲染查找表：账户/分类字典 + 预解析的分类色。
/// 行按值持有此快照而不再 @ObservedObject 整个 VM——VM 任何状态变化
/// （搜索转圈/加载中等）不再连带重算所有可见行；快照仅在账户/分类缓存更新时重建
struct TransactionRowLookup {
    fileprivate var categoryById: [String: TransactionCategory] = [:]
    fileprivate var accountById: [String: Account] = [:]
    private var colorById: [String: Color] = [:]

    init(categoryById: [String: TransactionCategory] = [:], accountById: [String: Account] = [:]) {
        self.categoryById = categoryById
        self.accountById = accountById
        for (id, c) in categoryById {
            if let hex = c.color { colorById[id] = Color(hex: hex) }
        }
    }

    func categoryName(_ id: String?) -> String {
        guard let id, let c = categoryById[id] else { return "—" }
        return c.name
    }

    func categoryColor(_ id: String?) -> Color {
        guard let id else { return Theme.brand }
        return colorById[id] ?? Theme.brand
    }

    /// nil = 找不到分类（转账/余额调整等），行 UI 回退交易类型图标
    func categoryIcon(_ id: String?) -> String? {
        guard let id, let c = categoryById[id] else { return nil }
        return CategoryIconCatalog.symbol(c.icon)
    }

    func accountName(_ id: String?) -> String {
        guard let id, let a = accountById[id] else { return "—" }
        return a.name
    }
}

/// 按日分组（含稳定身份）：日期 + 组内首笔交易 id——删除其他行/分组时身份不变，
/// List 才能做差量动画（用数组下标当身份会让删除后整列表生硬重排）
struct DayGroup: Identifiable {
    let date: Date
    let items: [Transaction]

    var id: String { "\(Int(date.timeIntervalSince1970))-\(items.first?.id ?? "empty")" }
    /// 语义化别名（ForEach(id: \.listIdentity) 用）
    var listIdentity: String { id }
}

/// 账单页：顶部汇总卡（原首页内容）+ 按月分页列表，按日分组。
/// 结构对齐手机端 Web：Web 的首页内容并入本页顶部，底部不再有独立「首页」Tab。
@MainActor
final class TransactionsViewModel: ObservableObject {
    @Published var transactions: [Transaction] = []
    @Published var year: Int
    @Published var month: Int
    @Published var isLoading = false
    /// 后台同步中（本地已有数据时的网络刷新）：只转右上角按钮，不亮首拉骨架
    @Published private(set) var isSyncing = false
    /// 最近一次同步是否失败（有本机副本时不弹错误页，靠按钮变橙提示）
    @Published private(set) var syncFailed = false
    /// 是否完成过一次成功加载：控制首拉 redacted 占位态只出现一次，
    /// 后续下拉刷新不再显示（保持已渲染内容，避免闪烁）
    @Published private(set) var hasLoadedOnce = false
    @Published var error: String?

    /// 汇总数据（原首页：总资产 + 本月收支）
    @Published var accounts: [Account] = [] {
        didSet {
            accountById = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            rebuildRowLookup()
        }
    }
    @Published var monthIncomeCents: Int64 = 0
    @Published var monthExpenseCents: Int64 = 0

    /// id → 账户/分类 查找字典：列表每行都要查名，旧实现线性扫 O(行数×分类数)，
    /// 这里在数据变更时重建一次，行渲染降为 O(1)
    private var accountById: [String: Account] = [:]
    private var categoryById: [String: TransactionCategory] = [:]

    /// 6 个区间的日期边界（用于展示副标题 + 点击跳筛选）
    @Published var ranges: [OverviewPeriod: OverviewDateRange] = [:]
    /// 6 个区间的收支合计（元→分，与其它金额一致）
    @Published var periodIncome: [OverviewPeriod: Int64] = [:]
    @Published var periodExpense: [OverviewPeriod: Int64] = [:]
    /// 首页/账单页金额隐藏（眼睛图标切换，持久化）
    @Published var hideAmounts = UserDefaults.standard.bool(forKey: "nestkeep.hideAmounts") {
        didSet { UserDefaults.standard.set(hideAmounts, forKey: "nestkeep.hideAmounts") }
    }

    // 筛选条件（对齐 Web 的账单筛选）
    @Published var filter = TransactionFilter()
    @Published var searchKeyword = ""
    /// 是否处于筛选态（用于决定走 list.json 还是 by_month.json）
    var isFiltering: Bool { filter.isActive || !searchKeyword.isEmpty }

    private var categories: [TransactionCategory] = [] {
        didSet {
            var byId: [String: TransactionCategory] = [:]
            for c in categories {
                byId[c.id] = c
                for sub in c.subCategories ?? [] { byId[sub.id] = sub }
            }
            categoryById = byId
            rebuildRowLookup()
        }
    }

    /// 账单行渲染查找快照（账户/分类任一更新时重建）
    @Published private(set) var rowLookup = TransactionRowLookup()

    private func rebuildRowLookup() {
        rowLookup = TransactionRowLookup(categoryById: categoryById, accountById: accountById)
    }
    private var searchTask: Task<Void, Never>?
    /// 搜索中（输入到结果返回）：搜索框放大镜转成加载动画，结果回来列表淡入
    @Published private(set) var isSearching = false
    /// 检索态分页：服务端匹配总数 + 游标续页（list.json 单页有上限，超过需 loadMore 追加）
    @Published private(set) var totalCount: Int?
    @Published private(set) var hasMore = false
    @Published private(set) var isLoadingMore = false
    private var nextTimeSequenceId: String?
    /// 5 秒防抖自动同步任务（每次交易变更重置计时）
    private var autoSyncTask: Task<Void, Never>?
    /// load 竞态代次：切月/搜索/筛选并发触发时，只认最新一次的结果
    private var loadGeneration = 0

    /// 供筛选面板使用的拍平分类列表
    var categoriesForFilter: [TransactionCategory] {
        categories.flatMap { c -> [TransactionCategory] in
            var arr = [c]
            if let subs = c.subCategories { arr.append(contentsOf: subs) }
            return arr
        }
    }

    // MARK: - 本地优先（手机本机持久副本 + 5 秒自动同步）

    /// 起步渲染：非筛选态先取本机副本（同步读内存/磁盘，零网络等待）。
    /// 返回 true 表示本机已有该月数据（含空月），UI 直接出内容、不亮首拉骨架。
    private func hydrateFromLocal() -> Bool {
        guard !isFiltering else { return !transactions.isEmpty }
        guard let cached = LocalLedgerStore.shared.items(year: year, month: month) else {
            // 目标月本机没有副本（首次安装 / 从没翻到过该月）：清掉上个月的行，
            // 否则切月后会挂着旧数据干等网络
            if !transactions.isEmpty {
                transactions = []
                rebuildGrouping()
            }
            return false
        }
        transactions = cached
        rebuildGrouping()
        hasLoadedOnce = true
        return true
    }

    /// 网络同步成功后整月落盘（筛选/搜索结果不入库，避免局部结果覆盖整月）
    private func persistToLocal() {
        guard !isFiltering else { return }
        LocalLedgerStore.shared.saveMonth(transactions, year: year, month: month)
        var income: [String: Int64] = [:]
        var expense: [String: Int64] = [:]
        for p in OverviewPeriod.allCases {
            income[p.rawValue] = periodIncome[p] ?? 0
            expense[p.rawValue] = periodExpense[p] ?? 0
        }
        LocalLedgerStore.shared.saveOverview(income: income, expense: expense)
    }

    /// 交易变更通知的「本地优先」处理：
    /// 新增交易已由服务端确认并写入本机副本（`AIReceiptViewModel.addSelected`），
    /// 这里立即重渲染当前月并乐观累加汇总，不必等 5 秒防抖 + 一轮整月拉取；
    /// 随后照旧安排后台同步，用服务端数据覆盖（服务端为准）。
    /// 交易变更通知的「本地优先」处理：
    /// 新增交易已由服务端确认并写入本机副本（`AIReceiptViewModel.addSelected`），
    /// 这里立即重渲染当前月并乐观累加汇总，不必等 5 秒防抖 + 一轮整月拉取；
    /// 编辑（isEdit=true）只重渲染列表、不做汇总乐观累加（改类型/金额会重复计入），
    /// 随后照旧安排后台同步，用服务端数据覆盖（服务端为准）。
    func handleTransactionsChanged(added: [Transaction], isEdit: Bool = false) {
        if !added.isEmpty {
            // 仅当当前月已有本机副本时才走本地重渲染：hydrateFromLocal 在没有副本时
            // 会清空列表（切月语义），用在通知路径上会把刚拉好的列表误清成空页
            if LocalLedgerStore.shared.items(year: year, month: month) != nil {
                _ = hydrateFromLocal()
                if !isEdit {
                    applyOptimisticOverview(additions: added)
                }
            }
        }
        scheduleAutoSync()
    }

    /// 汇总卡乐观累加：口径对齐 `fetchAmounts`——只统计 CNY（币种未知也计入），
    /// 转账/余额调整不算收支。同时落盘概览快照，避免乐观值只活在内存里。
    private func applyOptimisticOverview(additions: [Transaction]) {
        guard !additions.isEmpty else { return }
        var currencyById: [String: String] = [:]
        for acc in flattenAccounts(visibleOnly: false) {
            if let currency = acc.currency { currencyById[acc.id] = currency }
        }
        let rangeMap = buildRanges()
        var income = periodIncome
        var expense = periodExpense
        for tx in additions {
            guard tx.transactionType == .income || tx.transactionType == .expense else { continue }
            let currency = tx.sourceAccountId.flatMap { currencyById[$0] }
            guard currency == nil || currency == "CNY" else { continue }
            for (period, range) in rangeMap
            where tx.time >= Int64(range.start) && tx.time <= Int64(range.end) {
                if tx.transactionType == .income {
                    income[period, default: 0] += tx.sourceAmount
                } else {
                    expense[period, default: 0] += tx.sourceAmount
                }
            }
        }
        periodIncome = income
        periodExpense = expense
        monthIncomeCents = income[.thisMonth] ?? monthIncomeCents
        monthExpenseCents = expense[.thisMonth] ?? monthExpenseCents

        var rawIncome: [String: Int64] = [:]
        var rawExpense: [String: Int64] = [:]
        for p in OverviewPeriod.allCases {
            rawIncome[p.rawValue] = income[p] ?? 0
            rawExpense[p.rawValue] = expense[p] ?? 0
        }
        LocalLedgerStore.shared.saveOverview(income: rawIncome, expense: rawExpense)
    }

    /// 5 秒防抖自动同步：记完一笔（或批量识图）后不立刻拉云端——
    /// 连续记账只发一次请求，落定后统一刷新「列表 + 汇总 + 账户余额」。
    /// 每次新变更都会重置计时（debounce）。
    func scheduleAutoSync(after seconds: Double = 5) {
        autoSyncTask?.cancel()
        autoSyncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self = self else { return }
            await self.syncNow()
        }
    }

    /// 立即同步（右上角旋转按钮触发）
    func syncNow() async {
        guard !isSyncing, !isLoading else {
            // 正忙时直接丢弃会让防抖后的那次刷新永久丢失（新增/记账后页面不更新）；
            // 改为稍后补一轮，等当前请求结束再拉
            scheduleAutoSync(after: 1.5)
            return
        }
        await load(includeAmounts: true)
    }

    /// 汇总快照恢复（String rawValue -> enum key）
    private static func decodePeriods(_ raw: [String: Int64]) -> [OverviewPeriod: Int64] {
        var result: [OverviewPeriod: Int64] = [:]
        for (k, v) in raw {
            if let p = OverviewPeriod(rawValue: k) { result[p] = v }
        }
        return result
    }

    init() {
        let comps = Calendar.current.dateComponents([.year, .month], from: Date())
        year = comps.year!
        month = comps.month!
        // 汇总卡先用本机快照垫底：弱网下不再白等一轮网络才显示数字
        if let cached = LocalLedgerStore.shared.cachedOverview() {
            periodIncome = Self.decodePeriods(cached.income)
            periodExpense = Self.decodePeriods(cached.expense)
            monthIncomeCents = periodIncome[.thisMonth] ?? 0
            monthExpenseCents = periodExpense[.thisMonth] ?? 0
            ranges = buildRanges()
        }
    }

    /// 拍平可见账户（含子账户），与账户页 `AccountsView` 同一口径
    private func flattenAccounts(visibleOnly: Bool) -> [Account] {
        var result: [Account] = []
        for acc in accounts {
            if visibleOnly && (acc.hidden ?? false) { continue }
            if let subs = acc.subAccounts, !subs.isEmpty {
                for sub in subs where !(visibleOnly && (sub.hidden ?? false)) {
                    result.append(sub)
                }
            } else {
                result.append(acc)
            }
        }
        return result
    }

    /// 总资产（isAsset 或按类别推断，含子账户拍平，口径对齐账户页净资产卡）
    var totalAssetsCents: Int64 {
        flattenAccounts(visibleOnly: true)
            .filter { $0.category.map { AccountCategoryConst.isAsset($0) } ?? ($0.isAsset ?? false) }
            .reduce(0) { $0 + $1.balance }
    }

    /// 总负债（取绝对值累加）
    var totalLiabilitiesCents: Int64 {
        flattenAccounts(visibleOnly: true)
            .filter { $0.category.map { AccountCategoryConst.isLiability($0) } ?? ($0.isLiability ?? false) }
            .reduce(0) { $0 + abs($1.balance) }
    }

    /// 净资产 = 总资产 - 总负债
    var netAssetsCents: Int64 { totalAssetsCents - totalLiabilitiesCents }

    var monthNetCents: Int64 { monthIncomeCents - monthExpenseCents }

    /// 当前月是否就是本月（决定汇总卡是否展示「本月」）
    var isCurrentMonth: Bool {
        let comps = Calendar.current.dateComponents([.year, .month], from: Date())
        return comps.year == year && comps.month == month
    }

    var monthLabel: String { "\(month)月" }

    func load(includeAmounts: Bool = true) async {
        // 注：刻意不做 isLoading 防重入——load 也被搜索/筛选/切月/选日复用，
        // 简单 guard !isLoading 会把「加载中搜索/切月」误跳过。
        // 改用代次（loadGeneration）丢弃过期响应：并发多次 load 时只有最新一次能落地，
        // 迟到的旧响应不再覆盖新月份/新搜索词的结果。
        loadGeneration += 1
        let gen = loadGeneration

        // 1) 本地优先：先把手机里存的那份甩出来（同步读内存/磁盘，零网络等待）。
        //    有本地副本 → 只转右上角同步按钮；没有（首次安装/新月份）→ 这才亮首拉骨架
        let hadLocal = hydrateFromLocal()
        if hadLocal { isSyncing = true } else { isLoading = true }
        error = nil
        defer {
            // 只有「最新一次」load 有权复位状态
            if gen == loadGeneration {
                isLoading = false
                isSyncing = false
                isSearching = false
            }
        }

        do {
            // 四路并行；accounts/categories 走共享缓存（staleTime 内不发请求），
            // 下拉刷新时也就只刷账单和汇总，不再重拉账户/分类。
            // includeAmounts=false（检索态）跳过汇总请求，敲字搜索更快
            async let accs = AppDataStore.shared.getAccounts()
            async let cats = AppDataStore.shared.getCategories()
            async let txs = fetchTransactions()
            if includeAmounts {
                async let amounts = fetchAmounts()
                let a = try await accs
                let c = try await cats
                let t = try await txs
                let am = await amounts
                guard gen == loadGeneration else { return }
                accounts = a
                categories = c
                transactions = t
                applyAmounts(am)
            } else {
                let a = try await accs
                let c = try await cats
                let t = try await txs
                guard gen == loadGeneration else { return }
                accounts = a
                categories = c
                transactions = t
            }
            rebuildGrouping()
            hasLoadedOnce = true
            syncFailed = false
            // 2) 同步成功 → 整月覆盖本机副本，下次冷启动/切月直接命中
            persistToLocal()
            LocalLedgerStore.shared.lastSyncAt = Date()
        } catch {
            guard gen == loadGeneration else { return }
            // 被「更新的一次变更」取消掉的同步不算失败（连续记账会重排计时）
            if Task.isCancelled { return }
            // 有本机副本时静默失败（隧道抖动不该把整页变成错误页）；
            // 首次安装或检索态没有兜底数据才报错。同步失败用按钮变橙提示
            syncFailed = true
            if !hadLocal || isFiltering {
                self.error = (error as? APIError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// 按当前筛选态选择拉取方式：
    /// - 无筛选：走 by_month（按月浏览，滚动分页语义）
    /// - 有筛选/搜索：走 list.json（支持 category_ids / account_ids / type / keyword / 排序）
    private func fetchTransactions() async throws -> [Transaction] {
        if !isFiltering {
            let page: TransactionPage2 = try await APIClient.shared.request(
                "/api/v1/transactions/list/by_month.json",
                query: [
                    URLQueryItem(name: "year", value: "\(year)"),
                    URLQueryItem(name: "month", value: "\(month)"),
                    URLQueryItem(name: "count", value: "200"),
                    URLQueryItem(name: "sort_order", value: "desc")
                ]
            )
            // 按月浏览无检索分页状态
            totalCount = nil
            hasMore = false
            nextTimeSequenceId = nil
            return page.items
        }

        var query: [URLQueryItem] = [
            URLQueryItem(name: "count", value: "500"),
            URLQueryItem(name: "with_count", value: "true"),
            URLQueryItem(name: "sort_by", value: filter.sortBy),
            URLQueryItem(name: "sort_order", value: filter.sortOrder)
        ]
        if filter.type > 0 { query.append(URLQueryItem(name: "type", value: "\(filter.type)")) }
        if !filter.categoryIds.isEmpty {
            query.append(URLQueryItem(name: "category_ids", value: filter.categoryIds.joined(separator: ",")))
        }
        if !filter.accountIds.isEmpty {
            query.append(URLQueryItem(name: "account_ids", value: filter.accountIds.joined(separator: ",")))
        }
        if !filter.amountFilter.isEmpty {
            query.append(URLQueryItem(name: "amount_filter", value: filter.amountFilter))
        }
        // 日期范围：后端 max_time / min_time 是**毫秒级**时间序列 id（Unix 秒 × 1000）；
        // 结束日取当日 23:59:59.999，起始日取当日 00:00:00.000
        let cal = Calendar.current
        if let start = filter.startDate {
            let ts = Int(cal.startOfDay(for: start).timeIntervalSince1970) * 1000
            query.append(URLQueryItem(name: "min_time", value: "\(ts)"))
        }
        if let end = filter.endDate {
            let endOfDay = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: end)) ?? end
            let ts = Int(endOfDay.timeIntervalSince1970) * 1000 - 1
            query.append(URLQueryItem(name: "max_time", value: "\(ts)"))
        }
        if !searchKeyword.isEmpty {
            query.append(URLQueryItem(name: "keyword", value: searchKeyword))
        }
        let page: TransactionPage = try await APIClient.shared.request(
            "/api/v1/transactions/list.json", query: query
        )
        // 记录检索分页状态：总数展示 + 游标续页（loadMore）
        totalCount = page.totalCount
        hasMore = page.nextTimeSequenceId != nil
        nextTimeSequenceId = page.nextTimeSequenceId
        return page.items
    }

    /// 检索态加载更多：用服务端游标（nextTimeSequenceId）续拉一页并追加。
    /// list.json 是单页查询，超过单页上限的匹配靠这里补全——保证「全部搜」语义
    func loadMore() async {
        guard isFiltering, hasMore, !isLoadingMore, !isLoading else { return }
        guard let cursor = nextTimeSequenceId else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            var query: [URLQueryItem] = [
                URLQueryItem(name: "count", value: "500"),
                URLQueryItem(name: "with_count", value: "false"),
                URLQueryItem(name: "sort_by", value: filter.sortBy),
                URLQueryItem(name: "sort_order", value: filter.sortOrder)
            ]
            if filter.type > 0 { query.append(URLQueryItem(name: "type", value: "\(filter.type)")) }
            if !filter.categoryIds.isEmpty {
                query.append(URLQueryItem(name: "category_ids", value: filter.categoryIds.joined(separator: ",")))
            }
            if !filter.accountIds.isEmpty {
                query.append(URLQueryItem(name: "account_ids", value: filter.accountIds.joined(separator: ",")))
            }
            query.append(URLQueryItem(name: "max_time", value: cursor))
            if !searchKeyword.isEmpty {
                query.append(URLQueryItem(name: "keyword", value: searchKeyword))
            }
            let page: TransactionPage = try await APIClient.shared.request(
                "/api/v1/transactions/list.json", query: query
            )
            let existing = Set(transactions.map { $0.id })
            let fresh = page.items.filter { !existing.contains($0.id) }
            transactions.append(contentsOf: fresh)
            if let total = page.totalCount { totalCount = total }
            hasMore = page.nextTimeSequenceId != nil && !fresh.isEmpty
            nextTimeSequenceId = page.nextTimeSequenceId
            rebuildGrouping()
        } catch {
            // 静默失败：保留已有结果，滚动到底会再次触发
        }
    }

    /// 搜索防抖（200ms）：输入即搜；输入到结果返回期间搜索框显示「搜索中」动画。
    /// 检索态加载跳过月汇总请求（搜索敲字只关心列表，月汇总不变无需重拉）
    func scheduleSearch() {
        searchTask?.cancel()
        isSearching = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let self = self else { return }
            await self.load(includeAmounts: false)
        }
    }

    /// 应用筛选（筛选面板确认后调用）
    func applyFilter(_ newFilter: TransactionFilter) {
        filter = newFilter
        Task { await load() }
    }

    /// 应用跨 Tab 跳转带来的筛选请求（统计页「查看账单明细」等）。
    /// 与本地筛选不同：直接按请求里的日期/账户/分类/关键词构造筛选态。
    func applyFilterRequest(_ req: TransactionFilterRequest) {
        var f = TransactionFilter()
        f.type = req.type
        f.categoryIds = req.categoryIds
        f.accountIds = req.accountIds
        f.startDate = req.startDate
        f.endDate = req.endDate
        filter = f
        searchKeyword = req.keyword
        // 跳转过来的日期区间通常不是「本月」，若落在某月则同步年份月份标题
        if let start = req.startDate {
            let comps = Calendar.current.dateComponents([.year, .month], from: start)
            if let y = comps.year, let m = comps.month {
                year = y
                month = m
            }
        }
        Task { await load() }
    }

    func clearFilter() {
        filter = TransactionFilter()
        searchKeyword = ""
        Task { await load() }
    }

    /// 计算 6 个区间的 Unix 秒边界（口径完全对齐 Web 的 `initTransactionDateRange`）：
    /// - today / yesterday：本日与前一日的 00:00:00 ~ 23:59:59
    /// - thisWeek：以**周一**为一周之始（Web 用 currentUserFirstDayOfWeek，默认取 0 为周日；
    ///   此处按国内习惯固定周一，保证与用户预期一致）
    /// - thisMonth：本月 1 日 00:00 ~ 下月 1 日 00:00 前 1 秒
    /// - lastMonth：上月 1 日 00:00 ~ 本月 1 日 00:00 前 1 秒
    /// - thisYear：1 月 1 日 00:00 ~ 次年 1 月 1 日 00:00 前 1 秒
    private func buildRanges() -> [OverviewPeriod: OverviewDateRange] {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        guard let tomorrow = cal.date(byAdding: .day, value: 1, to: todayStart),
              let yesterdayStart = cal.date(byAdding: .day, value: -1, to: todayStart),
              let thisMonthStart = cal.date(from: cal.dateComponents([.year, .month], from: todayStart)),
              let nextMonthStart = cal.date(byAdding: .month, value: 1, to: thisMonthStart),
              let lastMonthStart = cal.date(byAdding: .month, value: -1, to: thisMonthStart),
              let thisYearStart = cal.date(from: cal.dateComponents([.year], from: todayStart)),
              let nextYearStart = cal.date(byAdding: .year, value: 1, to: thisYearStart) else { return [:] }

        // 本周起始：以周一为第一天（Calendar 的 weekday：1=周日…2=周一）
        let weekdayOffset = (cal.component(.weekday, from: todayStart) + 5) % 7   // 周一→0，周日→6
        guard let thisWeekStart = cal.date(byAdding: .day, value: -weekdayOffset, to: todayStart),
              let nextWeekStart = cal.date(byAdding: .day, value: 7, to: thisWeekStart) else { return [:] }

        func range(_ start: Date, _ exclusiveEnd: Date) -> OverviewDateRange {
            OverviewDateRange(
                start: Int(start.timeIntervalSince1970),
                end: Int(exclusiveEnd.timeIntervalSince1970) - 1
            )
        }

        return [
            .today: range(todayStart, tomorrow),
            .yesterday: range(yesterdayStart, todayStart),
            .thisWeek: range(thisWeekStart, nextWeekStart),
            .thisMonth: range(thisMonthStart, nextMonthStart),
            .lastMonth: range(lastMonthStart, thisMonthStart),
            .thisYear: range(thisYearStart, nextYearStart)
        ]
    }

    /// 一次请求拉取 6 个区间的收支合计（用于汇总卡与日期范围卡）。
    /// 请求形如：
    ///   GET /api/v1/transactions/amounts.json?use_transaction_timezone=true
    ///       &query=today_<s>_<e>|yesterday_<s>_<e>|...
    /// 只返回结果不落地——调用方（load）做代次检查后再统一赋值，避免过期响应覆盖
    private func fetchAmounts() async -> (income: [OverviewPeriod: Int64], expense: [OverviewPeriod: Int64])? {
        let built = buildRanges()
        guard !built.isEmpty else { return nil }
        ranges = built

        // 顺序与 Web 的 ALL_TRANSACTION_AMOUNTS_REQUEST_TYPE 保持一致
        let ordered = OverviewPeriod.allCases.compactMap { p -> String? in
            guard let r = built[p] else { return nil }
            return "\(p.rawValue)_\(r.start)_\(r.end)"
        }
        guard let dict: [String: TransactionAmountsResponseItem] = try? await APIClient.shared.request(
            "/api/v1/transactions/amounts.json",
            query: [
                URLQueryItem(name: "use_transaction_timezone", value: "true"),
                URLQueryItem(name: "query", value: ordered.joined(separator: "|"))
            ]
        ) else { return nil }

        var income: [OverviewPeriod: Int64] = [:]
        var expense: [OverviewPeriod: Int64] = [:]
        for p in OverviewPeriod.allCases {
            guard let item = dict[p.rawValue] else { continue }
            var inc: Int64 = 0
            var exp: Int64 = 0
            for a in (item.amounts ?? []) where a.currency == "CNY" || a.currency == nil {
                inc += a.incomeAmount ?? 0
                exp += a.expenseAmount ?? 0
            }
            income[p] = inc
            expense[p] = exp
        }
        return (income, expense)
    }

    /// 落地汇总结果（汇总卡沿用「本月」口径；失败保留旧值）
    private func applyAmounts(_ result: (income: [OverviewPeriod: Int64], expense: [OverviewPeriod: Int64])?) {
        guard let result = result else { return }
        periodIncome = result.income
        periodExpense = result.expense
        monthIncomeCents = result.income[.thisMonth] ?? monthIncomeCents
        monthExpenseCents = result.expense[.thisMonth] ?? monthExpenseCents
    }

    // MARK: - 日期范围卡展示辅助（与 Web 的 displayDateRange 一致）

    /// 区间副标题 —— 严格对齐 Web `HomePageBase.ts` 的 `displayDateRange`：
    /// - today / yesterday → `formatDateTimeToLongDate`（「2026年10月8日」）
    /// - thisWeek / thisMonth / lastMonth → `startTime` – `endTime`（各为「10月4日」）
    /// - thisYear → `formatDateTimeToGregorianLikeLongYear`（「2026年」）
    func rangeSubtitle(_ period: OverviewPeriod) -> String {
        guard let r = ranges[period] else { return "" }
        let start = Date(timeIntervalSince1970: TimeInterval(r.start))
        let end = Date(timeIntervalSince1970: TimeInterval(r.end))
        switch period {
        case .today, .yesterday:
            return Self.longDateFormatter.string(from: start)
        case .thisYear:
            return Self.yearFormatter.string(from: start)
        default:
            // Web 用 en dash（–）前后各留一个空格
            return "\(Self.monthDayFormatter.string(from: start)) – \(Self.monthDayFormatter.string(from: end))"
        }
    }

    /// 汇总卡左上角的月份标题 —— 中文月份（Web 端渲染英文月名是它的 locale bug，不跟随）
    var summaryMonthTitle: String {
        // 当年只显示「10月」；跨年浏览补上年份（「2025年12月」）
        if year == Calendar.current.component(.year, from: Date()) {
            return "\(month)月"
        }
        return "\(year)年\(month)月"
    }

    private static let longDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日"
        return f
    }()

    private static let monthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f
    }()

    private static let yearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年"
        return f
    }()

    /// 日历点某天 → 只筛选该日
    func selectDay(_ date: Date) {
        filter = TransactionFilter()
        searchKeyword = ""
        filter.startDate = date
        filter.endDate = date
        Task { await load() }
    }

    func income(for period: OverviewPeriod) -> Int64 { periodIncome[period] ?? 0 }
    func expense(for period: OverviewPeriod) -> Int64 { periodExpense[period] ?? 0 }

    func shiftMonth(by delta: Int) {
        var comps = DateComponents(year: year, month: month)
        comps.month! += delta
        guard let date = Calendar.current.date(from: comps) else { return }
        let newComps = Calendar.current.dateComponents([.year, .month], from: date)
        year = newComps.year!
        month = newComps.month!
        Task { await load() }
    }

    func accountName(_ id: String?) -> String {
        guard let id = id, let a = accountById[id] else { return "—" }
        return a.name
    }

    func categoryName(_ id: String?) -> String {
        guard let id = id, let c = categoryById[id] else { return "—" }
        return c.name
    }

    func categoryColor(_ id: String?) -> Color {
        guard let id = id, let c = categoryById[id], let color = c.color else { return Theme.brand }
        return Color(hex: color)
    }

    /// 分类 SF Symbol 名（经 CategoryIconCatalog 编号映射）。
    /// 返回 nil 表示找不到分类（转账/余额调整等），行 UI 回退交易类型图标
    func categoryIcon(_ id: String?) -> String? {
        guard let id = id, let c = categoryById[id] else { return nil }
        return CategoryIconCatalog.symbol(c.icon)
    }

    /// 左滑删除：走 POST /transactions/delete.json
    func delete(_ tx: Transaction) async {
        do {
            let req = TransactionDeleteRequest(id: tx.id)
            let _: EmptyResult = try await APIClient.shared.request(
                "/api/v1/transactions/delete.json", method: .POST, body: req
            )
            // 本机副本同步移除：列表立刻少一行；汇总/账户余额交给 5 秒自动同步收尾
            // （不再删除后连等两轮网络，滑动删除手感跟手）
            LocalLedgerStore.shared.removeTransaction(id: tx.id, at: tx.date)
            transactions.removeAll { $0.id == tx.id }
            rebuildGrouping()
            AppDataStore.shared.invalidateAccounts()
            scheduleAutoSync()
        } catch {
            self.error = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 按日分组结果（缓存）：此前是 computed property，body 每次求值都整表
    /// Dictionary(grouping:)+sorted，现在只在 transactions/isFiltering 变化时重建。
    /// DayGroup 带**稳定身份**（日期 + 组内首笔交易 id）：List 删一行时其他分组
    /// 身份不变，才能做差量动画（用下标当身份会导致整列表生硬重排）
    @Published private(set) var groupedByDay: [DayGroup] = []

    func rebuildGrouping() {
        let cal = Calendar.current
        // 搜索/筛选态（走 list.json）时后端可能返回相关性排序（如金额精确命中置顶），
        // 采用「连续同一天保序分组」：只合并相邻同日行、不重排，保留后端顺序；
        // 非搜索态（by_month 按月浏览）保持原按天倒序分组逻辑。
        if isFiltering {
            var groups: [(date: Date, items: [Transaction])] = []
            for tx in transactions {
                let day = cal.startOfDay(for: tx.date)
                if let last = groups.last, last.date == day {
                    groups[groups.count - 1].items.append(tx)
                } else {
                    groups.append((day, [tx]))
                }
            }
            groupedByDay = groups.map { DayGroup(date: $0.date, items: $0.items) }
            return
        }
        let dict = Dictionary(grouping: transactions) { cal.startOfDay(for: $0.date) }
        groupedByDay = dict.keys.sorted(by: >).map { DayGroup(date: $0, items: dict[$0] ?? []) }
    }

    /// 今日合计（用于日分组头右侧）
    func dayExpense(_ items: [Transaction]) -> Int64 {
        items.filter { $0.transactionType == .expense }.reduce(0) { $0 + $1.sourceAmount }
    }

    func dayIncome(_ items: [Transaction]) -> Int64 {
        items.filter { $0.transactionType == .income }.reduce(0) { $0 + $1.sourceAmount }
    }
}

struct TransactionsView: View {
    @StateObject private var vm = TransactionsViewModel()
    @Binding var showAdd: Bool
    // 底部避让由 MainTabView 统一施加；本页不再需要读取 mainTabBarInset
    @ObservedObject private var serverSettings = ServerSettings.shared
    /// 底栏内容高度（MainTabView 经环境值下发）：iOS 15 上 safeAreaInset 穿不透
    /// NavigationView，滚动内容末尾需自行留出底栏高度，避免最后一张卡被底栏挡住
    @Environment(\.mainTabBarInset) private var tabBarInset
    /// 跨 Tab 路由（统计页跳转时应用筛选）
    @EnvironmentObject private var router: TabRouter
    /// 前后台切换：回前台顺带补一次后台同步（本地数据先顶上，不阻塞 UI）
    @Environment(\.scenePhase) private var scenePhase
    @State private var editing: Transaction?
    @State private var duplicating: Transaction?
    @State private var detail: Transaction?
    /// 账单列表独立页（点击汇总卡从右侧滑入）；筛选/搜索入口都在该页
    @State private var showListPage = false
    /// 列表 / 日历 两种浏览方式（对齐 Web 的 TransactionListPageType）
    @State private var showCalendar = false
    /// AI 识图流程（保留用于结果确认页呈现）
    @StateObject private var aiFlow = AIReceiptFlow()
    /// 异步识图任务中心（入口按钮/任务角标）
    @ObservedObject private var taskCenter = RecognitionTaskCenter.shared
    /// 语音记账流程：语音页解析成功 → 结果确认页
    @StateObject private var voiceFlow = AIVoiceFlow()
    /// 汇总卡右上角「换背景图」入口
    @State private var showBackgroundSheet = false
    @StateObject private var calendarVM = TransactionCalendarViewModel()
    /// 首页背景图变化时刷新汇总卡底图
    @State private var backgroundToken = UUID()
    /// 不打扰式更新提示：启动自动检查发现新版后出现在首页汇总卡上方，
    /// 同一版本只提醒一次（持久化记录已提醒版本，避免每次启动/重复检查反复打扰），
    /// 点击进更新弹层；常驻至用户点按，下载状态在副标题实时播报。
    @ObservedObject private var updateStore = UpdateStore.shared
    @State private var showUpdateBanner = false
    @State private var updateBannerVersion = ""
    @State private var showUpdateSheet = false
    /// 右上角同步按钮的旋转动画驱动（与 vm.isSyncing / vm.isLoading 联动）
    @State private var refreshSpinning = false
    /// 已提醒过的版本（持久化）：同一版本永不二次提醒
    private static let updateNotifiedVersionKey = "nestkeep.updateNotifiedVersion"

    init(showAdd: Binding<Bool> = .constant(false)) {
        _showAdd = showAdd
    }

    /// 进入账单列表页（系统原生 push 动画）
    private func openListPage() {
        showListPage = true
    }

    /// 横幅副标题：跟随后台下载状态实况播报。
    /// 用户最想知道的不是"有新版本"，而是"到底下没下、下到哪了"——
    /// 把这层信息直接摆在横幅上，不用点进弹层才知道。
    private var updateBannerSubtitle: String {
        switch updateStore.downloadState {
        case .downloading(let received, let total):
            if let total, total > 0 {
                let pct = min(100, max(0, Int(Double(received) / Double(total) * 100)))
                return "v\(updateBannerVersion) · 后台下载中 \(pct)%"
            }
            return "v\(updateBannerVersion) · 后台下载中…"
        case .downloaded:
            return "v\(updateBannerVersion) · 已就绪，点此安装"
        case .failed:
            return "v\(updateBannerVersion) · 下载失败，点此重试"
        case .idle:
            return "v\(updateBannerVersion) · 点此查看更新内容"
        }
    }

    /// 不打扰式更新提示卡片（固定在顶栏下方、汇总卡上方，常驻至用户点按）：
    /// 渐变图标块 + 标题/NEW 角标 + 下载状态副标题 + 卡片阴影，点按进更新详情。
    /// 不用悬浮 overlay——之前悬浮实现会盖住月度汇总卡（用户反馈位置不好）。
    private var updateBanner: some View {
        Button {
            withAnimation(.easeIn(duration: 0.2)) { showUpdateBanner = false }
            showUpdateSheet = true
        } label: {
            HStack(spacing: 12) {
                // 渐变图标块
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.aiGradient)
                    Image(systemName: "arrow.down.app.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white)
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("发现新版本")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(HomePalette.ink)
                        Text("NEW")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.expense))
                    }
                    Text(verbatim: updateBannerSubtitle)
                        .font(.system(size: 12))
                        .foregroundColor(HomePalette.secondary)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(HomePalette.secondary.opacity(0.6))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(HomePalette.card)
                    .shadow(color: Color.black.opacity(HomePalette.isDark ? 0.5 : 0.12), radius: 12, x: 0, y: 5)
            )
        }
        .buttonStyle(.plain)
    }

    /// 首拉中（骨架占位态）：真实卡片照常挂载，内容用系统 redacted 灰条代替——
    /// 布局与数据态逐像素一致，数据到达原地变真，不会出现骨架→卡片的高度跳动
    private var firstLoading: Bool { vm.isLoading && !vm.hasLoadedOnce }

    /// 桌面小组件快照同步（预算沿用上次快照值，统计页加载时更新）
    private func syncWidgetSnapshot(expense: Int64, income: Int64) {
        let budgetCents = WidgetDataStore.currentBudgetCents()
        WidgetDataStore.saveSnapshot(expenseCents: expense, incomeCents: income, budgetCents: budgetCents)
    }

    /// 加载失败说明卡（仅无任何数据时显示；有缓存内容时不打扰，重试走下拉刷新）
    private func homeErrorCard(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 26, weight: .medium))
                .foregroundColor(.orange)
                .frame(width: 64, height: 64)
                .background(Color.orange.opacity(0.12))
                .cornerRadius(22)
            Text(message)
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button {
                Task { await vm.load() }
            } label: {
                Text("重试")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 8)
                    .background(Theme.brand)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .background(HomePalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    var body: some View {
        // 首页包在 NavigationView 里：日历页/账单列表页/区间详情页改为**系统原生 push**
        //（NavigationLink 编程式跳转），获得标准视差滑动、边缘阴影与左滑跟手返回。
        // 顶栏用 VStack 放列表上方（不悬浮）：iOS 15 下 safeAreaInset+List 的内容避让不可靠，
        // 汇总卡顶部会被固定栏压住；改为上下结构后列表恒从栏下方开始，栏体不透明观感不变。
        // 顶栏放进 ScrollView 内容里随页滚动：内容超出视口时上滑顶栏先滚走，
        // 滚动停顿后汇总卡顶部恰好停在状态栏下方（不与状态栏/顶栏重叠）；
        // 不用 safeAreaInset 悬浮（iOS 15 下其内容避让不可靠，汇总卡顶部会被压住）。
        NavigationView {
            // 固定顶栏（不随滚动）：与账户页同款结构。顶栏放进滚动内容时，
            // iOS 15 隐藏导航栏会让 ScrollView 丢顶部安全区（顶栏/内容钻进状态栏），
            // 运行时补 inset 的方案在不同时机可能取到 0，不可靠——
            // 固定结构下安全区由系统直接处理，状态栏区域恒有顶栏不透明底盖着
            VStack(spacing: 0) {
                topBar
                // 更新提示：固定在顶栏与滚动区之间（不是悬浮 overlay），始终可见
                // 下载/安装状态，但不会遮挡月度汇总卡；点按进更新弹层后收起。
                if showUpdateBanner {
                    updateBanner
                        .padding(.horizontal, 17)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                ScrollView {
                    VStack(spacing: 0) {
                        // 首页只留总览卡片区：汇总卡 + 快捷操作行 + 日期范围卡。
                    // 账单列表（搜索/日分组/左滑操作）整体移入 BillListPageView，点汇总卡推入。
                    // 用 ScrollView+VStack 自控间距：insetGrouped List 首组顶部有 ~30pt 系统默认
                    // 留白（iOS 15 无 listSectionSpacing，收不掉），导致顶栏与汇总卡间隙过大。
                    VStack(spacing: 0) {
                        // 弱网/故障：无任何数据且有错误时给说明与重试（有缓存内容时不打扰）
                        if !vm.isLoading, vm.transactions.isEmpty, let loadError = vm.error {
                            homeErrorCard(loadError)
                        }
                        summaryCard
                            // 顶部 8 + 顶栏底部 4 = 12pt 紧凑间隙（与卡间距节奏一致）；
                            // 水平 17pt 沿用原 insetGrouped 的系统分组边距
                            .contentShape(Rectangle())
                            // 点汇总卡 → 原生 push 账单列表页（内部的小按钮如隐藏金额/换背景不受影响）
                            .onTapGesture { openListPage() }
                            .padding(.top, 8)
                            .padding(.bottom, 10)
                            // 首拉占位：真实布局 + 灰色占位条（数据到达原地变真，无跳动）
                            .redacted(reason: firstLoading ? .placeholder : [])
                            .allowsHitTesting(!firstLoading)

                        // 快捷操作一行：搜索 / AI 识图 / 语音记账（三等分小卡）
                        // 历史教训：搜索条独占一行 + 两张入口卡再占一行，白占 ~110pt 高度，
                        // 把末尾内容顶出屏幕（用户反馈「看不全」）；合并成一行后整页收进一屏。
                        quickActionRow
                            .padding(.top, 10)

                        periodCard
                            .redacted(reason: firstLoading ? .placeholder : [])
                            .allowsHitTesting(!firstLoading)
                            .padding(.top, 12)

                        // 识图任务卡只在「有任务」时出现：没任务时它只是一张说明卡，
                        // 白占 ~100pt 高度，把下面内容又顶出屏；有任务时才是有用的进度面板。
                        if !taskCenter.tasks.isEmpty {
                            taskOverviewCard
                                .padding(.top, 12)
                        }
                    }
                    // 首拉结束时的 un-redact 用轻动画过渡（布局不变，只有占位条→真内容）
                    .animation(.easeOut(duration: 0.3), value: vm.hasLoadedOnce)
                    .padding(.horizontal, 17)
                    // 末尾留白 = 底栏高度 + 底部安全区 + 呼吸空间 + 悬浮刷新按钮占位。
                    // iOS 15：MainTabView 的 safeAreaInset 穿不透 NavigationView，
                    // 内容末尾必须自行留出底栏高度，否则最后一张卡会被底栏盖住；
                    // 再加上悬浮刷新按钮那一块，避免它压在卡片上点不到
                    .padding(.bottom, tabBarInset + ScreenMetrics.bottomSafeInset + 16 + 54)
                    // 隐藏右侧滚动指示条（iOS 15 上 UIScrollView.appearance 不生效，
                    // 通过 overlay 视图的响应链向上找到所属 UIScrollView 直接关闭）
                    // allowsHitTesting(false)：overlay 视图绝不能参与命中测试，否则页面点不动
                    .overlay(ScrollIndicatorHider().allowsHitTesting(false))
                    // iOS 15 下 ScrollView 不支持 .refreshable（iOS 16+ 才有），
                    // 通过同样的响应链手法给 UIScrollView 挂真 UIRefreshControl
                    .overlay(ScrollRefreshAttacher { await vm.load() }.allowsHitTesting(false))
                }
                }
                // 首页隐藏系统导航栏（自绘顶栏替代）；推入的二级页会自动显示导航栏
                .navigationBarHidden(true)
                // 右下角「手动刷新」大按钮（习惯入口，勿删）：点一下立即与 NAS 同步，
                // 同步中图标旋转并禁用防连点。与右上角「云端状态」小图标分工：
                // 这里是动作（刷新），颜色恒为品牌色；失败状态只由右上角云图标表达
                .overlay(alignment: .bottomTrailing) {
                    if !showListPage && !showCalendar {
                        Button {
                            Task { await vm.syncNow() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(.white)
                                .rotationEffect(.degrees(refreshSpinning ? 360 : 0))
                                .frame(width: 44, height: 44)
                                // 阴影压轻一档：与底栏加号同色的实心圆已经够抢眼，
                                // 投影再重就成了页面上唯一的视觉噪音
                                .background(
                                    Circle()
                                        .fill(Theme.brand)
                                        .shadow(color: Theme.brand.opacity(0.24), radius: 6, x: 0, y: 3)
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(spinActive)
                        .opacity(spinActive ? 0.7 : 1)
                        // 底栏内容高度 + 底部安全区 + 呼吸空间，避免被底栏/Home 指示条遮挡
                        .padding(.trailing, 17)
                        .padding(.bottom, tabBarInset + ScreenMetrics.bottomSafeInset + 14)
                        .transition(.opacity)
                    }
                }
            }
            .refreshable { await vm.load() }
            // 返回首页后复位搜索聚焦标记，下次普通点汇总卡不再弹键盘；
            // 同时清掉筛选态/搜索词，避免"不点清除就一直在"的残留
            .onChange(of: showListPage) { visible in
                if !visible {
                    if vm.isFiltering { vm.clearFilter() }
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            // 编程式导航链接（服务于汇总卡 onTapGesture 与日历选日期后的列表页推入）。
            // 放 overlay 而非 background：iOS 15 上 background 里的 NavigationLink(isActive:)
            // 会偶发卡在“已激活”状态（点击手势正常但页面不 push），overlay 参与正常视图层级更可靠。
            // 搜索框/区间行入口已改为内联 NavigationLink，不依赖这里。
            .overlay(
                VStack {
                    NavigationLink(
                        destination: CalendarPageView(vm: calendarVM) { date in
                            // 选定日期：pop 日历页，落定后再 push 账单列表页看当日账单
                            vm.selectDay(date)
                            showCalendar = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                showListPage = true
                            }
                        },
                        isActive: $showCalendar
                    ) { EmptyView() }

                    NavigationLink(
                        destination: BillListPageView(vm: vm, onEdit: { tx in
                            editing = tx
                        }, onDuplicate: { tx in
                            duplicating = tx
                        }, onDetail: { tx in
                            detail = tx
                        }),
                        isActive: $showListPage
                    ) { EmptyView() }
                }
            )
        }
        .navigationViewStyle(.stack)
        .onChange(of: updateStore.result) { r in
            guard case .updateAvailable(_, let latest, _, _) = r else { return }
            // 同一版本只提醒一次（跨启动持久化），防止启动检查/手动检查/二次进入重复推送
            guard UserDefaults.standard.string(forKey: Self.updateNotifiedVersionKey) != latest else { return }
            UserDefaults.standard.set(latest, forKey: Self.updateNotifiedVersionKey)
            updateBannerVersion = latest
            withAnimation(.spring(response: 0.4, dampingFraction: 0.78)) { showUpdateBanner = true }
        }
        .task(id: showUpdateBanner) {
            // 不再 5 秒自动淡出：后台自动下载是否生效、包有没有下好，全靠这条横幅传达，
            // 一闪而过等于没提示（用户反馈"打开后还是干等下载"）。改为常驻，
            // 用户点按进更新弹层时 showUpdateBanner 置 false 自然收起；
            // 同版本持久化只提醒一次，不会每次启动反复打扰。
            _ = showUpdateBanner
        }
        .sheet(isPresented: $showUpdateSheet) {
            UpdateResultSheet(updateStore: updateStore)
        }
        // AI 识图直连流程：点入口直接拉起相册，选完图进识别页，关闭后安排一次后台同步
        .modifier(AIReceiptFlowModifier(flow: aiFlow, onReceiptDismiss: {
            vm.scheduleAutoSync()
        }))
        // 语音记账流程：语音页解析成功 → 结果确认页，关闭后安排一次后台同步
        .modifier(AIVoiceFlowModifier(flow: voiceFlow, onResultsDismiss: {
            vm.scheduleAutoSync()
        }))
        .sheet(isPresented: $showBackgroundSheet) {
            NavigationView {
                HomeBackgroundSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("完成") { showBackgroundSheet = false }
                        }
                    }
            }
        }
        .sheet(item: $editing, onDismiss: {
            // 编辑保存后：5 秒防抖同步（本地优先，不再关闭即全量拉云端）
            vm.scheduleAutoSync()
        }) { tx in
            TransactionEditView(transaction: tx, mode: .edit)
        }
        .sheet(item: $duplicating, onDismiss: {
            // 复制落库后：5 秒防抖同步
            vm.scheduleAutoSync()
        }) { tx in
            TransactionEditView(transaction: tx, mode: .duplicate)
        }
        .sheet(item: $detail, onDismiss: {
            // 从详情页内部编辑/复制后，关闭详情时安排同步
            vm.scheduleAutoSync()
        }) { tx in
            TransactionDetailView(transaction: tx, onChanged: {
                vm.scheduleAutoSync()
            })
        }
        .task {
            // 服务器特性开关 / 背景图同步都走网络，与首页数据并行：
            // 本地账本不依赖它们，首页先用本机副本渲染，不再被 server_settings
            // 的重试（最长 ~27s）卡在骨架屏
            async let settingsReady: Void = ServerSettings.shared.loadIfNeeded()
            async let bgSync: Void = HomeBackground.syncFromCloud()
            await vm.load()
            // 首屏账单数据就绪（用户体验意义上的「可用」时刻）
            StartupMetrics.shared.markOnce("home-data")
            // 空闲预热：把当前周期统计写入磁盘缓存，首次切统计 Tab 命中缓存秒开
            Task.detached(priority: .utility) {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await StatisticsViewModel.prefetchCurrentPeriodStatsCache()
            }
            syncWidgetSnapshot(expense: vm.monthExpenseCents, income: vm.monthIncomeCents)
            await bgSync
            await settingsReady
        }
        .onReceive(NotificationCenter.default.publisher(for: .homeBackgroundChanged)) { _ in
            // 切背景图后刷新汇总卡底图
            backgroundToken = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .transactionsChanged)) { note in
            // 任何入口落库/删除交易（加号、识图批量、语音、再记）：
            // 带新增交易时先按本机副本立即渲染（本地优先），再统一 5 秒防抖后同步一次；
            // 编辑（edited 标记）只重渲染列表不做汇总乐观累加；不带数据（删除）则只安排同步
            let added = note.userInfo?[Notification.Name.transactionsChangedAddedKey] as? [Transaction] ?? []
            let isEdit = (note.userInfo?[Notification.Name.transactionsChangedEditedKey] as? Bool) ?? false
            vm.handleTransactionsChanged(added: added, isEdit: isEdit)
        }
        // 回前台：本机副本先顶上；距上次同步超过 60 秒才补一次后台刷新
        .onChange(of: scenePhase) { phase in
            guard phase == .active, vm.hasLoadedOnce else { return }
            if let last = LocalLedgerStore.shared.lastSyncAt,
               Date().timeIntervalSince(last) > 60 {
                vm.scheduleAutoSync(after: 1)
            }
        }
        // 跨 Tab 跳转：统计页「查看账单明细」等 → 应用筛选并原生 push 账单列表页
        .onChange(of: router.pendingTransactionFilter) { request in
            guard let request = request else { return }
            vm.applyFilterRequest(request)
            router.pendingTransactionFilter = nil
            openListPage()
        }
    }

    /// 极简顶部工具行：月份切换 + 搜索/清筛选 + 列表·日历切换 + 筛选 + 新增。
    /// 用 `overlay` 悬浮在列表之上（透明底、无导航栏），与 Web 的无导航栏观感一致。
    private var topBar: some View {
        HStack(spacing: 10) {
            // 月份切换胶囊：左箭头 · 月份 · 右箭头
            HStack(spacing: 14) {
                Button { vm.shiftMonth(by: -1) } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.plain)

                Text(verbatim: "\(vm.year)年\(vm.month)月")
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .frame(minWidth: 78)

                Button { vm.shiftMonth(by: 1) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.plain)
            }
            .foregroundColor(HomePalette.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            // 胶囊底改用卡片白 + 发丝描边：与下方卡片同一套视觉语言
            //（毛玻璃在浅灰页面底上发灰显脏，跟白色卡片不是一家）
            .background(HomePalette.card)
            .clipShape(Capsule())
            .overlay(
                Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )

            Spacer()

            // 右侧图标组：识图任务 + 同步 + 日历（筛选/搜索入口已移入账单列表页；加号与底栏重复也移除）
            HStack(spacing: 6) {
                taskBarButton
                syncBarButton
                iconBarButton(
                    icon: "fn-calendar",
                    active: showCalendar
                ) {
                    showCalendar = true
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
        // 固定顶栏背景：与页面同底色并延伸进状态栏区域，底部一条细分隔线
        .background(
            VStack(spacing: 0) {
                Color(.systemGroupedBackground)
                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 0.5)
            }
            .ignoresSafeArea(edges: .top)
        )
    }

    /// 顶部「识图任务」入口：有排队/识别中任务时高亮并显示数量角标
    private var taskBarButton: some View {
        Button {
            taskCenter.openList()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image.homeIcon("fn-ai-scan", size: 18)
                    .foregroundColor(taskCenter.activeCount > 0 ? Theme.brand : HomePalette.ink)
                    .frame(width: 34, height: 34)
                    .background(
                        // 圆角方块（与卡片圆角同一家族），不用圆形：
                        // 圆形按钮套圆形图标在顶栏一排里显得散、像拼凑
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(taskCenter.activeCount > 0 ? Theme.brand.opacity(0.14) : Color.primary.opacity(0.05))
                    )
                if taskCenter.activeCount > 0 {
                    Text("\(taskCenter.activeCount)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Capsule().fill(Theme.expense))
                        .offset(x: 5, y: -3)
                }
            }
        }
        .buttonStyle(.plain)
    }

    /// 顶部工具行的单个胶囊图标按钮
    private func iconBarButton(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // 自绘矢量图标，18pt（原 SF 15pt 字号字形约 13pt，此处墨迹 14.1pt，视觉持平）
            Image.homeIcon(icon, size: 18)
                .foregroundColor(active ? Theme.brand : HomePalette.ink)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(active ? Theme.brand.opacity(0.14) : Color.primary.opacity(0.05))
                )
        }
        .buttonStyle(.plain)
    }

    /// 右上角「云端同步状态」指示按钮：与右下角手动刷新明确分工——
    /// 这里表达的是「手机与 NAS 的数据是否对上了」，不是刷新动作：
    ///   云+对勾 = 上次同步成功；云+感叹号 = 上次失败（展示的是本机旧数据）；
    ///   循环箭头旋转 = 正在同步；裸云 = 还没同步过。
    /// 点一下也能立即同步（等同手动刷新），但视觉上刻意做成「状态」而非「按钮」
    private var syncBarButton: some View {
        Button {
            Task { await vm.syncNow() }
        } label: {
            // 三个静态态走自绘云；「同步中」保留系统循环箭头（规格 §4 例外 E1-a）。
            // 理由：旋转动画要求图形旋转对称，云形不满足——整体旋转会让云歪着扭一圈；
            // 而循环箭头本身旋转对称，转动即是语义，是全平台最强的「进行中」信号。
            Group {
                if let asset = syncStatusAssetName {
                    Image.homeIcon(asset, size: 18)
                } else {
                    // 只有循环箭头需要转，云图标静止（旋转已从外层移进本分支，
                    // 避免同步结束时云跟着回转 360°）
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 16, weight: .medium))
                        .rotationEffect(.degrees(refreshSpinning ? 360 : 0))
                }
            }
            .foregroundColor(syncTint)
            .frame(width: 34, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(spinActive
                          ? Theme.brand.opacity(0.14)
                          : (vm.syncFailed ? Color.orange.opacity(0.16) : Color.primary.opacity(0.05)))
            )
        }
        .buttonStyle(.plain)
        .disabled(spinActive)
        .onAppear { updateSpin() }
        .onChange(of: vm.isSyncing) { _ in updateSpin() }
        .onChange(of: vm.isLoading) { _ in updateSpin() }
    }

    /// 云端同步状态图标名（自绘三态）。返回 nil = 同步中，由系统旋转箭头接管
    private var syncStatusAssetName: String? {
        if spinActive { return nil }
        if vm.syncFailed { return "sync-cloud-alert" }
        if LocalLedgerStore.shared.lastSyncAt == nil { return "sync-cloud" }
        return "sync-cloud-check"
    }

    private var syncTint: Color {
        if spinActive { return Theme.brand }
        return vm.syncFailed ? .orange : HomePalette.ink
    }

    /// 同步按钮是否处于「工作中」（首拉或后台同步都算）
    private var spinActive: Bool { vm.isSyncing || vm.isLoading }

    /// 旋转动画：同步期间持续转圈，结束轻轻停住（参考原悬浮刷新按钮）
    private func updateSpin() {
        if spinActive {
            refreshSpinning = false
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                refreshSpinning = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.2)) { refreshSpinning = false }
        }
    }

    /// 快捷操作行：搜索 / AI 识图 / 语音记账，三等分小卡并排一行。
    /// 历史教训：搜索条独占一行 + 两张入口卡再占一行，白占 ~110pt 高度，
    /// 把末尾内容顶出屏幕（用户反馈「看不全」）；合并成一行后整页收进一屏。
    private var quickActionRow: some View {
        HStack(spacing: 10) {
            // 搜索：推入账单列表页并自动聚焦搜索框，不直接在首页输入。
            // 用内联 NavigationLink 直接 push，不再走 Button+隐藏 isActive 链接
            // （该写法在 iOS 15 会卡在“已激活”状态，点击手势正常但页面推不进——
            // 同区间行/年度分析入口修复）。
            NavigationLink(destination: BillListPageView(vm: vm,
                onEdit: { editing = $0 },
                onDuplicate: { duplicating = $0 },
                onDetail: { detail = $0 },
                focusSearchOnAppear: true)) {
                quickActionTile(title: "搜索", icon: "fn-search")
            }
            .buttonStyle(.plain)

            // AI 识图/语音入口常驻：不再依赖 server_settings 开关门控——
            // 开关拉取失败（隧道未就绪等）会导致入口整场消失，反复修不好；
            // 后端未开启时点进去会收到明确报错，比入口凭空消失更可理解。
            Button {
                taskCenter.pickAndEnqueue()
            } label: {
                quickActionTile(title: "AI 识图", icon: "fn-ai-scan")
            }
            .buttonStyle(.plain)

            Button {
                voiceFlow.start()
            } label: {
                quickActionTile(title: "语音记账", icon: "fn-voice")
            }
            .buttonStyle(.plain)
        }
    }

    /// 首页「识图任务」卡片：仅在「有任务」时显示（首页 body 处加了条件），
    /// 展示任务列表入口与最近任务进度，避免入口太隐蔽
    private var taskOverviewCard: some View {
        Button {
            taskCenter.openList()
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image.homeIcon("fn-ai-scan", size: 16)
                        .foregroundColor(Theme.brand)
                    Text("识图任务")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(HomePalette.ink)
                    if taskCenter.activeCount > 0 {
                        Text("\(taskCenter.activeCount) 个识别中")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Theme.brand)
                    }
                    Spacer(minLength: 0)
                    Text("查看全部")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                }

                // 这张卡只在「有任务」时渲染（首页 body 处已加条件），
                // 无任务时的空态说明整段省掉——它只是说明，白占一张卡的高度
                ForEach(Array(taskCenter.tasks.prefix(2)), id: \.taskId) { task in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(taskColor(task))
                            .frame(width: 7, height: 7)
                        Text(taskSourceTitle(task.source))
                            .font(.system(size: 12))
                            .foregroundColor(HomePalette.ink)
                        Spacer(minLength: 0)
                        if task.isActive {
                            ProgressView(value: Double(task.progress), total: 100)
                                .progressViewStyle(.linear)
                                .tint(Theme.brand)
                                .frame(width: 72)
                            Text("\(task.progress)%")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundColor(Theme.brand)
                                .frame(width: 34, alignment: .trailing)
                        } else if task.isCompleted {
                            let imported = taskCenter.importedCount(for: task.taskId)
                            if imported > 0 {
                                Text("已自动入账 \(imported) 笔")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(Theme.brand)
                            } else if taskCenter.isAutoImporting(task.taskId) {
                                Text("自动入账中…")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(Theme.brand)
                            } else {
                                Text("已识别 \(task.transactionCount ?? task.transactions?.count ?? 0) 笔")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(Theme.brand)
                            }
                        } else {
                            Text("识别失败")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(Theme.expense)
                        }
                    }
                    }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HomePalette.card)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func taskColor(_ task: RecognitionTask) -> Color {
        if task.isCompleted { return Theme.brand }
        if task.isFailed { return Theme.expense }
        return .orange
    }

    private func taskSourceTitle(_ source: String?) -> String {
        switch source {
        case "screenshot": return "截图自动识图"
        case "share": return "分享识图"
        default: return "手动识图"
        }
    }

    /// 快捷操作小卡：图标徽章 + 标题同行，三等分宽度共用一张卡底
    private func quickActionTile(title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            // 自绘矢量图标 16pt 落在 26pt 徽章内（徽章留白 5pt 四边）
            Image.homeIcon(icon, size: 16)
                .foregroundColor(Theme.brand)
                .frame(width: 26, height: 26)
                .background(Theme.brand.opacity(0.13))
                .cornerRadius(8)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(HomePalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(HomePalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
    }

    // MARK: - 汇总卡（对齐 Web `.home-summary-card`）
    /// 两段：① 月份+支出徽标+隐藏金额开关 ② 大金额 + 当月收入/月结余。
    /// 净资产/总资产/总负债概览已按需求移除（账户页仍有完整净资产卡）。
    /// 设置背景图后转为白字 + 投影（对应 Web 的 `.has-bg`）。
    private var summaryCard: some View {
        // 依赖 backgroundToken：用户更换/移除背景图后触发重建
        _ = backgroundToken
        let bgSource = HomeBackground.source
        let hasBG: Bool = {
            if case .none = bgSource { return false }
            return true
        }()
        // 有背景图时统一走白色系
        let primaryText: Color = hasBG ? .white : HomePalette.ink
        let secondaryText: Color = hasBG ? Color.white.opacity(0.9) : HomePalette.secondary
        let balance = vm.monthNetCents

        return VStack(alignment: .leading, spacing: 0) {
            // ① 月份 + 支出徽标 + 隐藏金额开关
            // trailing 32：给右上角悬浮的「换背景图」按钮（30×30、距边 12，占 12~42pt）让位，
            // 否则行尾的眼睛按钮会被它整个盖住（点不到也看不见）
            HStack(spacing: 8) {
                Text(vm.summaryMonthTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(primaryText)
                // 「支出」徽标：白底 + 支出红字（图片卡上也一眼分得清收支）
                // 文字固定用亮色模式的 #D0443F：白底上若用暗色模式的浅红会糊成一片
                Text("支出")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(hasBG ? Color(hex: "#D0443F") : HomePalette.expense)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(hasBG ? Color.white.opacity(0.92) : HomePalette.expenseBg)
                    .cornerRadius(7)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { vm.hideAmounts.toggle() }
                } label: {
                    // 自绘眼睛 18pt：睁眼=实心瞳孔 + 线性眼睑；闭眼=眼睑在斜线处真断开
                    // 底板与右上角「换背景图」按钮同款（30×30 深色圆角方块），两枚成对不打架
                    Image.homeIcon(vm.hideAmounts ? "card-eye-off" : "card-eye", size: 18)
                        .foregroundColor(.white.opacity(0.92))
                        .frame(width: 30, height: 30)
                        .background(Color.black.opacity(0.28))
                        .cornerRadius(8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            // trailing 48：给右上角悬浮的「换背景图」按钮（30×30、距边 12，占 12~42pt）让位，
            // 否则行尾的眼睛按钮会被它整个盖住（点不到也看不见）
            .padding(.trailing, 48)
            .padding(.bottom, 4)

            // 大支出金额（数字滚动动画：首拉/切月时从旧值平滑滚到新值）
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TweenAmountText(cents: vm.monthExpenseCents,
                                hidden: vm.hideAmounts, mask: "＊＊＊＊")
                    .font(.system(size: 26, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(primaryText)
                    .minimumScaleFactor(0.55)
                    .lineLimit(1)
                    .modifier(HomeShadow(active: hasBG))
            }
            .padding(.bottom, 8)

            // ③ 当月收入 · 月结余
            HStack(alignment: .top, spacing: 0) {
                metricCell(
                    label: "当月收入",
                    cents: vm.monthIncomeCents,
                    valueColor: hasBG ? .white : HomePalette.income,
                    labelColor: secondaryText,
                    shadow: hasBG
                )
                Rectangle()
                    .fill(hasBG ? Color.white.opacity(0.28) : HomePalette.divider)
                    .frame(width: 1)
                    .padding(.trailing, 16)
                metricCell(
                    label: "月结余",
                    cents: balance,
                    valueColor: hasBG ? .white : (balance >= 0 ? HomePalette.income : HomePalette.expense),
                    labelColor: secondaryText,
                    shadow: hasBG
                )
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                HomePalette.card
                switch bgSource {
                case .remote(let url):
                    CachedAsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.clear
                    }
                    // 图片上压一层「上深下浅」的中性渐变蒙层（不是主色渐变，保持「原图 + 白字」观感）：
                    // 海面/天空这类亮部用平铺黑纱压不住，白字会糊在亮处糊成一片；
                    // 渐变让标题行（靠上）最清晰、金额行次之、底部指标行最弱
                    LinearGradient(
                        colors: [Color.black.opacity(0.34), Color.black.opacity(0.12)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                case .preset(let preset):
                    // 内置预设自设计为白字可读，不再叠加压暗蒙层
                    PresetBackgroundView(preset: preset)
                case .none:
                    EmptyView()
                }
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(alignment: .topTrailing) {
            // 换背景图入口（对应 Web 的 `.home-card-gallery-btn`：30×30、圆角 8）
            Button { showBackgroundSheet = true } label: {
                // 自绘相框 19pt（等效原 SF 17pt 字形约 15pt），30×30 按钮内居中
                Image.homeIcon("fn-photo", size: 19)
                    .foregroundColor(hasBG ? Color.white.opacity(0.85) : Color.black.opacity(0.35))
                    .frame(width: 30, height: 30)
                    .background(hasBG ? Color.black.opacity(0.30) : Color.black.opacity(0.04))
                    .cornerRadius(8)
            }
            .buttonStyle(.plain)
            .padding(12)
        }
        .shadow(color: Color.black.opacity(HomePalette.isDark ? 0.32 : 0.06), radius: 8, x: 0, y: 2)
    }

    /// 汇总卡底部指标单元（12pt 标签 / 15pt semibold 数值，与区间行金额同规格）；
    /// 数值走 TweenAmountText 数字滚动，隐藏金额时显示掩码
    private func metricCell(label: String, cents: Int64,
                            valueColor: Color, labelColor: Color, shadow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(labelColor)
                .modifier(HomeShadow(active: shadow))
            TweenAmountText(cents: cents, hidden: vm.hideAmounts)
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .modifier(HomeShadow(active: shadow))
        }
        .padding(.trailing, 16)
    }

    // MARK: - 日期范围卡（6 区间）
    /// 每行：彩色图标徽章 + 标题/日期副标题 + 右侧收入/支出双金额；点击按该区间筛选账单
    private var periodCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(OverviewPeriod.allCases.enumerated()), id: \.element.id) { idx, period in
                // 区间入口直接携带 NavigationLink，由系统接管 push。
                // 不再用 Button 改 detailContext + 隐藏 isActive 链接：该写法在 iOS 15
                // 会偶发状态卡住，之后每次点击都只有手势日志、没有导航（同年度分析入口修复）。
                if let range = vm.ranges[period] {
                    NavigationLink(destination: RangeDetailView(
                        context: RangeDetailContext(period: period, range: range),
                        mainVM: vm
                    )) {
                        periodRow(period)
                    }
                    .buttonStyle(.plain)
                } else {
                    periodRow(period)
                }
                if idx < OverviewPeriod.allCases.count - 1 {
                    // 52 = 行左 padding 14 + 图标 28 + 间距 10，分隔线与标题文字左缘对齐
                    Divider().padding(.leading, 52)
                }
            }
        }
        .background(HomePalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        // 卡片阴影统一走设计令牌（0 2px 8px / 6%），与汇总卡同一档，不一卡一个样
        .shadow(color: Color.black.opacity(HomePalette.isDark ? 0.32 : 0.06), radius: 8, x: 0, y: 2)
    }

    private func periodRow(_ period: OverviewPeriod) -> some View {
        HStack(spacing: 10) {
            Image(systemName: period.icon)
                .font(.system(size: 15))
                .foregroundColor(period.color)
                .frame(width: 28, height: 28)
                .background(period.color.opacity(0.14))
                .cornerRadius(9)

            VStack(alignment: .leading, spacing: 2) {
                Text(period.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(HomePalette.ink)
                Text(verbatim: vm.rangeSubtitle(period))
                    .font(.system(size: 12))
                    .foregroundColor(HomePalette.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            // 右侧收支金额：收入只在有数时显示（大多数日子/区间收入为 0，常驻没有信息量）；
            // 支出常驻（0 也传达「没花」状态）。与汇总卡指标同规格（15 semibold 等宽数字），数字滚动动画
            VStack(alignment: .trailing, spacing: 2) {
                if vm.income(for: period) > 0 {
                    TweenAmountText(cents: vm.income(for: period), hidden: vm.hideAmounts)
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(HomePalette.income)
                        .lineLimit(1)
                }
                TweenAmountText(cents: vm.expense(for: period), hidden: vm.hideAmounts)
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(HomePalette.expense)
                    .lineLimit(1)
            }
            .minimumScaleFactor(0.7)

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(.tertiaryLabel))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        // 「今天」行淡高亮：一眼知道当前落在哪个区间（每天最常点它）
        .background(period == .today ? Theme.brand.opacity(0.06) : Color.clear)
        .contentShape(Rectangle())
    }

    static func dayLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "今天" }
        if cal.isDateInYesterday(d) { return "昨天" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        // 跨年的老账单补上年份（当年省略，避免每行冗长）
        if cal.component(.year, from: d) != cal.component(.year, from: Date()) {
            f.dateFormat = "yyyy年M月d日 EEEE"
        } else {
            f.dateFormat = "M月d日 EEEE"
        }
        return f.string(from: d)
    }

    /// 行内短日期（金额排序平铺时用）：今天/昨天，当年省年份
    static func shortDayLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "今天" }
        if cal.isDateInYesterday(d) { return "昨天" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        if cal.component(.year, from: d) != cal.component(.year, from: Date()) {
            f.dateFormat = "yyyy/M/d"
        } else {
            f.dateFormat = "M/d"
        }
        return f.string(from: d)
    }
}

// MARK: - 滚动指示条隐藏（iOS 15 兼容）
/// iOS 15 上 `UIScrollView.appearance().shows*ScrollIndicator = false` 对 SwiftUI 的
/// ScrollView 不生效（系统在创建时未走 appearance 代理），且 `.scrollIndicators(.hidden)`
/// 要 iOS 16+。这里把一个透明 UIView 放进滚动内容内部，经响应链向上找到所属
/// UIScrollView 直接关掉指示条——该属性一旦置 false 即持续生效，无需反复刷新。
/// 注意必须放在滚动内容**内部**（overlay 在内容上而非 ScrollView 外层），
/// 否则响应链不经过 UIScrollView。
private struct ScrollIndicatorHider: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // SwiftUI 可能在任意 body 重绘/结构变化时重建底层 UIScrollView，
        // 指示条随新实例回归——做几个延时重试覆盖重建窗口期
        for delay in [0, 0.3, 1.0, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                Self.hideIndicators(from: uiView)
            }
        }
    }

    static func hideIndicators(from view: UIView) {
        // 沿响应链向上把沿途**所有** UIScrollView 的指示条都关掉再停（首个命中的
        // 可能是重建后的实例，也可能是内层滚动视图；走到 UIWindow 为止）
        var responder: UIResponder? = view
        while let next = responder?.next {
            if let scrollView = next as? UIScrollView {
                scrollView.showsVerticalScrollIndicator = false
                scrollView.showsHorizontalScrollIndicator = false
            }
            if next is UIWindow { break }
            responder = next
        }
    }
}

/// iOS 15 的 ScrollView 下拉刷新补丁：`.refreshable` 在 iOS 15 只对 List 生效，
/// ScrollView 要 iOS 16+ 才原生支持。此视图作为滚动内容的 overlay，沿响应链找到
/// 所属 UIScrollView 后挂一个真 UIRefreshControl（UIScroll 挂 UIRefreshControl
/// 自 iOS 10 起实测稳定）。iOS 16+ 直接交给系统 `.refreshable`，不做任何事，避免双刷新控件。
/// 同样必须放在滚动内容**内部**（overlay 在内容上而非 ScrollView 外层），响应链才经过 UIScrollView。
/// （模块内可见：AccountsView 的 ScrollView 列表同样使用）
struct ScrollRefreshAttacher: UIViewRepresentable {
    let onRefresh: () async -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let action = onRefresh
        DispatchQueue.main.async { Self.attach(from: uiView, onRefresh: action) }
    }

    static func attach(from view: UIView, onRefresh: @escaping () async -> Void) {
        if #available(iOS 16.0, *) { return }
        var responder: UIResponder? = view
        while let next = responder?.next {
            if let scrollView = next as? UIScrollView {
                if let box = objc_getAssociatedObject(scrollView, &ScrollRefreshAttacher.associatedKey) as? RefreshBox {
                    box.onRefresh = onRefresh
                } else {
                    let box = RefreshBox(scrollView: scrollView, onRefresh: onRefresh)
                    objc_setAssociatedObject(scrollView, &ScrollRefreshAttacher.associatedKey, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                }
                return
            }
            responder = next
        }
    }

    private static var associatedKey: UInt8 = 0

    /// 持有 UIRefreshControl 与回调；关联到 scrollView 上保活
    private final class RefreshBox: NSObject {
        private weak var scrollView: UIScrollView?
        private let control = UIRefreshControl()
        var onRefresh: () async -> Void

        init(scrollView: UIScrollView, onRefresh: @escaping () async -> Void) {
            self.scrollView = scrollView
            self.onRefresh = onRefresh
            super.init()
            control.addTarget(self, action: #selector(pullTriggered), for: .valueChanged)
            scrollView.addSubview(control)
        }

        @objc private func pullTriggered() {
            // Tint 与页面浅色背景协调
            control.tintColor = .secondaryLabel
            let action = onRefresh
            Task { @MainActor in
                await action()
                self.control.endRefreshing()
            }
        }
    }
}

// MARK: - 账单列表独立页（点击首页汇总卡从右侧滑入）
/// 承载原首页的交易列表：搜索 / 加载与空态 / 日分组 / 左滑编辑删除；
/// 筛选面板与搜索框也收在该页（首页只留总览卡片）。
/// 通过 NavigationLink 原生 push 进入，导航栏由系统提供（左滑跟手返回）。
/// 账单列表二级页（首页与统计页共用）：统计页排行/总览点击后在本 Tab 内原生 push，
/// 返回即回统计页（对齐 Web：/transaction/list 推在 /statistic/transaction 页栈上）
struct BillListPageView: View {
    @ObservedObject var vm: TransactionsViewModel
    let onEdit: (Transaction) -> Void
    let onDuplicate: (Transaction) -> Void
    let onDetail: (Transaction) -> Void
    /// 从首页搜索入口进入时自动聚焦搜索框并弹键盘
    var focusSearchOnAppear: Bool = false
    @State private var showFilter = false
    @FocusState private var searchFieldFocused: Bool

    /// 切换排序：与筛选面板里的 Picker 共用同一份 filter 状态
    private func applySort(by field: String, order: String) {
        guard vm.filter.sortBy != field || vm.filter.sortOrder != order else { return }

        var newFilter = vm.filter
        newFilter.sortBy = field
        newFilter.sortOrder = order
        vm.applyFilter(newFilter)
    }

    /// 排序菜单项：当前生效项带对勾
    @ViewBuilder
    private func sortMenuItem(title: String, field: String, order: String) -> some View {
        Button {
            applySort(by: field, order: order)
        } label: {
            if vm.filter.sortBy == field && vm.filter.sortOrder == order {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    // 按日分组改用 vm.groupedByDay（缓存，见 TransactionsViewModel.rebuildGrouping）

    var body: some View {
        ZStack(alignment: .top) {
            Color(.systemGroupedBackground).ignoresSafeArea()
            List {
                // 搜索框（对齐 Web 的描述/金额关键字搜索，防抖；胶囊样式）
                Section {
                    HStack(spacing: 8) {
                        if vm.isSearching {
                            ProgressView()
                                .scaleEffect(0.65)
                                .frame(width: 20, height: 20)
                        } else {
                            Image.homeIcon("fn-search", size: 20).foregroundColor(.secondary)
                        }
                        TextField("搜索备注 / 金额 / 分类 / 账户", text: $vm.searchKeyword)
                            .textFieldStyle(.plain)
                            .focused($searchFieldFocused)
                            .onChange(of: vm.searchKeyword) { _ in vm.scheduleSearch() }
                        if !vm.searchKeyword.isEmpty {
                            Button { vm.searchKeyword = ""; vm.scheduleSearch() } label: {
                                Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        // 筛选面板入口：收在搜索框行内，不占导航栏
                        Button {
                            showFilter = true
                        } label: {
                            Image(systemName: vm.filter.isActive
                                    ? "line.3.horizontal.decrease.circle.fill"
                                    : "line.3.horizontal.decrease.circle")
                                .foregroundColor(vm.filter.isActive ? Theme.brand : .secondary)
                        }
                        .buttonStyle(.plain)
                        // 排序快捷入口：金额/时间排序一步切换，不用点进筛选面板
                        Menu {
                            sortMenuItem(title: "默认排序", field: "", order: "desc")
                            sortMenuItem(title: "时间倒序", field: "time", order: "desc")
                            sortMenuItem(title: "金额从高到低", field: "amount", order: "desc")
                            sortMenuItem(title: "金额从低到高", field: "amount", order: "asc")
                        } label: {
                            Image(systemName: vm.filter.sortBy.isEmpty
                                    ? "arrow.up.arrow.down.circle"
                                    : "arrow.up.arrow.down.circle.fill")
                                .foregroundColor(vm.filter.sortBy.isEmpty ? .secondary : Theme.brand)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("排序")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(HomePalette.card)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .onAppear {
                        // 首页搜索入口进来时直接聚焦弹键盘。
                        // iOS 15 push 转场未完成时设置 FocusState 会被静默丢弃（键盘弹不出），
                        // 延迟到转场结束后聚焦；0.4s 后读回焦点状态，没成再补一发
                        guard focusSearchOnAppear else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            searchFieldFocused = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                if !searchFieldFocused {
                                    searchFieldFocused = true
                                }
                            }
                        }
                    }
                    // 隐藏 List 右侧滚动指示条（同首页，响应链方案）
                    .overlay(ScrollIndicatorHider().allowsHitTesting(false))
                    // 检索态：显示匹配总数（全库范围）；仍有更多时引导下滑
                    if vm.isFiltering, let total = vm.totalCount {
                        Text(verbatim: vm.hasMore
                             ? "已显示 \(vm.transactions.count) / 共 \(total) 条，下滑继续加载"
                             : "共 \(total) 条结果")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }

                if vm.isLoading && vm.transactions.isEmpty {
                    Section {
                        HStack { Spacer(); ProgressView(); Spacer() }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                } else if !vm.isLoading && vm.transactions.isEmpty && vm.error != nil {
                    // 加载失败 ≠ 没有账单：给出原因与重试
                    Section {
                        VStack(spacing: 12) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.system(size: 26, weight: .medium))
                                .foregroundColor(.orange)
                                .frame(width: 64, height: 64)
                                .background(Color.orange.opacity(0.12))
                                .cornerRadius(22)
                            Text(vm.error ?? "")
                                .font(.footnote).foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                Task { await vm.load() }
                            } label: {
                                Text("重试")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 22).padding(.vertical, 8)
                                    .background(Theme.brand)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                } else if !vm.isLoading && vm.transactions.isEmpty {
                    Section {
                        VStack(spacing: 12) {
                            Image(systemName: "tray")
                                .font(.system(size: 26, weight: .medium))
                                .foregroundColor(.secondary)
                                .frame(width: 64, height: 64)
                                .background(Color(.secondarySystemFill))
                                .cornerRadius(22)
                            Text(vm.isFiltering ? "没有符合条件的账单" : "本月还没有账单")
                                .font(.subheadline).foregroundColor(.secondary)
                            if vm.isFiltering {
                                Button("清除筛选") { vm.clearFilter() }.font(.footnote)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }

                // 保序分组下同一日期可能出现多个分组（相关性置顶组 + 时间倒序组），
                // 不能用 \.date 作身份；也不能用数组下标——删一行后后面所有分组的
                // 身份全变，List 做不了差量动画（左滑删除后整列表生硬重排）。
                // 折中：日期 + 组内首笔交易 id 作稳定身份，删除其他行时身份不变
                ForEach(vm.groupedByDay, id: \.listIdentity) { group in
                    Section(header: dayHeader(group.date, items: group.items)) {
                        ForEach(group.items) { tx in
                            TransactionRow(tx: tx, lookup: vm.rowLookup)
                                .contentShape(Rectangle())
                                .onTapGesture { onDetail(tx) }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        Task { await vm.delete(tx) }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    Button {
                                        onEdit(tx)
                                    } label: {
                                        Label("编辑", systemImage: "pencil")
                                    }
                                    .tint(Theme.brand)
                                    Button {
                                        onDuplicate(tx)
                                    } label: {
                                        Label("复制", systemImage: "doc.on.doc")
                                    }
                                    .tint(.indigo)
                                }
                        }
                    }
                }
                // 检索态加载更多：滚动到底自动续拉（游标分页），保证「全部搜」语义
                if vm.hasMore && !vm.transactions.isEmpty {
                    Section {
                        HStack(spacing: 8) {
                            Spacer()
                            ProgressView()
                            Text("正在加载更多…").font(.footnote).foregroundColor(.secondary)
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .onAppear { Task { await vm.loadMore() } }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, 0)
            // 搜索结果/删除等变更：整列表内容淡入过渡（id 变化驱动的差量动画已就位）
            .animation(.easeOut(duration: 0.2), value: vm.groupedByDay.map { $0.id })
            .refreshable { await vm.load() }
        }
        .navigationTitle(vm.isFiltering ? "已筛选账单" : "账单明细")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
        .chineseBackButton()
        // 顶部不放常驻按钮：清除筛选只在空态出现，筛选入口收进搜索框右侧漏斗
        .sheet(isPresented: $showFilter) {
            TransactionFilterSheet(
                filter: vm.filter,
                accounts: vm.accounts,
                categories: vm.categoriesForFilter,
                onApply: { vm.applyFilter($0) }
            )
        }
        .onDisappear {
            // 离开列表页（返回首页/统计页）时清掉筛选与搜索词：
            // 原来只在汇总卡编程式 push（showListPage）返回时清理，走首页搜索框的
            // NavigationLink 返回后搜索词会残留，下次再点搜索框旧金额还在输入框里
            if vm.isFiltering { vm.clearFilter() }
        }
    }

    /// 日分组头：日期 + 当日支出/收入合计（对齐 Web 的当日合计）
    private func dayHeader(_ date: Date, items: [Transaction]) -> some View {
        let exp = vm.dayExpense(items)
        let inc = vm.dayIncome(items)
        return HStack(spacing: 0) {
            Text(TransactionsView.dayLabel(date))
            Spacer()
            HStack(spacing: 10) {
                if exp > 0 {
                    Text("支 \(AmountFormat.format(exp))")
                        .foregroundColor(Theme.expense)
                }
                if inc > 0 {
                    Text("收 \(AmountFormat.format(inc))")
                        .foregroundColor(Theme.income)
                }
            }
        }
        .font(.footnote)
        .textCase(nil)
    }
}

// MARK: - 区间详情页（对齐 Web：首页点「今天/昨天/…」→ 推入 /transaction/list?dateType=...）

/// 区间详情页排序方式：默认时间倒序（按日分组）；金额排序改为**平铺**列表
/// （日分组在金额序下没有意义，行内改用日期标签，见 TransactionRow.dateText）
enum RangeDetailSort: String, CaseIterable {
    case timeDesc
    case amountDesc
    case amountAsc

    var sortBy: String { self == .timeDesc ? "time" : "amount" }
    var sortOrder: String { self == .amountAsc ? "asc" : "desc" }
    var isAmount: Bool { self != .timeDesc }

    var title: String {
        switch self {
        case .timeDesc: return "时间倒序"
        case .amountDesc: return "金额从高到低"
        case .amountAsc: return "金额从低到高"
        }
    }
}

/// 区间详情页 VM：拉取单个区间的账单（list.json + min_time/max_time **毫秒级**时间过滤，
/// 契约与主页面筛选分支一致）；删除直接转发主 VM（同步刷新主列表与区间汇总）
@MainActor
final class RangeDetailViewModel: ObservableObject {
    @Published var transactions: [Transaction] = []
    @Published var isLoading = false
    @Published var error: String?
    /// 按日分组缓存：body 每次求值不再重算 Dictionary(grouping:)
    @Published private(set) var grouped: [(date: Date, items: [Transaction])] = []

    let context: RangeDetailContext
    let mainVM: TransactionsViewModel

    init(context: RangeDetailContext, mainVM: TransactionsViewModel) {
        self.context = context
        self.mainVM = mainVM
    }

    /// 区间收支合计（复用主 VM 已拉取的 amounts.json 结果）
    var incomeCents: Int64 { mainVM.income(for: context.period) }
    var expenseCents: Int64 { mainVM.expense(for: context.period) }

    /// 检索分页状态：区间（如「今年」）匹配可能超过单页 500 条，靠游标续页补全
    @Published private(set) var totalCount: Int?
    @Published private(set) var hasMore = false
    @Published private(set) var isLoadingMore = false
    private var nextCursor: String?

    /// 排序方式（导航栏菜单切换；金额排序会重新拉取并由服务端排序）
    @Published private(set) var sort: RangeDetailSort = .timeDesc

    /// 单页上限：与主列表一致（本月视图一般单页就装完）
    private static let pageSize = 500
    /// 金额排序页数上限：服务端 next_time_sequence_id 游标只适用于时间排序，
    /// 金额序改用 page 偏移翻页，限 10 页（5000 条）防止大区间把整库拉进内存
    private static let maxAmountPages = 10

    func load() async {
        isLoading = true
        error = nil
        do {
            if sort.isAmount {
                transactions = try await fetchAmountSorted()
            } else {
                let page = try await requestPage(page: 1, maxTime: rangeEndMillis)
                transactions = page.items
                totalCount = page.totalCount
                hasMore = page.nextTimeSequenceId != nil
                nextCursor = page.nextTimeSequenceId
            }
            applyGrouping()
            isLoading = false
        } catch {
            isLoading = false
            self.error = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 切换排序：时间序恢复按日分组，金额序重新拉取（服务端排序）
    func applySort(_ newSort: RangeDetailSort) {
        guard sort != newSort else { return }
        sort = newSort
        nextCursor = nil
        hasMore = false
        isLoadingMore = false
        Task { await load() }
    }

    /// 区间右边界（毫秒序列 id）：range.end 为 23:59:59（秒），补足到 .999
    private var rangeEndMillis: String { "\(Int64(context.range.end) * 1000 + 999)" }

    /// 单页请求（list.json 的时间过滤是毫秒级时间序列 id）
    private func requestPage(page: Int, maxTime: String, withCount: Bool = true) async throws -> TransactionPage {
        var query: [URLQueryItem] = [
            URLQueryItem(name: "count", value: "\(Self.pageSize)"),
            URLQueryItem(name: "min_time", value: "\(Int64(context.range.start) * 1000)"),
            URLQueryItem(name: "max_time", value: maxTime),
            URLQueryItem(name: "sort_by", value: sort.sortBy),
            URLQueryItem(name: "sort_order", value: sort.sortOrder)
        ]
        if withCount {
            query.append(URLQueryItem(name: "with_count", value: "true"))
        }
        if page > 1 {
            query.append(URLQueryItem(name: "page", value: "\(page)"))
        }
        return try await APIClient.shared.request("/api/v1/transactions/list.json", query: query)
    }

    /// 金额排序：服务端 next_time_sequence_id 游标只匹配时间序，这里按 page 偏移翻页补齐，
    /// 最多 maxAmountPages 页；跨页重复（同金额无稳定次级排序）用 id 去重兜住
    private func fetchAmountSorted() async throws -> [Transaction] {
        var all: [Transaction] = []
        var seen = Set<String>()
        var pageIndex = 1
        while pageIndex <= Self.maxAmountPages {
            let page = try await requestPage(page: pageIndex, maxTime: rangeEndMillis, withCount: pageIndex == 1)
            if pageIndex == 1 { totalCount = page.totalCount }
            var added = 0
            for tx in page.items where seen.insert(tx.id).inserted {
                all.append(tx)
                added += 1
            }
            if page.items.count < Self.pageSize { break }                       // 后端已无更多
            if let total = totalCount, all.count >= total { break }             // 已拉齐
            if added == 0 { break }                                            // 整页都是重复，收手
            pageIndex += 1
        }
        hasMore = false
        nextCursor = nil
        return all
    }

    /// 始终按日分组：金额序不用于列表渲染，但分享卡片的日均/日合计仍需要日分组
    /// （列表是否分日由 view 层按 sort 决定）
    private func applyGrouping() {
        grouped = Self.groupByDay(transactions)
    }

    /// 游标续页：单页 500 条装不下的区间（如全年）滚动到底自动补全（仅时间序）
    func loadMore() async {
        guard !sort.isAmount, hasMore, !isLoadingMore, !isLoading else { return }
        guard let cursor = nextCursor else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await requestPage(page: 1, maxTime: cursor, withCount: false)
            let existing = Set(transactions.map { $0.id })
            let fresh = page.items.filter { !existing.contains($0.id) }
            transactions.append(contentsOf: fresh)
            applyGrouping()
            if let total = page.totalCount { totalCount = total }
            hasMore = page.nextTimeSequenceId != nil && !fresh.isEmpty
            nextCursor = page.nextTimeSequenceId
        } catch {
            // 静默失败：保留已有结果，滚动到底会再次触发
        }
    }

    private static func groupByDay(_ items: [Transaction]) -> [(date: Date, items: [Transaction])] {
        let cal = Calendar.current
        let dict = Dictionary(grouping: items) { cal.startOfDay(for: $0.date) }
        return dict.keys.sorted(by: >).map { ($0, dict[$0] ?? []) }
    }

    func delete(_ tx: Transaction) async {
        await mainVM.delete(tx)
        transactions.removeAll { $0.id == tx.id }
        applyGrouping()
    }

    func dayExpense(_ items: [Transaction]) -> Int64 {
        items.filter { $0.transactionType == .expense }.reduce(0) { $0 + $1.sourceAmount }
    }

    func dayIncome(_ items: [Transaction]) -> Int64 {
        items.filter { $0.transactionType == .income }.reduce(0) { $0 + $1.sourceAmount }
    }
}

/// 区间详情页：顶栏（返回 + 区间名 + 日期副标题 + 收支合计）+ 按日分组账单列表。
/// 分类/账户名解析复用主 VM；行 UI 复用 TransactionRow；编辑/详情 sheet 与主列表一致。
struct RangeDetailView: View {
    @StateObject private var vm: RangeDetailViewModel
    @ObservedObject private var mainVM: TransactionsViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Transaction?
    @State private var duplicating: Transaction?
    @State private var detail: Transaction?
    @State private var shareImage: UIImage?
    @State private var showShareSheet = false

    init(context: RangeDetailContext, mainVM: TransactionsViewModel) {
        _vm = StateObject(wrappedValue: RangeDetailViewModel(context: context, mainVM: mainVM))
        self.mainVM = mainVM
    }

    // 按日分组改用 vm.grouped（缓存，见 RangeDetailViewModel）

    var body: some View {
        VStack(spacing: 0) {
            summaryRow

            if vm.isLoading && vm.transactions.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if let error = vm.error, vm.transactions.isEmpty {
                // 仅在无内容可显示时才整页报错；有缓存/已渲染内容时保持列表展示
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundColor(.orange)
                        .frame(width: 64, height: 64)
                        .background(Color.orange.opacity(0.12))
                        .cornerRadius(22)
                    Text(error)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        Task { await vm.load() }
                    } label: {
                        Text("重试")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 8)
                            .background(Theme.brand)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 32)
                Spacer()
            } else if vm.transactions.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "tray")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 64, height: 64)
                        .background(Color(.secondarySystemFill))
                        .cornerRadius(22)
                    Text("该区间还没有账单")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer()
            } else {
                transactionList
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                sortMenu
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    shareImage = ReconciliationShareRenderer.render(vm: vm, mainVM: mainVM)
                    showShareSheet = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(vm.transactions.isEmpty)
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let img = shareImage {
                ActivityShareSheet(items: [img])
            }
        }
        .navigationTitle(vm.context.period.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
        .chineseBackButton()
        .task { await vm.load() }
        .sheet(item: $editing, onDismiss: {
            // 编辑保存后同步刷新详情列表 + 主页面的列表与区间汇总（两者无依赖，并行）
            Task {
                async let a: Void = vm.load()
                async let b: Void = mainVM.load()
                await a
                await b
            }
        }) { tx in
            TransactionEditView(transaction: tx, mode: .edit)
        }
        .sheet(item: $duplicating, onDismiss: {
            // 复制为新交易落库后同样刷新两个层级
            Task {
                async let a: Void = vm.load()
                async let b: Void = mainVM.load()
                await a
                await b
            }
        }) { tx in
            TransactionEditView(transaction: tx, mode: .duplicate)
        }
        .sheet(item: $detail, onDismiss: {
            // 从详情页内部编辑/复制后，关闭详情时刷新（详情页自身无法就地更新）
            Task {
                async let a: Void = vm.load()
                async let b: Void = mainVM.load()
                await a
                await b
            }
        }) { tx in
            TransactionDetailView(transaction: tx, onChanged: {
                Task {
                    async let a: Void = vm.load()
                    async let b: Void = mainVM.load()
                    await a
                    await b
                }
            })
        }
    }

    /// 系统导航栏下方的摘要卡（首页六区间行同款风格：区间彩色徽章 + 日期 + 收支合计）
    private var summaryRow: some View {
        let period = vm.context.period
        return HStack(spacing: 12) {
            Image(systemName: period.icon)
                .font(.system(size: 17))
                .foregroundColor(period.color)
                .frame(width: 34, height: 34)
                .background(period.color.opacity(0.14))
                .cornerRadius(10)

            VStack(alignment: .leading, spacing: 2) {
                Text(period.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(HomePalette.ink)
                Text(mainVM.rangeSubtitle(period))
                    .font(.system(size: 12))
                    .foregroundColor(HomePalette.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 3) {
                // 收入为 0 不显示（同首页区间卡口径）
                if vm.incomeCents > 0 {
                    Text("收 \(mainVM.hideAmounts ? "＊＊＊" : AmountFormat.format(vm.incomeCents))")
                        .foregroundColor(HomePalette.income)
                }
                Text("支 \(mainVM.hideAmounts ? "＊＊＊" : AmountFormat.format(vm.expenseCents))")
                    .foregroundColor(HomePalette.expense)
            }
            .font(.system(size: 15, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(HomePalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: Color.black.opacity(HomePalette.isDark ? 0.5 : 0.06), radius: 8, x: 0, y: 3)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    /// 排序菜单（导航栏右上）：时间倒序 / 金额两向，当前生效项带对勾
    private var sortMenu: some View {
        Menu {
            ForEach(RangeDetailSort.allCases, id: \.self) { option in
                Button {
                    vm.applySort(option)
                } label: {
                    if vm.sort == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            Image(systemName: vm.sort.isAmount
                    ? "arrow.up.arrow.down.circle.fill"
                    : "arrow.up.arrow.down.circle")
                .foregroundColor(vm.sort.isAmount ? Theme.brand : Color.accentColor)
        }
        .accessibilityLabel("排序")
    }

    /// 单行（含左滑操作）：时间序在日分组内；金额序平铺，行内补日期
    private func row(_ tx: Transaction, showsDate: Bool) -> some View {
        TransactionRow(
            tx: tx,
            lookup: mainVM.rowLookup,
            dateText: showsDate ? TransactionsView.shortDayLabel(tx.date) : nil
        )
        .contentShape(Rectangle())
        .onTapGesture { detail = tx }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task { await vm.delete(tx) }
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                editing = tx
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(Theme.brand)
            Button {
                duplicating = tx
            } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
            .tint(.indigo)
        }
    }

    private var transactionList: some View {
        List {
            if vm.sort.isAmount {
                // 金额序：平铺（日分组在金额序下没有意义），日期落到行内
                ForEach(vm.transactions) { tx in
                    row(tx, showsDate: true)
                }
            } else {
                ForEach(vm.grouped, id: \.date) { group in
                    Section(header: dayHeader(group.date, items: group.items)) {
                        ForEach(group.items) { tx in
                            row(tx, showsDate: false)
                        }
                    }
                }
            }

            // 金额序受翻页上限截断时说明清楚，避免误以为就是全部
            if vm.sort.isAmount, let total = vm.totalCount, total > vm.transactions.count {
                Section {
                    Text("共 \(total) 条，已按金额显示前 \(vm.transactions.count) 条")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            // 时间序匹配超过单页 500 条：滚动到底自动续拉补全（金额序没有可用游标）
            if !vm.sort.isAmount, vm.hasMore {
                Section {
                    HStack(spacing: 8) {
                        Spacer()
                        ProgressView()
                        Text("正在加载更多…").font(.footnote).foregroundColor(.secondary)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .onAppear { Task { await vm.loadMore() } }
                }
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.defaultMinListRowHeight, 0)
        .refreshable { await vm.load() }
        // 切换排序后重建列表，滚动位置回到顶部（否则停在原位置会像没排上）
        .id(vm.sort)
    }

    /// 日分组头（与主列表同款式）
    private func dayHeader(_ date: Date, items: [Transaction]) -> some View {
        let exp = vm.dayExpense(items)
        let inc = vm.dayIncome(items)
        return HStack(spacing: 0) {
            Text(TransactionsView.dayLabel(date))
            Spacer()
            HStack(spacing: 10) {
                if exp > 0 {
                    Text("支 \(AmountFormat.format(exp))")
                        .foregroundColor(Theme.expense)
                }
                if inc > 0 {
                    Text("收 \(AmountFormat.format(inc))")
                        .foregroundColor(Theme.income)
                }
            }
        }
        .font(.footnote)
        .textCase(nil)
    }
}

struct TransactionRow: View {
    let tx: Transaction
    /// 渲染查找快照（按值）：不订阅 VM，VM 状态变化不再连带重算所有可见行
    let lookup: TransactionRowLookup
    /// 平铺列表（金额排序）里没有日分组头，用行内日期补足「这是哪天的」
    var dateText: String? = nil

    private var amountColor: Color {
        switch tx.transactionType {
        case .expense: return Theme.expense
        case .income: return Theme.income
        default: return .primary
        }
    }

    private var amountText: String {
        switch tx.transactionType {
        case .transfer:
            return "→ \(AmountFormat.format(tx.sourceAmount, currency: nil))"
        case .modifyBalance:
            return AmountFormat.format(tx.sourceAmount)
        default:
            let prefix = tx.transactionType == .expense ? "-" : "+"
            return prefix + AmountFormat.format(tx.sourceAmount)
        }
    }

    private var iconName: String {
        switch tx.transactionType {
        case .income: return "arrow.down.left"
        case .transfer: return "arrow.left.arrow.right"
        case .modifyBalance: return "equal.circle"
        case .expense: return "arrow.up.right"
        }
    }

    private var iconColor: Color {
        switch tx.transactionType {
        case .income: return Theme.income
        case .transfer: return .gray
        case .modifyBalance: return Theme.brand
        case .expense: return Theme.expense
        }
    }

    /// 支出/收入且能映射到分类时，行首显示**分类图标**（分类色浅底），与 Web 端账单列表一致；
    /// 转账/余额调整/分类缺失时回退交易类型箭头
    private var showsCategoryIcon: Bool {
        tx.transactionType == .expense || tx.transactionType == .income
    }

    var body: some View {
        HStack(spacing: 12) {
            if showsCategoryIcon, let symbol = lookup.categoryIcon(tx.categoryId) {
                // 分类图标用**分类色**（浅底），对齐 Web 端；不用交易类型色（否则支出行全红）
                let catColor = lookup.categoryColor(tx.categoryId)
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(catColor)
                    .frame(width: 32, height: 32)
                    .background(catColor.opacity(0.13))
                    .cornerRadius(10)
            } else {
                Image(systemName: iconName)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(iconColor)
                    .frame(width: 32, height: 32)
                    .background(iconColor.opacity(0.12))
                    .cornerRadius(9)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(lookup.categoryName(tx.categoryId))
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(HomePalette.ink)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let dateText {
                        Text(dateText)
                    }
                    Text(lookup.accountName(tx.sourceAccountId))
                    if let installment = tx.installmentLabel {
                        Text("分期 \(installment)")
                            .font(.footnote)
                            .foregroundColor(Theme.brand)
                            .lineLimit(1)
                    }
                }
                .font(.footnote)
                .foregroundColor(.secondary)
                // 备注单独一行，不再和账户名/日期挤同一行：
                // 长备注此前被 lineLimit(1) 截断、账户名也被挤压，列表信息看不全
                if let comment = tx.comment, !comment.isEmpty {
                    Text(comment)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Text(amountText)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(amountColor)
        }
        .padding(.vertical, 2)
    }
}

extension Color {
    /// 解析 #RRGGBB / RRGGBB
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 {
            s = s.map { String($0) + String($0) }.joined()
        }
        var rgb: UInt64 = 0
        Scanner(string: s).scanHexInt64(&rgb)
        let r = Double((rgb >> 16) & 0xFF) / 255
        let g = Double((rgb >> 8) & 0xFF) / 255
        let b = Double(rgb & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - 账单筛选面板

/// 筛选面板：类型 / 分类多选 / 账户多选 / 日期范围 / 排序（对齐 Web 手机端筛选 Popover）
struct TransactionFilterSheet: View {
    @State var filter: TransactionFilter
    let accounts: [Account]
    let categories: [TransactionCategory]
    let onApply: (TransactionFilter) -> Void

    @Environment(\.dismiss) private var dismiss

    /// 类型选项（0 为全部）
    private let typeOptions: [(Int, String)] = [
        (0, "全部"), (3, "支出"), (2, "收入"), (4, "转账"), (1, "余额调整")
    ]

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("类型")) {
                    Picker("类型", selection: $filter.type) {
                        ForEach(typeOptions, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .pickerStyle(.segmented)
                }

                Section(header: Text("日期范围")) {
                    Toggle("限定日期", isOn: Binding(
                        get: { filter.startDate != nil || filter.endDate != nil },
                        set: { on in
                            if on {
                                filter.startDate = filter.startDate ?? Date()
                                filter.endDate = filter.endDate ?? Date()
                            } else {
                                filter.startDate = nil
                                filter.endDate = nil
                            }
                        }
                    ))
                    if filter.startDate != nil {
                        DatePicker("开始", selection: Binding(
                            get: { filter.startDate ?? Date() },
                            set: { filter.startDate = $0 }
                        ), displayedComponents: .date)
                            .environment(\.locale, Locale(identifier: "zh_CN"))
                        DatePicker("结束", selection: Binding(
                            get: { filter.endDate ?? Date() },
                            set: { filter.endDate = $0 }
                        ), displayedComponents: .date)
                            .environment(\.locale, Locale(identifier: "zh_CN"))
                    }
                }

                Section(header: Text("金额"), footer: Text("快捷区间一键筛选；明细金额为「元」。")) {
                    HStack(spacing: 8) {
                        amountChip("<100", filterValue: "lt,10000")
                        amountChip("100-500", filterValue: "bt,10000,50000")
                        amountChip("500-2000", filterValue: "bt,50000,200000")
                        amountChip(">2000", filterValue: "gt,200000")
                    }
                }

                Section(header: Text("账户")) {
                    ForEach(accounts, id: \.id) { acc in
                        checkRow(acc.name, isOn: filter.accountIds.contains(acc.id)) {
                            toggle(&filter.accountIds, acc.id)
                        }
                    }
                }

                Section(header: Text("分类")) {
                    ForEach(categories, id: \.id) { cat in
                        checkRow(cat.name, isOn: filter.categoryIds.contains(cat.id)) {
                            toggle(&filter.categoryIds, cat.id)
                        }
                    }
                }

                Section(header: Text("排序")) {
                    Picker("排序字段", selection: $filter.sortBy) {
                        Text("默认").tag("")
                        Text("时间").tag("time")
                        Text("金额").tag("amount")
                    }
                    Picker("排序方向", selection: $filter.sortOrder) {
                        Text("降序").tag("desc")
                        Text("升序").tag("asc")
                    }
                }

                Section {
                    Button("重置") { filter.reset() }
                        .foregroundColor(Theme.expense)
                }
            }
            .navigationTitle("筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("应用") {
                        onApply(filter)
                        dismiss()
                    }
                    .font(.body.weight(.semibold))
                }
            }
        }
    }

    /// 金额快捷区间 chip：再次点击同一 chip 取消筛选
    private func amountChip(_ title: String, filterValue: String) -> some View {
        let active = filter.amountFilter == filterValue
        return Button {
            filter.amountFilter = active ? "" : filterValue
        } label: {
            Text(title)
                .font(.footnote)
                .foregroundColor(active ? .white : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(active ? Theme.brand : Color(.tertiarySystemFill))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func checkRow(_ title: String, isOn: Bool, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack {
                Text(title).foregroundColor(.primary)
                Spacer()
                if isOn {
                    Image(systemName: "checkmark").foregroundColor(Theme.brand)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ arr: inout [String], _ id: String) {
        if let idx = arr.firstIndex(of: id) { arr.remove(at: idx) } else { arr.append(id) }
    }
}
