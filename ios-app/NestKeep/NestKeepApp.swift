import SwiftUI

@main
struct NestKeepApp: App {
    @StateObject private var auth = AuthManager.shared
    @StateObject private var settings = AppSettings.shared

    init() {
        // 全局隐藏滚动指示条（上下滑动时右侧不出现滚动条）。
        // 用 UIAppearance 兼容旧 SDK（.indicator(.hidden) 需更新的 SDK），
        // 对之后创建的所有 UIScrollView（List/ScrollView/Form）生效。
        UIScrollView.appearance().showsVerticalScrollIndicator = false
        UIScrollView.appearance().showsHorizontalScrollIndicator = false
        // 冷启动打点：此刻已包含 @StateObject 属性初始化（AuthManager Keychain 恢复等）
        StartupMetrics.shared.markOnce("app-init")
        // 强制在明确的 MainActor 上下文初始化截屏监听单例：它的 static let shared
        // 是 @MainActor 隔离，若只在 MainTabView(struct) 的默认成员初始化器里惰性访问，
        // 非隔离上下文可能导致初始化延迟/失败，通知注册不上，截屏永远无反应。
        _ = ScreenshotWatcher.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(auth)
                .environmentObject(settings)
                // 深链：Share Extension 通过 nestkeep://receipt 唤醒，读 App Group
                // 待识别图片 → 中转给 MainTabView 进识图页。
                .onOpenURL { url in
                    handleOpenURL(url)
                }
        }
    }

    /// 处理深链：nestkeep://receipt（分享扩展分享图片唤醒）与
    /// nestkeep://recognition-task/<taskId>（Bark 完成推送点击打开对应识图任务）。
    private func handleOpenURL(_ url: URL) {
        guard url.scheme == "nestkeep" else { return }

        if url.host == "receipt" {
            ShareReceiptRelay.shared.deliverFromShareExtension()
        } else if url.host == "recognition-task" {
            let taskId = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !taskId.isEmpty else { return }
            Task { @MainActor in
                RecognitionTaskCenter.shared.handleDeepLink(taskId: taskId)
            }
        }
    }
}
