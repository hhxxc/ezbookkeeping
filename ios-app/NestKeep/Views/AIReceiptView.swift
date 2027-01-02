import SwiftUI
import UIKit
import PhotosUI
import Combine

/// AI 识图记账页：进入即拉起相册（多选）→ 识别 → 结果默认全选 → 底部「确认添加」批量落库 → 成功后自动返回。
/// 个别结果落库失败时保留在列表里，可点右侧 ✎ 进「新增交易」预填页修正后单独保存。
/// 后端关闭该能力时入口不展示；仍被打开时用错误提示兜底（避免空白页）。
@MainActor
final class AIReceiptViewModel: ObservableObject {
    @Published var isLoading = false
    /// 多张图片时的识别进度文案（如「识别中 2/3…」）
    @Published var progressText = ""
    @Published var isAdding = false
    @Published var error: String?
    @Published var results: [ReceiptRecognizer.Recognized] = []
    /// 本页累计成功入账的最终识别结果与实际创建的交易 ID（用于回写后端训练标签）
    private(set) var addedItems: [ReceiptRecognizer.Recognized] = []
    private(set) var addedTransactionIds: [String] = []
    /// 勾选的识别结果（识别完成后默认全部勾选 = 默认全部添加）
    @Published var selectedIds: Set<UUID> = []
    @Published var previewImage: UIImage?
    @Published var previewCount = 0
    @Published var accounts: [Account] = []
    @Published var categories: [TransactionCategory] = []
    /// 页面正在关闭（用户点了返回 / 全部落库完成）。
    /// 置位后一切 @Published 回写都要丢弃：iOS 15 上 sheet 的 dismiss 转场期间
    /// 若内容仍在重绘（识别进度每完成一张图刷一次），UIKit 的 modal 转场会卡在中间，
    /// 留下一个**全屏的 transition 容器**——其 view 已不在 window 层级上，但仍挂在
    /// root 的 presentation 链上，吃掉所有触摸。表现就是「返回后整个页面点不动」，
    /// 连底栏和滚动都失效，只能杀 App 重启。
    private(set) var isTearingDown = false

    /// 进入关闭流程：立刻停掉一切会触发重绘的回写（不等网络返回）。
    /// 调用后界面从「转圈」变为静止，再收 sheet 就不会有转场竞争。
    func beginTeardown() {
        guard !isTearingDown else { return }
        isTearingDown = true
        isLoading = false
        isAdding = false
        progressText = ""
    }

    /// 只置标志、不写 UI 状态。视图已开始收起时用（如 onDisappear）——
    /// 此时再写 @Published 等于在转场中重绘，正是要避免的动作。
    func markTeardown() {
        isTearingDown = true
    }

    func loadRefData() async {
        // 走共享缓存（识图落库与记账页共用同一份引用数据）
        let loadedAccounts = (try? await AppDataStore.shared.getAccounts()) ?? []
        let loadedCategories = (try? await AppDataStore.shared.getCategories()) ?? []
        guard !isTearingDown else { return }
        accounts = loadedAccounts
        categories = loadedCategories
    }

    /// 语音记账等入口直接带入的解析结果（跳过识别，进确认/落库流程）
    func prefill(_ items: [ReceiptRecognizer.Recognized]) {
        error = nil
        isLoading = false
        progressText = ""
        results = items
        // 默认全部添加（与识别完成后的口径一致）
        selectedIds = Set(items.map(\.id))
    }

    /// 最近一次识别用的图片，供「重试识别」复用
    private(set) var lastImages: [Data] = []

    /// 是否有上次识别的图片可重试（视图判断用，勿跨文件直接访问 lastImages——
    /// Xcode 26.6 下 private(set) 属性的跨文件 getter 访问会报 private 不可达）
    var hasLastImages: Bool { !lastImages.isEmpty }

    /// 手动重试：用上次的图片重新识别
    func retry() async {
        await recognizeAll(lastImages)
    }

    /// 只有传输层 / 服务端临时故障才值得再等一次：后端已明确返回的业务错误
    /// （如「图片中没有交易信息」「额度不足」）重试只是让用户白等一个来回
    private nonisolated static func shouldRetry(_ error: Error) -> Bool {
        if let apiError = error as? APIError {
            switch apiError {
            case .http(let status):
                return status >= 500 || status == 408 || status == 429
            case .invalidResponse, .decoding:
                return true
            case .server, .notAuthenticated, .twoFactorRequired, .invalidURL:
                return false
            }
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return false
        }
        return true
    }

    /// 错误文案统一口径（后端业务错误带中文 message）
    private nonisolated static func describe(_ error: Error) -> String {
        (error as? APIError)?.errorDescription ?? error.localizedDescription
    }

    /// 单张图片的识别结果（结构体满足 Sendable，才能作为 TaskGroup 的子任务返回值；
    /// 不用 Result<_, Error> 是因为 Swift.Error 本身不是 Sendable）
    private struct RecognitionOutcome: Sendable {
        let index: Int
        let items: [ReceiptRecognizer.Recognized]
        let message: String?
    }

    /// 单张识别（含一次条件重试）。独立于主 actor 运行，供多图并发调用
    private nonisolated static func recognizeOne(index: Int, data: Data) async -> RecognitionOutcome {
        do {
            return RecognitionOutcome(index: index,
                                      items: try await ReceiptRecognizer.recognize(imageData: data),
                                      message: nil)
        } catch {
            guard shouldRetry(error) else {
                return RecognitionOutcome(index: index, items: [], message: describe(error))
            }
            do {
                return RecognitionOutcome(index: index,
                                          items: try await ReceiptRecognizer.recognize(imageData: data),
                                          message: nil)
            } catch {
                return RecognitionOutcome(index: index, items: [], message: describe(error))
            }
        }
    }

    /// 识别多张图片（限并发 4，结果仍按选图顺序合并；单张失败不中断，最后汇总提示）。
    /// 原来是逐张串行：LLM 单张 3~8 秒，选满 9 张要等一分多钟。Web 端本就是全并发
    /// （Promise.allSettled），后端扛得住；这里限 4 是为了别把 8Mbps 隧道上行和上游
    /// 模型限流一次打满（总上传字节不变，并发只让「模型等待」重叠）
    func recognizeAll(_ images: [Data]) async {
        guard !images.isEmpty, !isTearingDown else { return }
        lastImages = images
        isLoading = true
        error = nil
        results = []
        selectedIds = []
        previewImage = images.first.flatMap { UIImage(data: $0) }
        previewCount = images.count

        let total = images.count
        // 按图片下标回填：并发完成顺序不定，最终展示顺序仍与选图一致
        var perImage: [[ReceiptRecognizer.Recognized]] = Array(repeating: [], count: total)
        var failureMessages = [String?](repeating: nil, count: total)
        var finished = 0

        let maxConcurrent = min(4, total)
        await withTaskGroup(of: RecognitionOutcome.self) { group in
            var nextIndex = 0
            while nextIndex < maxConcurrent {
                let index = nextIndex
                group.addTask { await AIReceiptViewModel.recognizeOne(index: index, data: images[index]) }
                nextIndex += 1
            }
            while let outcome = await group.next() {
                // 页面已关闭：立刻掐掉在途请求和剩余排队（省上行、也让主队列尽快安静下来），
                // 而不是放任它们继续上传再逐条丢弃结果
                if isTearingDown {
                    group.cancelAll()
                    break
                }
                perImage[outcome.index] = outcome.items
                failureMessages[outcome.index] = outcome.message
                finished += 1
                // 关闭中：不再刷新进度文案（每次写入都会重绘 sheet，转场期间重绘会把转场卡死）
                if !isTearingDown {
                    progressText = total > 1 ? "已识别 \(finished)/\(total)…" : "识别中…"
                }
                if nextIndex < total {
                    let index = nextIndex
                    nextIndex += 1
                    group.addTask { await AIReceiptViewModel.recognizeOne(index: index, data: images[index]) }
                }
            }
        }

        // 页面已关闭（用户识别中点返回）：结果一律不回写，
        // 避免对正在收起的 sheet 触发重绘（同上，会导致整页触摸失效）
        guard !isTearingDown else { return }

        isLoading = false
        progressText = ""

        let all = perImage.flatMap { $0 }
        let firstError = failureMessages.compactMap { $0 }.first

        results = all
        // 默认全部添加（对齐 Web 端识图 Sheet 的全选行为）
        selectedIds = Set(all.map(\.id))

        if all.isEmpty {
            error = firstError ?? "图片中没有识别到交易信息"
        } else if let e = firstError {
            error = "部分图片识别失败：\(e)"
        }
    }

    var selectedCount: Int { selectedIds.count }

    var allSelected: Bool { !results.isEmpty && selectedIds.count == results.count }

    func toggle(_ item: ReceiptRecognizer.Recognized) {
        if selectedIds.contains(item.id) {
            selectedIds.remove(item.id)
        } else {
            selectedIds.insert(item.id)
        }
    }

    func toggleAll() {
        selectedIds = allSelected ? [] : Set(results.map(\.id))
    }

    func remove(_ item: ReceiptRecognizer.Recognized) {
        results.removeAll { $0.id == item.id }
        selectedIds.remove(item.id)
    }

    /// 单条落库结果（结构体满足 Sendable，作 TaskGroup 子任务返回值；错误不跨 actor
    /// 传递，只带成功标志 + 文案）。`created` 是服务端返回的完整交易（含真实 id），
    /// 用于本地优先渲染，不必等下一轮整月同步
    private struct AddOutcome: Sendable {
        let item: ReceiptRecognizer.Recognized
        let ok: Bool
        let message: String?
        let created: Transaction?
    }

    /// 落库前在主 actor 预计算好的兜底字段（账户/分类依赖 accounts/categories，
    /// 需在 actor 内先取好，再交给 nonisolated 子任务并发落库）。显式 Sendable
    /// 以满足 withTaskGroup 子闭包的 @Sendable 捕获约束。
    private struct AddPrecomputed: Sendable {
        let item: ReceiptRecognizer.Recognized
        let categoryId: String
        let sourceAccountId: String
        let destinationAccountId: String?
    }

    /// 构造请求并落库单条交易（nonisolated 供并发子任务调用）。每条带独立
    /// clientSessionId（后端幂等去重），并发安全。分类/账户兜底参数由主 actor
    /// 预先算好传进来，避免子任务再回主 actor 取数据。
    private nonisolated static func addOne(_ item: ReceiptRecognizer.Recognized,
                                           categoryId: String,
                                           sourceAccountId: String,
                                           destinationAccountId: String?) async -> AddOutcome {
        let time = item.time ?? Int64(Date().timeIntervalSince1970)
        let date = Date(timeIntervalSince1970: TimeInterval(time))
        let tz = TimeZone.current
        let isTransfer = item.transactionType == .transfer
        let req = TransactionCreateRequest(
            type: item.type,
            categoryId: categoryId,
            time: time,
            utcOffset: tz.secondsFromGMT(for: date) / 60,
            sourceAccountId: sourceAccountId,
            destinationAccountId: isTransfer ? destinationAccountId : nil,
            sourceAmount: item.sourceAmount ?? item.destinationAmount ?? 0,
            destinationAmount: isTransfer ? (item.destinationAmount ?? item.sourceAmount) : nil,
            comment: item.comment,
            tagIds: item.tagIds ?? [],
            pictureIds: [],
            geoLocation: nil,
            clientSessionId: UUID().uuidString
        )
        do {
            // 后端 add.json 返回创建后的完整交易（含服务端 id），解码出来供本地优先渲染；
            // 原来解 EmptyResult 白丢了这个对象，只能等 5 秒后的整月同步才能看到新记录
            let created: Transaction = try await APIClient.shared.request(
                "/api/v1/transactions/add.json", method: .POST, body: req
            )
            return AddOutcome(item: item, ok: true, message: nil, created: created)
        } catch {
            return AddOutcome(item: item, ok: false,
                              message: (error as? APIError)?.errorDescription ?? error.localizedDescription,
                              created: nil)
        }
    }

    /// 批量添加勾选的结果。成功条数返回给调用方；
    /// 成功的条目从列表移除，失败条目保留（可点 ✎ 修正）并汇总错误信息。
    /// 落库**并发**（TaskGroup）：多笔交易从「串行 N 个往返」变「并发一轮往返」，
    /// 弱网隧道下点确认后不再逐条排队等待。
    func addSelected() async -> Int {
        let targets = results.filter { selectedIds.contains($0.id) }
        guard !targets.isEmpty, !isTearingDown else { return 0 }

        isAdding = true
        error = nil

        // 主 actor 里先算好每条兜底后的分类/账户（这些依赖 accounts/categories），
        // 再并发落库；避免子任务回主 actor 取数据导致的并发退化
        let precomputed: [AddPrecomputed] = targets.map { item in
            let source = displayAccountId(item.sourceAccountId) ?? ""
            return AddPrecomputed(
                item: item,
                categoryId: displayCategoryId(item) ?? "0",
                sourceAccountId: source,
                destinationAccountId: item.transactionType == .transfer
                    ? displayDestinationAccountId(source: source, destination: item.destinationAccountId)
                    : nil
            )
        }

        var success = 0
        var failedItems: [ReceiptRecognizer.Recognized] = []
        var firstError: String?
        /// 服务端已创建成功的交易（含真实 id），用于本地优先渲染
        var createdItems: [Transaction] = []

        await withTaskGroup(of: AddOutcome.self) { group in
            for p in precomputed {
                group.addTask {
                    await AIReceiptViewModel.addOne(p.item,
                                                    categoryId: p.categoryId,
                                                    sourceAccountId: p.sourceAccountId,
                                                    destinationAccountId: p.destinationAccountId)
                }
            }
            for await outcome in group {
                if outcome.ok {
                    success += 1
                    if let created = outcome.created { createdItems.append(created) }
                } else {
                    failedItems.append(outcome.item)
                    if firstError == nil { firstError = outcome.message }
                }
            }
        }

        isAdding = false

        // 落库途中用户已关闭页面：只保留事务结果，不再回写 UI
        guard !isTearingDown else { return success }

        // 成功的移出列表；失败的保留并取消勾选（避免重复提交）
        results.removeAll { item in !failedItems.contains { $0.id == item.id } }
        selectedIds = []

        if !failedItems.isEmpty {
            error = "已添加 \(success) 笔，\(failedItems.count) 笔保存失败：\(firstError ?? "")。可点结果右侧 ✎ 修正后保存"
        }

        // 累计本次页面成功添加的最终结果与实际交易 ID（训练标签回写用）
        let succeededItems = targets.filter { item in !failedItems.contains { $0.id == item.id } }
        if !succeededItems.isEmpty {
            addedItems.append(contentsOf: succeededItems)
            addedTransactionIds.append(contentsOf: createdItems.map { $0.id })
        }

        // 本地优先：把服务端已确认的新交易先并进本机副本，首页收到通知即可渲染，
        // 不必等 5 秒防抖后的整月网络拉取（外网隧道往返还得好几秒）。
        // 后台同步随后用服务端整月数据覆盖，最终以服务端为准。
        var changedUserInfo: [AnyHashable: Any]?
        if !createdItems.isEmpty {
            LocalLedgerStore.shared.insertTransactions(createdItems)
            changedUserInfo = [Notification.Name.transactionsChangedAddedKey: createdItems]
        }

        // 落库成功：立即广播交易变更，让首页在 sheet 收起前就开始刷新。
        // 原链路只靠 dismiss 后的 onReceiptDismiss 发通知，有两个问题：
        // ① 数据要等 dismiss 动画完才加载，弱网下「回首页后数字迟迟不变」；
        // ② sheet onDismiss 偶发不触发 → 压根不刷新，只能手动下拉。
        // 在这里（@MainActor，主线程）直接发通知覆盖所有入口（分享扩展/截屏/手动识图/语音）。
        // userInfo 带上新增交易：首页先按本机副本立即渲染并乐观累加汇总，
        // 再走 5 秒防抖后台同步（dismiss 的二次通知不带数据，只触发同步，不会重复累加）。
        if success > 0 {
            NotificationCenter.default.post(
                name: .transactionsChanged, object: nil, userInfo: changedUserInfo
            )
        }

        return success
    }

    /// 记录经「✎ 修正页」单独落库的交易（改为新增流程，不经过 addSelected）：
    /// 把修正后的最终结果与实际交易 ID 计入训练标签回写列表
    func recordCorrectedImport(_ transaction: Transaction) {
        let item = ReceiptRecognizer.Recognized(
            type: transaction.type,
            time: transaction.time,
            categoryId: transaction.categoryId,
            sourceAccountId: transaction.sourceAccountId,
            destinationAccountId: transaction.destinationAccountId,
            sourceAmount: transaction.sourceAmount,
            destinationAmount: transaction.destinationAmount,
            tagIds: transaction.tagIds,
            comment: transaction.comment
        )
        addedItems.append(item)
        addedTransactionIds.append(transaction.id)
    }

    func accountName(_ id: String?) -> String {
        guard let id = id else { return "未识别" }
        return accounts.first { $0.id == id }?.name ?? "未匹配账户"
    }

    /// 确认页每条订单就地切换支付账户时可选的账户（隐藏账户不出现）
    var selectableAccounts: [Account] { accounts.filter { !($0.hidden ?? false) } }

    /// 就地修改某条识别结果的支付账户（按 id 定位，不影响勾选状态）
    func setSourceAccount(_ accountId: String, for item: ReceiptRecognizer.Recognized) {
        guard let index = results.firstIndex(where: { $0.id == item.id }) else { return }
        results[index].sourceAccountId = accountId
    }

    /// 就地修改某条识别结果的金额（int64 分）；转账且两端金额一致时同步另一端
    func setAmount(_ cents: Int64, for item: ReceiptRecognizer.Recognized) {
        guard let index = results.firstIndex(where: { $0.id == item.id }) else { return }
        results[index].sourceAmount = cents
        if results[index].transactionType == .transfer, results[index].destinationAmount != nil {
            results[index].destinationAmount = cents
        }
    }

    /// 就地修改某条识别结果的备注（清空后置 nil，落库时不带备注）
    func setComment(_ text: String, for item: ReceiptRecognizer.Recognized) {
        guard let index = results.firstIndex(where: { $0.id == item.id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        results[index].comment = trimmed.isEmpty ? nil : trimmed
    }

    func categoryName(_ id: String?) -> String {
        guard let id = id else { return "未识别" }
        for c in categories {
            if c.id == id { return c.name }
            if let subs = c.subCategories, let hit = subs.first(where: { $0.id == id }) { return hit.name }
        }
        return "未匹配分类"
    }

    // MARK: - 落库前兜底解析
    // 后端要求：除余额调整外，交易必须挂一个可见的「子分类」且类型匹配（大类直接挂会被拒）。
    // AI 没认出分类（结果里 categoryId 为空，界面显示「未识别」）或认出的分类已被删除时，
    // 直接提交会报「transaction category not found」。这里回退到用户分类里第一个可见叶子分类，
    // 口径与「新增交易」页的 defaultCategoryId() 一致；账户同理回退到第一个账户。

    /// 类型对应的分类类型
    private func categoryType(for type: TransactionType) -> TransactionCategoryType? {
        switch type {
        case .income: return .income
        case .expense: return .expense
        case .transfer: return .transfer
        case .modifyBalance: return nil
        }
    }

    /// 该 id 是否是当前用户分类里可直接挂在交易上的子分类（可见 + 类型匹配）
    func usableCategory(_ id: String?, type: TransactionType) -> Bool {
        guard let id = id, !id.isEmpty, let wantType = categoryType(for: type) else { return false }
        for c in categories {
            guard c.hidden != true, let subs = c.subCategories else { continue }
            if let hit = subs.first(where: { $0.id == id && $0.hidden != true }) {
                return hit.type == wantType.rawValue
            }
        }
        return false
    }

    /// 该类型下第一个可见叶子分类（大类有子分类时取其第一个子分类）
    func defaultCategoryId(for type: TransactionType) -> String? {
        guard let wantType = categoryType(for: type) else { return "0" }
        guard let first = categories.first(where: { $0.type == wantType.rawValue && $0.hidden != true }) else { return nil }
        let subs = (first.subCategories ?? []).filter { $0.hidden != true }
        return subs.first?.id ?? first.id
    }

    /// 展示与落库共用的分类解析：识别结果可用就用原值，否则回退默认分类
    func displayCategoryId(_ item: ReceiptRecognizer.Recognized) -> String? {
        if item.transactionType == .modifyBalance { return "0" }
        if usableCategory(item.categoryId, type: item.transactionType) { return item.categoryId }
        return defaultCategoryId(for: item.transactionType)
    }

    /// 账户解析：识别结果里的账户已不存在/没识别出来时，回退第一个账户
    func displayAccountId(_ id: String?) -> String? {
        if let id = id, !id.isEmpty, accounts.contains(where: { $0.id == id }) { return id }
        return accounts.first?.id
    }

    /// 转账目标账户解析：无效或与源账户相同时，回退到另一个账户
    func displayDestinationAccountId(source: String?, destination: String?) -> String? {
        let resolvedSource = displayAccountId(source)
        if let d = destination, !d.isEmpty, d != resolvedSource,
           accounts.contains(where: { $0.id == d }) { return d }
        return accounts.first(where: { $0.id != resolvedSource })?.id
    }
}

struct AIReceiptView: View {
    /// 入口选完图带进来的图片；非空时进页直接开始识别（不再自动拉起相册）
    var initialImages: [Data] = []
    /// 语音记账等入口预填的解析结果；非空时进页直接进确认/落库流程
    var initialResults: [ReceiptRecognizer.Recognized] = []
    /// 从识图任务进入时的原图地址（可点击查看大图）；直接从相册选图时为空
    var taskImageURL: URL? = nil
    /// 宿主注入的关闭动作（识别页本身就是一层 sheet，关闭同样走 UIKit 单一路径）。
    /// 不用纯 @Environment(\.dismiss)：iOS 15 下 sheet 内还嵌着识别结果的编辑/金额 sheet 时，
    /// dismiss 的解析目标会退化为「最近一次 presentation」，容易关错层或关两次。
    var onClose: (() -> Void)? = nil
    /// 成功落库后的回调（携带本次入账笔数、最终修正后的结果、实际创建的交易 ID），用于回写任务表与训练标签
    var onAdded: ((Int, [ReceiptRecognizer.Recognized], [String]) -> Void)? = nil
    @StateObject private var vm = AIReceiptViewModel()
    @Environment(\.dismiss) private var dismiss
    /// 落库成功提示（居中显示，短暂停留后再关闭页面）
    @State private var addedToastText: String? = nil
    /// 关闭防重入：连点「返回」会 dismiss 两次，iOS 15 上同样会把转场卡在中间
    @State private var isClosing = false
    /// 点 ✎ → 打开预填的新增交易页修正
    @State private var editing: ReceiptRecognizer.Recognized?
    /// 编辑页保存成功后要移除的结果项（onDismiss 时清除）
    @State private var editRemoveTarget: ReceiptRecognizer.Recognized?
    /// ✎ 修正页保存产生的实际交易（用于回写训练标签）
    @State private var editSavedTransaction: Transaction?
    /// 是否已通过 onAdded 回写过训练标签（避免重复）
    @State private var didNotifyAdded = false
    /// 行内就地修改（金额 / 备注共用一个 sheet 驱动）。
    /// iOS 15 上同一视图挂多个 .sheet 只有最后一次注册的有效，分开关会静默失效，
    /// 所以合并成一个 enum，按 target 分派。
    @State private var inlineEdit: InlineEditTarget?
    /// 识图任务原图全屏预览
    @State private var showTaskImagePreview = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    // 选图区
                    if let img = vm.previewImage {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 240)
                            .cornerRadius(12)
                            .padding(.horizontal, 16)
                        if vm.previewCount > 1 {
                            Text("已选 \(vm.previewCount) 张图片")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    } else if let taskImageURL {
                        Button {
                            showTaskImagePreview = true
                        } label: {
                            ZStack(alignment: .bottomTrailing) {
                                CachedAsyncImage(url: taskImageURL) { image in
                                    image.resizable().scaledToFit()
                                } placeholder: {
                                    ZStack {
                                        Color(UIColor.tertiarySystemGroupedBackground)
                                        ProgressView()
                                    }
                                    .frame(width: UIScreen.main.bounds.width - 32, height: 180)
                                }
                                .frame(maxWidth: .infinity)
                                .frame(maxHeight: 240)
                                .cornerRadius(12)

                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    Text("点击查看大图")
                                }
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.55))
                                .clipShape(Capsule())
                                .padding(8)
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                    }

                    Button {
                        // 相册由 UIKit 直连呈现（不走 SwiftUI sheet），取消不会留下残留层
                        ReceiptPhotoPickerPresenter.present { datas in
                            guard !datas.isEmpty else { return }
                            Task { await vm.recognizeAll(datas) }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "photo.on.rectangle.angled")
                            Text(vm.previewImage == nil ? "选择票据图片" : "重新选择").bold()
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Theme.brand.opacity(0.12))
                        .foregroundColor(Theme.brand)
                        .cornerRadius(12)
                    }
                    .padding(.horizontal, 16)

                    if vm.isLoading {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text(vm.progressText.isEmpty ? "正在识别…" : vm.progressText)
                                .font(.footnote).foregroundColor(.secondary)
                        }
                        .padding(.top, 20)
                    }

                    if vm.isAdding {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("正在添加…").font(.footnote).foregroundColor(.secondary)
                        }
                        .padding(.top, 20)
                    }

                    if let error = vm.error {
                        Text(error)
                            .font(.footnote)
                            .foregroundColor(Theme.expense)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)

                        // 识别失败：用上次的图片一键重试（不需要重新选图）
                        if !vm.isLoading && vm.hasLastImages {
                            Button {
                                Task { await vm.retry() }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.clockwise")
                                    Text("重试识别").bold()
                                }
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(Theme.brand)
                                .foregroundColor(.white)
                                .cornerRadius(12)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                        }
                    }

                    // 识别结果列表：点行勾选/取消（默认全选），✎ 进预填编辑页
                    if !vm.results.isEmpty {
                        VStack(spacing: 0) {
                            HStack {
                                Text("识别结果 (\(vm.results.count))")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(HomePalette.ink)
                                Spacer()
                                Button {
                                    vm.toggleAll()
                                } label: {
                                    Text(vm.allSelected ? "全不选" : "全选")
                                        .font(.subheadline)
                                        .foregroundColor(Theme.brand)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)

                            ForEach(vm.results) { item in
                                resultRow(item)
                            }
                        }
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(12)
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 16)
                // 底部确认栏是 overlay 悬浮的，给列表尾部留出它的占用空间，
                // 保证最后一条结果能滚到栏上方完整可见
                .padding(.bottom, 96)
            }
            // 底部确认栏用 overlay 悬浮 + 内容手动留白，不依赖 safeAreaInset
            // （iOS 15 上 sheet + NavigationView 里 safeAreaInset 定位不可靠，内容会钻到栏底下）
            .overlay(alignment: .bottom) {
                if !vm.results.isEmpty {
                    confirmBar
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("AI 识图记账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("返回") { closePage() }
                }
            }
            // iOS 15 系统导航栏安全区坑（详见项目记忆）：NavigationView 必须显式 .stack
            .navigationViewStyle(.stack)
            .fullScreenCover(isPresented: $showTaskImagePreview) {
                RecognitionImageZoomView(url: taskImageURL)
            }
            .overlay(alignment: .center) {
                if let addedToastText {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                        Text(addedToastText)
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Color.black.opacity(0.82))
                    .cornerRadius(14)
                    .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
                    .allowsHitTesting(false)
                }
            }
            .sheet(item: $editing, onDismiss: {
                // 编辑页保存成功（onSaved 回调里已记下目标）→ 从结果列表移除该条
                guard let target = editRemoveTarget else { return }
                editRemoveTarget = nil
                if let saved = editSavedTransaction {
                    editSavedTransaction = nil
                    vm.recordCorrectedImport(saved)
                }
                // 最后一条识别结果也保存完了：直接收起识别页回到首页列表。
                // 原来只移除该条，会留下一张「只有预览图 + 重新选择」的空页，用户得再点一次返回
                if vm.results.allSatisfy({ $0.id == target.id }) {
                    closePage()
                } else {
                    vm.remove(target)
                }
            }) { item in
                // ✎ 修正页同样预填兜底后的分类/账户，与实际落库口径一致
                TransactionEditView(
                    transaction: item.asPrefillTransaction(
                        categoryId: vm.displayCategoryId(item),
                        sourceAccountId: vm.displayAccountId(item.sourceAccountId)
                    ),
                    mode: .add,
                    onSaved: {
                        editRemoveTarget = item
                    },
                    onSavedTransaction: { saved in
                        editSavedTransaction = saved
                    }
                )
            }
            .sheet(item: $inlineEdit) { target in
                switch target {
                case .amount(let item):
                    AmountEditSheet(initialCents: item.sourceAmount ?? 0) { cents in
                        vm.setAmount(cents, for: item)
                    }
                case .note(let item):
                    NoteEditSheet(initialText: item.comment ?? "") { text in
                        vm.setComment(text, for: item)
                    }
                }
            }
            .task {
                // 引用数据（账户/分类）只用于落库兜底，与「识别」无依赖；缓存未过期时
                // 即刻返回，即便过期也只是后台补拉。这里与识别**并行**，避免冷缓存时
                // 「回到 App 先等 accounts+categories 两个接口、才开始识别」的串行阻塞。
                // （原来 await loadRefData() 再识别，缓存过期时白等一轮网络往返）
                async let _ref: Void = vm.loadRefData()
                // 入口已带图进来（先选完图再进本页）：直接开始识别，不再拉起相册。
                // 空图进入（无入口图）时保留「选择票据图片」按钮手动选。
                if !initialImages.isEmpty {
                    await vm.recognizeAll(initialImages)
                } else if !initialResults.isEmpty {
                    // 语音记账入口：解析结果已就绪，直接进确认/落库流程
                    vm.prefill(initialResults)
                }
                await _ref
            }
            // 兜底：任何路径把页面收掉（下拉、外部 dismiss、父级状态变化）后，
            // 只置标志不再写 UI 状态，确保识别任务不会往已销毁的视图回写
            .onDisappear {
                vm.markTeardown()
                // 兜底：若用户全部通过 ✎ 修正逐条落库（未走确认栏），关闭时也要回写任务标签
                notifyAddedIfNeeded()
                // 交互式下拉关闭没走 closePage：补一次健康检查，
                // 万一转场残留也能自己恢复，不必重启 App
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    AIReceiptFlow.healStuckPresentation()
                }
            }
        }
    }

    /// 关闭页面：返回按钮 / 全部落库成功后自动收。
    ///
    /// 必须「先停刷新，再等一帧，最后才 dismiss」——这是识别中返回会整页点不动的根因修复：
    /// 识别中每完成一张图都会写 progressText 触发重绘，若这期间开始 modal 收起转场，
    /// iOS 15 的 UIKit 转场会被打断并卡住，window 上留下一个全屏的过渡容器
    /// （其 view 已不在层级里，但仍挂在 root 的 presentation 链上），所有触摸被它吞掉，
    /// 连底栏和滚动都失效，只能杀 App。识别完再返回就不复现，正是这个时序差异。
    /// 把本次成功入账（含逐条修正落库）的交易回写为任务最终标签；只通知一次
    private func notifyAddedIfNeeded() {
        guard !didNotifyAdded, !vm.addedTransactionIds.isEmpty else { return }
        didNotifyAdded = true
        onAdded?(vm.addedTransactionIds.count, vm.addedItems, vm.addedTransactionIds)
    }

    private func closePage() {
        guard !isClosing else { return }
        isClosing = true
        vm.beginTeardown()
        // 让「转圈消失」这一帧先落到屏幕上，再开始收起动画
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            if let onClose {
                onClose()
            } else {
                dismiss()
            }
            // 万一转场还是被打断（弱网下网络回调仍可能插入主队列），
            // 兜底做一次 health check，清掉残留的幽灵 presentation，不必重启 App
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                AIReceiptFlow.healStuckPresentation()
            }
        }
    }

    /// 底部批量确认栏：默认全部添加，一键落库，全部成功后显示成功提示并自动返回
    private var confirmBar: some View {
        VStack(spacing: 8) {
            if let error = vm.error, !error.isEmpty, !vm.isAdding {
                Text(error)
                    .font(.footnote)
                    .foregroundColor(Theme.expense)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(Theme.expense.opacity(0.08))
                    .cornerRadius(10)
                    .padding(.horizontal, 16)
            }
            Button {
                Task {
                    let added = await vm.addSelected()
                    if added > 0 && vm.results.isEmpty {
                        let totalAdded = vm.addedTransactionIds.count
                        notifyAddedIfNeeded()
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        withAnimation(.easeInOut(duration: 0.15)) {
                            addedToastText = "已添加 \(totalAdded) 笔交易"
                        }
                        // 成功提示停留约 1.1 秒再收起，避免一闪而过看不出结果
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                            closePage()
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if vm.isAdding {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                    }
                    Text(vm.isAdding ? "正在添加…" : "确认添加 (\(vm.selectedCount))")
                        .bold()
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(vm.selectedCount > 0 && !vm.isAdding ? Theme.brand : Color.gray.opacity(0.4))
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .disabled(vm.selectedCount == 0 || vm.isAdding)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            // 底部再留 8pt 呼吸空间；材质延伸进 Home 指示条区域
            .padding(.bottom, 8)
            .background(.ultraThinMaterial)
            .background(Color(.systemGroupedBackground).opacity(0.6).ignoresSafeArea(edges: .bottom))
        }
    }

    private func resultRow(_ item: ReceiptRecognizer.Recognized) -> some View {
        HStack(spacing: 12) {
            // 勾选态
            Image(systemName: vm.selectedIds.contains(item.id) ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 22))
                .foregroundColor(vm.selectedIds.contains(item.id) ? Theme.brand : Color(.tertiaryLabel))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(typeLabel(item.transactionType))
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(color(for: item.transactionType))
                        .cornerRadius(6)
                    Spacer()
                    // 金额可点击就地修改（语音转写把「六千六百零六」错转成「666￥0」这类场景的最后兜底）
                    Button {
                        inlineEdit = .amount(item)
                    } label: {
                        HStack(spacing: 4) {
                            Text(AmountFormat.format(item.sourceAmount ?? 0))
                                .font(.system(.body, design: .rounded).weight(.semibold))
                                .foregroundColor(color(for: item.transactionType))
                            Image(systemName: "pencil")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(Color(.tertiaryLabel))
                        }
                        // 扩大命中区：钱数这一小块原来只按文字算，边角点了没反应
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if let time = item.time {
                    Label(timeText(time), systemImage: "clock")
                        .font(.footnote).foregroundColor(.secondary)
                }
                Label(vm.categoryName(vm.displayCategoryId(item)), systemImage: "square.grid.2x2")
                    .font(.footnote).foregroundColor(.secondary)
                // 支付账户：点开菜单可就地切换（每条订单独立），落库按所选账户
                Menu {
                    ForEach(vm.selectableAccounts, id: \.id) { acc in
                        Button {
                            vm.setSourceAccount(acc.id, for: item)
                        } label: {
                            if acc.id == vm.displayAccountId(item.sourceAccountId) {
                                Label(acc.name, systemImage: "checkmark")
                            } else {
                                Text(acc.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "creditcard")
                        Text(vm.accountName(vm.displayAccountId(item.sourceAccountId)))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }
                // 备注改成行内可点编辑：空时显示弱提示，点一下就能输，
                // 不必为了写一句备注进 ✎ 完整编辑页再走一遍保存。
                // 用高优先级手势而不是 Button：整行有「点行切换勾选」的父手势，
                // 高优先级才能保证点备注只开编辑、不顺手把这条的勾选翻掉
                HStack(spacing: 4) {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 11))
                    Text(hasComment(item.comment) ? item.comment! : "添加备注")
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .font(.footnote)
                .foregroundColor(hasComment(item.comment) ? Color.secondary : Color(.tertiaryLabel))
                .contentShape(Rectangle())
                .highPriorityGesture(TapGesture().onEnded { inlineEdit = .note(item) })
            }

            // ✎ 进预填编辑页修正（保存成功后自动从结果列表移除）
            Button {
                editing = item
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 16))
                    .foregroundColor(Color(.tertiaryLabel))
                    .frame(width: 34, height: 34)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { vm.toggle(item) }
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.05)).frame(height: 0.5)
        }
    }

    /// 备注是否有内容（识别服务可能返回空串而不是 nil）
    private func hasComment(_ c: String?) -> Bool {
        guard let c = c else { return false }
        return !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func typeLabel(_ t: TransactionType) -> String {
        switch t {
        case .expense: return "支出"
        case .income: return "收入"
        case .transfer: return "转账"
        case .modifyBalance: return "余额调整"
        }
    }

    private func color(for t: TransactionType) -> Color {
        switch t {
        case .expense: return Theme.expense
        case .income: return Theme.income
        case .transfer: return .gray
        case .modifyBalance: return Theme.brand
        }
    }

    private func timeText(_ ts: Int64) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日 HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }
}

/// AI 识图入口的「直连」流程状态：点入口**直接拉起相册**（不再先弹中间页），
/// 选完图关掉相册后再进识别页。识别页关闭后回调给宿主刷新首页。
/// 相册由 UIKit 直连呈现（不经 SwiftUI sheet），这里只管识别页的 sheet 状态。
@MainActor
final class AIReceiptFlow: ObservableObject {
    @Published var showReceipt = false
    private(set) var images: [Data] = []

    /// 每次重新发起都会换一代：在途的延迟回调（相册收起后进识别页、宿主被占用后的重试）
    /// 必须仍是同一代才执行，否则「入口已重开/已关闭」时会在错误时机弹页或吃掉新一轮的图
    private var generation = 0

    func start() {
        generation &+= 1
        let gen = generation
        images = []
        ReceiptPhotoPickerPresenter.present { [weak self] datas in
            guard let self, self.generation == gen else { return }
            self.handleFinished(datas)
        }
    }

    /// 相册结束（选完或取消）。取消时相册已由 UIKit 自己关掉，这里什么都不用做；
    /// 选到图则等收起动画结束后进识别页。
    func handleFinished(_ datas: [Data]) {
        guard !datas.isEmpty else { return }
        let gen = generation
        images = datas
        // iOS 15：上一个 presentation 的收起动画没走完就弹下一个会静默失败，稍等再进识别页
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.presentReceipt(generation: gen)
        }
    }

    /// 直接带图进识别页（跳过相册）。供截屏批次等外部已拿到图片的入口复用：
    /// 不弹相册、直接进 AIReceiptView 识别确认。
    func startWithImages(_ datas: [Data]) {
        guard !datas.isEmpty else { return }
        generation &+= 1
        images = datas
        presentReceipt(generation: generation)
    }

    /// 收起识别页（由页面内的关闭动作驱动，保证只走这一条路径）
    func finish() {
        generation &+= 1
        showReceipt = false
    }

    /// 延迟呈现识别页：宿主可能正被别的 sheet 占着（回前台消费分享/截屏图时 App 处在任意状态），
    /// 此时直接把 showReceipt 置 true 会被 iOS 15 静默吞掉——图已经 consume 掉了，等于白丢。
    /// 这里等宿主空出来再弹，最多重试约 1.8s 后兜底强弹一次。
    private func presentReceipt(generation gen: Int, retries: Int = 0) {
        guard generation == gen, !showReceipt else { return }
        if ReceiptPhotoPickerPresenter.canPresentNow() || retries >= 6 {
            showReceipt = true
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.presentReceipt(generation: gen, retries: retries + 1)
        }
    }

    /// iOS 15 兜底自愈：modal 转场被打断时，root 上可能残留一个 presentation——
    /// 它的 view 已经不在任何 window 上，却仍然是 `presentedViewController`。
    /// 这个全屏过渡容器会吞掉所有触摸（表现为「整页点不动，只能杀 App」）。
    /// 检测到就无动画强制收尾，让用户不必重启。
    /// 判定条件刻意从严（无转场进行中 + 无嵌套 + view 不在屏上），避免误关正常 sheet。
    @MainActor
    static func healStuckPresentation() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first { $0.activationState == .foregroundActive }?.keyWindow
            ?? scenes.flatMap { $0.windows }.first
        guard let root = window?.rootViewController,
              let ghost = root.presentedViewController,
              !ghost.isBeingDismissed,
              ghost.transitionCoordinator == nil,
              ghost.presentedViewController == nil,
              ghost.view.window == nil else { return }
        root.dismiss(animated: false)
        #if DEBUG
        // 只在 DEBUG 留痕：线上静默自愈，避免把诊断日志带进发布包
        NSLog("[NestKeep] 已清理残留的 modal 转场层：%@", String(describing: type(of: ghost)))
        #endif
    }
}

/// 两个入口（首页 AI 卡片 / 加号长按菜单）共用的 sheet：
/// 只有识别页这一层（相册由 UIKit present，不进 SwiftUI 状态机）
struct AIReceiptFlowModifier: ViewModifier {
    @ObservedObject var flow: AIReceiptFlow
    /// 识别页关闭后的回调（首页刷新等）
    var onReceiptDismiss: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $flow.showReceipt, onDismiss: { onReceiptDismiss?() }) {
                // 关闭统一走 flow（页面内 closePage 会先停识别刷新再收），
                // 避免识别中返回时转场被重绘打断，留下吃触摸的过渡层
                AIReceiptView(initialImages: flow.images, onClose: { flow.finish() })
            }
    }
}

extension Notification.Name {
    /// 交易有增删改（如加号长按入口的 AI 批量落库完成后），首页监听刷新
    static let transactionsChanged = Notification.Name("nestkeep.transactionsChanged")
    /// `.transactionsChanged` 的 userInfo key：本次新增成功的交易列表。
    /// 首页收到后先并进本机渲染（本地优先），再安排后台同步做权威覆盖。
    static let transactionsChangedAddedKey = "nestkeep.transactionsChanged.added"
    /// `.transactionsChanged` 的 userInfo key：本次为「编辑已有交易」（替换而非新增）。
    /// 首页收到后重渲染列表即可，不做汇总乐观累加（否则改类型/金额会重复计入）。
    static let transactionsChangedEditedKey = "nestkeep.transactionsChanged.edited"
}

/// 相册多选（PHPicker，免相册权限）。识图专用：一次最多选 9 张，全部加载完回调。
///
/// ⚠️ 不走 SwiftUI `.sheet`，直接用 UIKit present/dismiss。原因：iOS 15 上 PHPicker 的
/// 「取消」会自己 dismiss 掉 presentation，若同时再由 SwiftUI 的 sheet binding 关一次
/// （双重 dismiss），presentation 状态机会卡在 dismissing —— 表现为回到原页面后
/// 列表/卡片点不动（触摸被残留的过渡层吞掉，界面却看起来正常）。
/// 这里由 UIKit 单一路径关闭，SwiftUI 侧不持有任何"相册是否打开"的状态。
@MainActor
enum ReceiptPhotoPickerPresenter {
    /// 关联对象 key：PHPicker 的 delegate 是 weak，把 delegate 挂到 picker 上保活。
    /// picker 关闭释放时一起释放，无需手工管理生命周期。
    private static var associatedKey: UInt8 = 0

    static func present(selectionLimit: Int = 9, onFinished: @escaping ([Data]) -> Void) {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = selectionLimit
        let picker = PHPickerViewController(configuration: config)
        let delegate = ReceiptPickerDelegate(onFinished: onFinished)
        picker.delegate = delegate
        objc_setAssociatedObject(picker, &associatedKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        presentWhenReady(picker, attempt: 0, onFailure: onFinished)
    }

    /// 等当前 presentation 结束再弹：confirmationDialog（长按加号菜单）收起动画期间、
    /// 或识别页 sheet 还没完全就位时 present 都会静默失败。最多重试约 1.2s，
    /// 彻底失败时回调空数组让流程收尾（下次点入口可重试）。
    private static func presentWhenReady(_ picker: PHPickerViewController,
                                         attempt: Int,
                                         onFailure: @escaping ([Data]) -> Void) {
        guard let host = topViewController() else {
            onFailure([])
            return
        }
        // 顶层还是 alert/actionSheet（confirmationDialog 就是它）、或还有未收起的 presentation、
        // 或宿主还没挂到窗口上（sheet 转场中）：都不能 present，等它就位再来
        if host is UIAlertController || host.presentedViewController != nil || host.view.window == nil {
            guard attempt < 6 else {
                onFailure([])
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                presentWhenReady(picker, attempt: attempt + 1, onFailure: onFailure)
            }
            return
        }
        host.present(picker, animated: true)
    }

    /// 当前是否可以直接呈现一个新的 modal（顶层还没有别的 presentation）。
    /// 给「延迟呈现」用：宿主被占着时直接置 binding 会被 iOS 15 静默吞掉。
    static func canPresentNow() -> Bool {
        guard let host = topViewController() else { return false }
        return host.presentedViewController == nil && host.view.window != nil
    }

    /// 当前最上层 VC（含已 presented 的 sheet 宿主，识别页里「重新选择」就是从那里弹）
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first { $0.activationState == .foregroundActive }?.keyWindow
            ?? scenes.flatMap { $0.windows }.first
        guard let root = window?.rootViewController else { return nil }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        return top
    }

    /// 压到长边 ≤1280px（像素）再编码 JPEG q0.75：识图模型对分辨率不敏感（小票文字
    /// 在 1280 长边下仍清晰可读），相比 1600/q0.8 体积约减半，弱网上行时间同步减半
    fileprivate nonisolated static func compressedData(_ image: UIImage) -> Data? {
        // image.size 是点，先换算成像素（@3x 截图 390×844pt 实为 1170×2532px）
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longEdge = max(pixelWidth, pixelHeight)
        let maxEdge: CGFloat = 1280
        if longEdge > maxEdge {
            let ratio = maxEdge / longEdge
            let newSize = CGSize(width: pixelWidth * ratio, height: pixelHeight * ratio)
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            let scaled = UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
            return scaled.jpegData(compressionQuality: 0.75)
        }
        return image.jpegData(compressionQuality: 0.75)
    }
}

/// PHPicker 回调：统一在 didFinishPicking 里关闭相册（取消/选完同一路径），
/// 收集完图片在主线程回调。放在枚举外（不继承 @MainActor 隔离），与 PhotoPicker.Coordinator 同构。
private final class ReceiptPickerDelegate: NSObject, PHPickerViewControllerDelegate {
    private let onFinished: ([Data]) -> Void

    init(onFinished: @escaping ([Data]) -> Void) {
        self.onFinished = onFinished
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        // 关闭只在这里做一次（取消/选完同一路径）：绝不再让 SwiftUI binding 关第二次
        picker.dismiss(animated: true)

        let providers = results.map(\.itemProvider).filter { $0.canLoadObject(ofClass: UIImage.self) }
        guard !providers.isEmpty else {
            onFinished([])
            return
        }

        // loadObject 回调在后台线程且并发到达：用锁保护的槽位数组按序收集
        let lock = NSLock()
        var slots = [Data?](repeating: nil, count: providers.count)
        let group = DispatchGroup()

        for (index, provider) in providers.enumerated() {
            group.enter()
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                if let image = object as? UIImage {
                    let data = ReceiptPhotoPickerPresenter.compressedData(image)
                    lock.lock()
                    slots[index] = data
                    lock.unlock()
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            self.onFinished(slots.compactMap { $0 })
        }
    }
}

extension ReceiptRecognizer.Recognized {
    /// 把识别结果包装成一条「待新增」的交易，交给 TransactionEditView 预填。
    /// id 用 UUID（新增模式不会用到真实 id）。
    /// 可选传入兜底解析后的分类/账户（与批量落库口径一致），不传则用识别原值。
    func asPrefillTransaction(categoryId: String? = nil, sourceAccountId: String? = nil) -> Transaction {
        let amount = sourceAmount ?? 0
        return Transaction(
            id: UUID().uuidString,
            type: type,
            categoryId: categoryId ?? self.categoryId,
            category: nil,
            time: time ?? Int64(Date().timeIntervalSince1970),
            utcOffset: nil,
            sourceAccountId: sourceAccountId ?? self.sourceAccountId,
            sourceAccount: nil,
            destinationAccountId: destinationAccountId,
            destinationAccount: nil,
            sourceAmount: amount,
            destinationAmount: destinationAmount,
            hideAmount: nil,
            tagIds: tagIds,
            comment: comment,
            installmentPlanId: nil,
            installmentIndex: nil,
            installmentCount: nil,
            editable: nil,
            geoLocation: nil
        )
    }
}

/// 行内就地修改的目标：金额 / 备注。共用一个 sheet，按 case 分派内容——
/// iOS 15 上同一视图挂多个 .sheet 只有最后注册的生效，分开会导致其中一个静默失效。
enum InlineEditTarget: Identifiable {
    case amount(ReceiptRecognizer.Recognized)
    case note(ReceiptRecognizer.Recognized)

    var id: String {
        switch self {
        case .amount(let item): return "amount-\(item.id)"
        case .note(let item): return "note-\(item.id)"
        }
    }
}

/// 金额就地修改：数字键盘输入「元」，保存时转 int64 分回写识别结果。
/// 场景：语音识别对长数字可能转写错（如「六千六百零六」→「666￥0」），
/// 确认页点金额直接改，不必整条删掉重说。
///
/// 这版修掉了原实现「怪」的两个根源：
/// ① 原来 onAppear 就把原金额填进输入框，点进去直接打字变成在旧值后面追加
///    （6606 → 66063），必须先手动删干净；现在输入框留空，原金额只作占位提示，
///    留空保存 = 保持原值，永远不会误改；
/// ② 原来不自动聚焦、键盘上也没有「完成」，只能伸出拇指去够导航栏；
///    现在进页即聚焦，键盘工具栏带「完成」，边输边显示「将改为 ¥…」。
struct AmountEditSheet: View {
    let initialCents: Int64
    let onSave: (Int64) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                Text("识别金额可能不准，请核对修改")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .padding(.top, 20)

                TextField(Self.yuanString(initialCents), text: $text)
                    .keyboardType(.decimalPad)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .focused($focused)
                    // 输入即过滤：只留数字与一个小数点、小数最多两位。
                    // 非法字符不落到 binding 上，确定按钮不会忽明忽暗
                    .onChange(of: text) { newValue in
                        let cleaned = Self.sanitize(newValue)
                        if cleaned != newValue { text = cleaned }
                    }
                    .padding(.vertical, 14)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                    .padding(.horizontal, 24)

                Text(hintText)
                    .font(.caption)
                    .foregroundColor(Color(.tertiaryLabel))

                Spacer()
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("修改金额")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focused = false }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("确定") {
                        if let cents = parsedCents, cents > 0 { onSave(cents) }
                        dismiss()
                    }
                    .disabled(!canConfirm)
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            // sheet 转场没结束就抢焦点会被系统忽略（iOS 15），稍等再聚焦
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { focused = true }
        }
    }

    /// 空输入直接确定 = 保持原值，允许；有输入则必须是有效正数
    private var canConfirm: Bool {
        if text.isEmpty { return true }
        return (parsedCents ?? 0) > 0
    }

    private var hintText: String {
        if text.isEmpty {
            return "留空保存 = 保持原金额 \(AmountFormat.format(initialCents))"
        }
        if let cents = parsedCents, cents > 0 {
            return "将改为 \(AmountFormat.format(cents))"
        }
        return "请输入大于 0 的金额，最多两位小数"
    }

    /// 输入的「元」→ 分（四舍五入到 0 位小数）；解析失败返回 nil
    private var parsedCents: Int64? {
        let cleaned = text.trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty, let yuan = Decimal(string: cleaned) else { return nil }
        let handler = NSDecimalNumberHandler(roundingMode: .plain, scale: 0,
                                             raiseOnExactness: false, raiseOnOverflow: false,
                                             raiseOnUnderflow: false, raiseOnDivideByZero: false)
        return NSDecimalNumber(decimal: yuan * 100)
            .rounding(accordingToBehavior: handler)
            .int64Value
    }

    /// 只保留数字和一个小数点，小数最多两位、整数最多 8 位（与后端上限一致）
    private static func sanitize(_ input: String) -> String {
        var out = ""
        var dotUsed = false
        var fractionDigits = 0
        for ch in input {
            if ch.isASCII && ch.isNumber {
                if dotUsed {
                    guard fractionDigits < 2 else { continue }
                    fractionDigits += 1
                } else {
                    guard out.count < 8 else { continue }
                }
                out.append(ch)
            } else if ch == "." || ch == "," {
                guard !dotUsed else { continue }
                if out.isEmpty { out = "0" }
                dotUsed = true
                out.append(".")
            }
        }
        return out
    }

    /// 分 → 去尾零的「元」字符串（660600→"6606"，660650→"6606.5"）
    private static func yuanString(_ cents: Int64) -> String {
        let yuan = NSDecimalNumber(value: cents).dividing(by: 100)
        return yuan.stringValue
    }
}

/// 备注就地编辑：多行输入，保存后回写识别结果（清空则落库不带备注）。
/// 原来备注只能进 ✎ 完整编辑页改，改一句备注要重走一遍表单；现在点备注直接改。
struct NoteEditSheet: View {
    let initialText: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool
    /// 备注上限：确认页一行显示，60 字足够，也免得落库被后端裁
    private let limit = 60

    init(initialText: String, onSave: @escaping (String) -> Void) {
        self.initialText = initialText
        self.onSave = onSave
        _text = State(initialValue: initialText)
    }

    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("例如：午餐、加油、房租…")
                            .font(.system(size: 16))
                            .foregroundColor(Color(.tertiaryLabel))
                            .padding(.top, 10)
                            .padding(.leading, 6)
                    }
                    TextEditor(text: $text)
                        .font(.system(size: 16))
                        .focused($focused)
                        .onChange(of: text) { newValue in
                            if newValue.count > limit { text = String(newValue.prefix(limit)) }
                        }
                }
                .frame(minHeight: 150)
                .padding(8)
                .background(Color(.secondarySystemGroupedBackground))
                .cornerRadius(12)

                HStack {
                    Text("\(text.count)/\(limit)")
                        .font(.caption)
                        .foregroundColor(Color(.tertiaryLabel))
                    Spacer()
                    if !text.isEmpty {
                        Button("清空") { text = "" }
                            .font(.footnote)
                            .foregroundColor(Theme.brand)
                    }
                }

                Spacer()
            }
            .padding(16)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focused = false }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    // 注意用 Text.bold()：Button.bold() 是 iOS 16 才有的修饰符
                    Button {
                        onSave(text)
                        dismiss()
                    } label: {
                        Text("保存").bold()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { focused = true }
        }
    }
}
