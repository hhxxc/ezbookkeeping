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

    private var pollTask: Task<Void, Never>?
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

    /// 创建识图任务（截屏自动入队 / 分享扩展 / 手动选图）
    func enqueue(images: [Data], source: String) async {
        guard !images.isEmpty else { return }

        lastError = nil

        do {
            let created = try await RecognitionTaskService.create(images: images, source: source)
            let ids = Set(created.map { $0.taskId })
            tasks.removeAll { ids.contains($0.taskId) }
            tasks.insert(contentsOf: created, at: 0)
            showList = true
            startPollingIfNeeded()
        } catch {
            lastError = Self.describe(error)
            showList = true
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
            if !latest.contains(where: { $0.isActive }) {
                stopPolling()
            }
        } catch {
            // 轮询失败保持网络抖动容错，下个周期再试；不清空已有列表
        }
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
