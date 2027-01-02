import Foundation
import Combine

/// 识图任务中心：统一管理异步识图任务的创建、列表轮询与推送/深链打开。
/// 截屏监听、分享扩展、手动「AI 识图」入口都走这里建任务，不再同步等识别结果。
@MainActor
final class RecognitionTaskCenter: ObservableObject {
    static let shared = RecognitionTaskCenter()

    /// 最近的识图任务（新→旧）
    @Published private(set) var tasks: [RecognitionTask] = []
    /// 是否正在展示任务列表页（MainTabView 挂 sheet）
    @Published var showList = false
    /// Bark 通知点击带来的待打开任务 id
    @Published var pendingOpenTaskId: String?
    /// 最近一次列表/创建的错误提示
    @Published var lastError: String?
    @Published private(set) var isLoading = false
    /// 已入账的识图任务（taskId → 入账笔数，本地持久化；列表显示「已入账」状态并防重复添加）
    @Published private(set) var importedCounts: [String: Int] = [:]
    /// 自动入账的提示文案（taskId → 失败/部分失败说明），成功不显示
    @Published private(set) var autoImportNotes: [String: String] = [:]

    private var pollTask: Task<Void, Never>?
    /// 正在自动入账的任务 id（防重复并发提交）
    private var autoImportingIds: Set<String> = []
    /// 自动入账失败过的任务 id（不再自动重试，避免死循环；点开可手动入账）
    private var autoImportFailedIds: Set<String> = []
    private static let importedDefaultsKey = "nestkeep.recognition.importedCounts"

    private init() {
        if let saved = UserDefaults.standard.dictionary(forKey: Self.importedDefaultsKey) {
            var counts: [String: Int] = [:]
            for (key, value) in saved {
                if let number = value as? NSNumber {
                    counts[key] = number.intValue
                } else if let intValue = value as? Int {
                    counts[key] = intValue
                }
            }
            importedCounts = counts
        }
    }

    var activeCount: Int {
        tasks.filter { $0.isActive }.count
    }

    var hasActiveTasks: Bool { activeCount > 0 }

    /// 打开任务列表并立即刷新
    func openList() {
        showList = true
        Task { await refresh() }
    }

    /// Bark 通知点击 `nestkeep://recognition-task/<taskId>` 深链
    func handleDeepLink(taskId: String) {
        pendingOpenTaskId = taskId
        showList = true
        Task { await refresh() }
    }

    /// 点「AI 识图」：选图后直接建异步任务（不等待识别完成）
    func pickAndEnqueue() {
        ReceiptPhotoPickerPresenter.present(selectionLimit: 9) { [weak self] datas in
            guard !datas.isEmpty else { return }
            Task { @MainActor in
                await self?.enqueue(images: datas, source: "manual")
            }
        }
    }

    /// 待上传批次：多来源同时入队时按优先级（截图最高）串行上传
    private struct PendingUpload {
        let sequence: Int
        let images: [Data]
        let source: String
        let continuation: CheckedContinuation<Void, Never>
    }

    private var pendingUploads: [PendingUpload] = []
    private var uploadSequence = 0
    private var isProcessingUploads = false

    private static func uploadPriority(_ source: String) -> Int {
        // 截图后自动入队的上传优先级最高，先于手动选图/分享扩展上传
        source == "screenshot" ? 0 : 1
    }

    /// 创建识图任务（截屏自动入队 / 分享扩展 / 手动选图）
    /// 同一时刻多个批次入队时按来源优先级串行上传，确保截图任务不会被别的上传压在后面
    func enqueue(images: [Data], source: String) async {
        guard !images.isEmpty else { return }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            uploadSequence += 1
            pendingUploads.append(PendingUpload(
                sequence: uploadSequence,
                images: images,
                source: source,
                continuation: continuation
            ))
            pendingUploads.sort { lhs, rhs in
                let lp = Self.uploadPriority(lhs.source)
                let rp = Self.uploadPriority(rhs.source)
                return lp != rp ? lp < rp : lhs.sequence < rhs.sequence
            }
            processNextUploadIfNeeded()
        }
    }

    private func processNextUploadIfNeeded() {
        guard !isProcessingUploads, !pendingUploads.isEmpty else { return }
        isProcessingUploads = true
        let item = pendingUploads.removeFirst()

        Task { @MainActor in
            await self.performUpload(images: item.images, source: item.source)
            item.continuation.resume()
            self.isProcessingUploads = false
            self.processNextUploadIfNeeded()
        }
    }

    private func performUpload(images: [Data], source: String) async {
        lastError = nil

        do {
            let created = try await RecognitionTaskService.create(images: images, source: source)
            let ids = Set(created.map { $0.taskId })
            tasks.removeAll { ids.contains($0.taskId) }
            tasks.insert(contentsOf: created, at: 0)
            // 只有手动选图才自动打开任务列表；截屏/分享扩展等自动入队保持静默，
            // 进度走首页「识图任务」卡片，完成后自动入账。
            // （此前无条件 showList=true，冷启动补扫到相册截图后整页弹出识图页，
            // 表现为「一打开 App 就弹识图」）
            if source == "manual" {
                showList = true
            }
            startPollingIfNeeded()
        } catch {
            lastError = Self.describe(error)
            if source == "manual" {
                showList = true
            }
        }
    }

    /// 拉取任务列表
    func refresh() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let latest = try await RecognitionTaskService.list()
            tasks = latest
            mergeImportedCounts(from: latest)
            lastError = nil
            processAutoImports(latest)
            if latest.contains(where: { $0.isActive }) {
                startPollingIfNeeded()
            } else {
                stopPolling()
            }
        } catch {
            if tasks.isEmpty {
                lastError = Self.describe(error)
            }
        }
    }

    /// 删除任务
    func delete(_ task: RecognitionTask) async {
        do {
            _ = try await RecognitionTaskService.delete(taskId: task.taskId)
            tasks.removeAll { $0.taskId == task.taskId }
            importedCounts.removeValue(forKey: task.taskId)
            persistImportedCounts()
        } catch {
            lastError = Self.describe(error)
        }
    }

    /// 撤销该任务的自动入账：删除已创建的交易、重置入账状态并通知首页刷新
    func undoImport(taskId: String) async -> String? {
        do {
            let updated = try await RecognitionTaskService.undoImport(taskId: taskId)
            if let idx = tasks.firstIndex(where: { $0.taskId == taskId }) {
                tasks[idx] = updated
            }
            importedCounts.removeValue(forKey: taskId)
            persistImportedCounts()
            NotificationCenter.default.post(name: .transactionsChanged, object: nil)
            return nil
        } catch {
            return Self.describe(error)
        }
    }

    /// 保存审阅批注（空文本即清除），成功后用服务端返回更新本地任务
    func saveReview(taskId: String, note: String) async -> String? {
        do {
            let updated = try await RecognitionTaskService.review(taskId: taskId, reviewNote: note)
            if let idx = tasks.firstIndex(where: { $0.taskId == taskId }) {
                tasks[idx] = updated
            }
            return nil
        } catch {
            return Self.describe(error)
        }
    }

    /// 标记任务已入账（从识别结果确认页成功添加交易后调用），并回写后端保存训练标签
    func markImported(taskId: String,
                      count: Int,
                      transactions: [ReceiptRecognizer.Recognized],
                      transactionIds: [String]) {
        guard count > 0 else { return }
        importedCounts[taskId] = count
        persistImportedCounts()

        Task {
            do {
                _ = try await RecognitionTaskService.markImported(
                    taskId: taskId,
                    transactions: transactions,
                    transactionIds: transactionIds
                )
            } catch {
                self.lastError = "已入账，但回写训练标签失败：\(Self.describe(error))"
            }
        }
    }

    /// 把服务端记录的人工确认入账状态合并进本地缓存（重装/换设备也能显示已入账）
    private func mergeImportedCounts(from latest: [RecognitionTask]) {
        var changed = false
        for task in latest {
            if let serverCount = task.importedCount, serverCount > 0, importedCounts[task.taskId] != serverCount {
                importedCounts[task.taskId] = serverCount
                changed = true
            }
        }
        if changed {
            persistImportedCounts()
        }
    }

    /// 该任务已入账的笔数（0 表示尚未入账）
    func importedCount(for taskId: String) -> Int {
        importedCounts[taskId] ?? 0
    }

    private func persistImportedCounts() {
        UserDefaults.standard.set(importedCounts, forKey: Self.importedDefaultsKey)
    }

    /// 刷新完成后的任务（深链消费用）
    func consumePendingDeepLinkIfReady() -> RecognitionTask? {
        guard let pendingId = pendingOpenTaskId,
              let task = tasks.first(where: { $0.taskId == pendingId }),
              task.isCompleted else {
            return nil
        }
        pendingOpenTaskId = nil
        return task
    }

    private func startPollingIfNeeded() {
        guard hasActiveTasks, pollTask == nil else { return }

        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled else { break }
                await self.pollOnce()
            }
        }
    }

    private func pollOnce() async {
        do {
            let latest = try await RecognitionTaskService.list()
            tasks = latest
            mergeImportedCounts(from: latest)
            lastError = nil
            processAutoImports(latest)
            if !latest.contains(where: { $0.isActive }) {
                stopPolling()
            }
        } catch {
            // 轮询失败保持网络抖动容错，下个周期再试；不清空已有列表
        }
    }

    // MARK: - 识别完成后自动入账

    /// 任务是否正在自动入账（列表显示「自动入账中…」）
    func isAutoImporting(_ taskId: String) -> Bool {
        autoImportingIds.contains(taskId)
    }

    /// 扫描已完成但未入账的任务，自动创建交易（不再需要手动点「确认添加」）
    private func processAutoImports(_ latest: [RecognitionTask]) {
        for task in latest where task.isCompleted {
            let taskId = task.taskId
            guard task.imported != true,
                  task.importUndone != true,
                  importedCounts[taskId] == nil,
                  !autoImportingIds.contains(taskId),
                  !autoImportFailedIds.contains(taskId),
                  let transactions = task.transactions, !transactions.isEmpty else { continue }

            autoImportingIds.insert(taskId)
            Task { @MainActor in
                await self.autoImport(taskId: taskId, transactions: transactions)
                self.autoImportingIds.remove(taskId)
            }
        }
    }

    private struct AutoImportOutcome: Sendable {
        let item: ReceiptRecognizer.Recognized
        let created: Transaction?
        let error: String?
    }

    private func autoImport(taskId: String, transactions: [ReceiptRecognizer.Recognized]) async {
        let accounts = (try? await AppDataStore.shared.getAccounts()) ?? []
        let categories = (try? await AppDataStore.shared.getCategories()) ?? []

        let prepared: [(item: ReceiptRecognizer.Recognized, categoryId: String, sourceAccountId: String, destinationAccountId: String?)] = transactions.map { item in
            let source = Self.resolveAccountId(item.sourceAccountId, accounts: accounts)
            let destination = item.transactionType == .transfer
                ? Self.resolveDestinationAccountId(source: source, destination: item.destinationAccountId, accounts: accounts)
                : nil
            return (item, Self.resolveCategoryId(item, categories: categories), source, destination)
        }

        let outcomes: [AutoImportOutcome] = await withTaskGroup(of: AutoImportOutcome.self) { group in
            for p in prepared {
                group.addTask {
                    await Self.createTransaction(item: p.item,
                                                 categoryId: p.categoryId,
                                                 sourceAccountId: p.sourceAccountId,
                                                 destinationAccountId: p.destinationAccountId)
                }
            }
            var result: [AutoImportOutcome] = []
            for await outcome in group {
                result.append(outcome)
            }
            return result
        }

        let succeeded = outcomes.filter { $0.created != nil }
        let failed = outcomes.filter { $0.created == nil }

        guard !succeeded.isEmpty else {
            let message = failed.first?.error ?? "自动入账失败"
            autoImportFailedIds.insert(taskId)
            autoImportNotes[taskId] = "自动入账失败：\(message)（点开可手动入账）"
            return
        }

        let createdItems = succeeded.compactMap { $0.created }
        // 本地优先：先把已创建的交易注入本机副本，首页立即刷新，随后后台整月同步兜底
        LocalLedgerStore.shared.insertTransactions(createdItems)
        NotificationCenter.default.post(
            name: .transactionsChanged,
            object: nil,
            userInfo: [Notification.Name.transactionsChangedAddedKey: createdItems]
        )

        markImported(taskId: taskId,
                     count: createdItems.count,
                     transactions: succeeded.map { $0.item },
                     transactionIds: createdItems.map { $0.id })

        if !failed.isEmpty {
            autoImportNotes[taskId] = "已自动入账 \(createdItems.count) 笔，\(failed.count) 笔保存失败"
        }
    }

    private nonisolated static func createTransaction(item: ReceiptRecognizer.Recognized,
                                                      categoryId: String,
                                                      sourceAccountId: String,
                                                      destinationAccountId: String?) async -> AutoImportOutcome {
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
            let created: Transaction = try await APIClient.shared.request(
                "/api/v1/transactions/add.json", method: .POST, body: req
            )
            return AutoImportOutcome(item: item, created: created, error: nil)
        } catch {
            return AutoImportOutcome(
                item: item,
                created: nil,
                error: (error as? APIError)?.errorDescription ?? error.localizedDescription
            )
        }
    }

    // MARK: - 分类/账户兜底解析（口径与 AIReceiptView 手动入账一致）

    private static func categoryType(for type: TransactionType) -> TransactionCategoryType? {
        switch type {
        case .income: return .income
        case .expense: return .expense
        case .transfer: return .transfer
        case .modifyBalance: return nil
        }
    }

    private static func usableCategory(_ id: String?, type: TransactionType, categories: [TransactionCategory]) -> Bool {
        guard let id = id, !id.isEmpty, let wantType = categoryType(for: type) else { return false }
        for c in categories {
            guard c.hidden != true, let subs = c.subCategories else { continue }
            if let hit = subs.first(where: { $0.id == id && $0.hidden != true }) {
                return hit.type == wantType.rawValue
            }
        }
        return false
    }

    private static func defaultCategoryId(for type: TransactionType, categories: [TransactionCategory]) -> String? {
        guard let wantType = categoryType(for: type) else { return "0" }
        guard let first = categories.first(where: { $0.type == wantType.rawValue && $0.hidden != true }) else { return nil }
        let subs = (first.subCategories ?? []).filter { $0.hidden != true }
        return subs.first?.id ?? first.id
    }

    private static func resolveCategoryId(_ item: ReceiptRecognizer.Recognized, categories: [TransactionCategory]) -> String {
        if item.transactionType == .modifyBalance { return "0" }
        if usableCategory(item.categoryId, type: item.transactionType, categories: categories) {
            return item.categoryId ?? ""
        }
        return defaultCategoryId(for: item.transactionType, categories: categories) ?? ""
    }

    private static func resolveAccountId(_ id: String?, accounts: [Account]) -> String {
        if let id = id, !id.isEmpty, accounts.contains(where: { $0.id == id }) { return id }
        return accounts.first?.id ?? ""
    }

    private static func resolveDestinationAccountId(source: String?, destination: String?, accounts: [Account]) -> String? {
        if let d = destination, !d.isEmpty, d != source, accounts.contains(where: { $0.id == d }) {
            return d
        }
        return accounts.first(where: { $0.id != source })?.id
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private static func describe(_ error: Error) -> String {
        if let apiError = error as? APIError {
            return apiError.errorDescription ?? "请求失败"
        }
        return error.localizedDescription
    }
}
