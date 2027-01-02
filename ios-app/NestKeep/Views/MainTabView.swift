import SwiftUI

/// 底部导航的 5 个位置（与手机端 Web 的 `main-tabbar` 一一对应）
enum MainTab: Int, CaseIterable {
    case list        // 详情（Web 的 Details）
    case accounts    // 账户
    case add         // 中央加号（非页面，点击弹新增交易）
    case statistics  // 统计
    case settings    // 设置

    var title: String {
        switch self {
        case .list: return "详情"
        case .accounts: return "账户"
        case .add: return ""
        case .statistics: return "统计"
        case .settings: return "设置"
        }
    }

    /// 自绘图标资源名（Assets.xcassets/HomeIcons）
    /// 语义：详情=明细行 / 账户=钱包 / 加号=十字 / 统计=三柱 / 设置=8 齿齿轮
    /// 规格见 design/ui-icons/NestKeep-主页图标规格.md
    var icon: String {
        switch self {
        case .list: return "tab-detail"           // 原 SF: list.bullet
        case .accounts: return "tab-accounts"     // 原 SF: creditcard（改钱包：账户含现金/余额/投资）
        case .add: return "tab-add"               // 原 SF: plus
        case .statistics: return "tab-statistics" // 原 SF: chart.pie（改三柱：饼图在 22pt 扇区会糊）
        case .settings: return "tab-settings"     // 原 SF: gearshape
        }
    }
}

/// 跨 Tab 的账单筛选请求（保留机制：统计页下钻已改为统计 Tab 内原生 push，
/// 不再经由本路由；留作后续跨 Tab 跳账单列表的通道）
struct TransactionFilterRequest: Equatable {
    var type: Int = 0
    var categoryIds: [String] = []
    var accountIds: [String] = []
    var startDate: Date?
    var endDate: Date?
    var keyword: String = ""
}

/// 跨 Tab 路由：持有当前选中 Tab 与「待应用到账单列表的筛选」。
/// 注意：统计页下钻账单明细不再走这里（改为统计 Tab 内 NavigationView push）。
final class TabRouter: ObservableObject {
    @Published var selection: MainTab = .list
    /// 待应用筛选（每次写一个新的 struct，账单页 onChange 检测到非 nil 就应用并清空）
    @Published var pendingTransactionFilter: TransactionFilterRequest?

    /// 发起「切换到账单列表并应用筛选」
    func routeToTransactionList(_ request: TransactionFilterRequest) {
        pendingTransactionFilter = request
        selection = .list
    }
}

/// 主界面：底部 5 位导航（详情 / 账户 / 中央加号 / 统计 / 设置）。
/// 结构与手机端 Web 的 `HomePage.vue` 底部 tabbar 完全对齐：
/// 启动落在「详情」页（Web 的首页内容并入该页顶部），中央加号是记账主入口，
/// 短按新增交易、长按弹出模板快捷菜单。
struct MainTabView: View {
    /// 观察主题：无参数子视图在父级重绘时会被 SwiftUI 跳过（结构身份未变），
    /// 必须自己观察 ThemeManager 才能在切主题时立即重绘换色
    @ObservedObject private var theme = ThemeManager.shared
    @StateObject private var router = TabRouter()
    @State private var showAdd = false
    /// 长按中央加号弹出的模板菜单
    @State private var showAddMenu = false
    @State private var showTemplates = false
    /// AI 识图直连流程（点入口直接拉起相册）
    @StateObject private var aiFlow = AIReceiptFlow()
    /// 语音记账流程（语音页 → 结果确认页）
    @StateObject private var voiceFlow = AIVoiceFlow()
    @ObservedObject private var serverSettings = ServerSettings.shared
    /// 截屏监听（ObservableObject，订阅 pendingBatch 弹提示）
    @ObservedObject private var screenshotWatcher = ScreenshotWatcher.shared
    /// 分享扩展深链中转（订阅待识别图片，非空时直接创建识图任务）
    @ObservedObject private var shareRelay = ShareReceiptRelay.shared
    /// 异步识图任务中心（截屏/分享/手动入口统一建任务，列表进度与推送深链）
    @ObservedObject private var taskCenter = RecognitionTaskCenter.shared
    @Environment(\.scenePhase) private var scenePhase
    /// 本次启动是否已经自动打开过记账页（秒开模式只在启动时触发一次）
    @State private var didLaunchToEdit = false

    /// 底部导航条内容高度（不含底部安全区）。
    /// 通过环境值下发，供从页面内推入的二级页 / sheet 复用（它们自身在 tab 层级之外）。
    /// 页面滚动内容的避让不再依赖此值：底栏本体挂在 `safeAreaInset(edge: .bottom)` 上，
    /// SwiftUI 自动为所有滚动内容留出「栏高 + 底部安全区」。
    static let barContentHeight: CGFloat = 49

    var body: some View {
        ZStack {
            // 页面容器：用 ZStack 保活所有页面，切 Tab 不丢状态（贴近 F7 页面栈行为）。
            // Tab 点击**无动画**即时切换（用户要求）：非选中页原位置 opacity 0 隐藏。
            // 旧实现用 offset 把非选中页平移一整屏宽停靠到屏幕外——每次切换四页同时
            // 大规模位移会引发一帧重排/闪烁（用户反馈「屏幕抖一下」），改纯透明度切换
            // 后页面原地不动，只翻可见性，无任何位移。
            ZStack {
                TransactionsView(showAdd: $showAdd)
                    .environmentObject(router)
                    .opacity(router.selection == .list ? 1 : 0)
                    .allowsHitTesting(router.selection == .list)
                    .zIndex(router.selection == .list ? 1 : 0)

                AccountsView()
                    .environmentObject(router)
                    .opacity(router.selection == .accounts ? 1 : 0)
                    .allowsHitTesting(router.selection == .accounts)
                    .zIndex(router.selection == .accounts ? 1 : 0)

                StatisticsView()
                    .environmentObject(router)
                    .opacity(router.selection == .statistics ? 1 : 0)
                    .allowsHitTesting(router.selection == .statistics)
                    .zIndex(router.selection == .statistics ? 1 : 0)

                SettingsView()
                    .opacity(router.selection == .settings ? 1 : 0)
                    .allowsHitTesting(router.selection == .settings)
                    .zIndex(router.selection == .settings ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 固定式底部导航：挂在 safeAreaInset 上占据真实布局空间（非悬浮），
            // 滚动内容自动避让，背景延伸进底部安全区（Home 指示条区域同色）。
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MainTabBar(selection: $router.selection) {
                showAdd = true
            } onAddLongPress: {
                showAddMenu = true
            }
        }
        .environment(\.mainTabBarInset, Self.barContentHeight)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        // 新增交易（短按加号 / 各页里的新增入口共用）
        .sheet(isPresented: $showAdd) {
            TransactionEditView(transaction: nil)
        }
        // 长按加号：模板快捷菜单（对齐 Web 的 template-popover-menu）
        .confirmationDialog("快捷记账", isPresented: $showAddMenu, titleVisibility: .visible) {
            Button("记一笔") { showAdd = true }
            Button("模板与计划账单") { showTemplates = true }
            // 入口常驻（不再按 server_settings 门控）：开关拉取失败会让菜单项消失难排查；
            // 后端未开启对应能力时进去会收到明确报错
            Button("AI 识图记账") { taskCenter.pickAndEnqueue() }
            Button("语音记账") { voiceFlow.start() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("选择记账方式")
        }
        // 识别结果确认页（AIReceiptView）：任务完成后再进来核对入账，关闭后通知首页刷新
        .modifier(AIReceiptFlowModifier(flow: aiFlow, onReceiptDismiss: {
            NotificationCenter.default.post(name: .transactionsChanged, object: nil)
        }))
        // 语音记账：语音页 → 结果确认页；关闭后通知首页刷新
        .modifier(AIVoiceFlowModifier(flow: voiceFlow, onResultsDismiss: {
            NotificationCenter.default.post(name: .transactionsChanged, object: nil)
        }))
        // 识图任务列表：整页呈现（不使用 sheet 抽屉样式）
        .fullScreenCover(isPresented: $taskCenter.showList) {
            RecognitionTasksView()
        }
        .sheet(isPresented: $showTemplates) {
            NavigationView {
                TemplatesView()
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("完成") { showTemplates = false }
                        }
                    }
            }
        }
        // 启动时静默检查更新（有间隔节流，失败不打扰）
        .onAppear {
            StartupMetrics.shared.markOnce("main-first-frame")
            openEditorOnLaunchIfNeeded()
        }
        // 订阅截屏批次：自动创建识图任务并打开任务列表（不再弹确认窗等手动点「识别」）
        .onReceive(screenshotWatcher.$pendingBatch) { batch in
            guard !batch.isEmpty else { return }
            screenshotWatcher.clearPending()
            Task { @MainActor in
                await taskCenter.enqueue(images: batch, source: "screenshot")
            }
        }
        // 订阅分享扩展深链：直接创建识图任务（完成后推送，不再同步等待识别）
        .onReceive(shareRelay.$pendingImages) { datas in
            guard !datas.isEmpty else { return }
            shareRelay.clear()
            Task { @MainActor in
                await taskCenter.enqueue(images: datas, source: "share")
            }
        }
        .task {
            // 截图补扫优先级最高：不等服务端设置/主题/更新检查等网络任务，先立刻扫相册建任务
            screenshotWatcher.requestScan()
            await ServerSettings.shared.loadIfNeeded()
            StartupMetrics.shared.markOnce("server-settings")
            await ThemeManager.shared.syncFromCloud()
            await UpdateStore.shared.autoCheckIfNeeded()
            await taskCenter.refresh()
        }
        // 回前台补拉服务端设置：冷启动拉取失败（隧道未就绪等）会导致
        // 「AI 识图」入口整个会话消失，回前台自愈一次。
        // 同时回前台也检查更新：App 常驻后台不杀的话，原逻辑只有冷启动才检查，
        // 新版本要等杀后台重启才提醒；内部 5 分钟节流，频繁切前后台不会狂打 API，
        // 同版本只弹一次横幅（updateNotifiedVersionKey），不会反复打扰
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                // 切回前台第一时间补扫新截图（优先级最高，不排在网络刷新之后）
                screenshotWatcher.requestScan()
                // 回前台重新判定是否可走家庭局域网直连（Wi-Fi 切换/回前台即时生效）
                AppSettings.shared.refreshLANSelection()
                // 后台期间完成的任务回前台立即刷新并自动入账
                Task { await taskCenter.refresh() }
                Task { await ServerSettings.shared.refreshIfNeeded() }
                Task { await UpdateStore.shared.autoCheckIfNeeded() }
                // iOS 15 兜底自愈：若上一次 modal 转场被打断（表现为整页点不动、只能杀 App），
                // 用户切后台再回来时这里清一次残留的幽灵 presentation，界面自己就恢复了。
                // 判定条件从严（无转场进行中/无嵌套/view 不在屏上），不会误关正常 sheet。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    AIReceiptFlow.healStuckPresentation()
                }
                // 分享扩展写完图后无法主动唤醒 App（iOS 限制），用户切回巢记时
                // 在这里消费 App Group 里的待识别图片并创建识图任务。
                if ShareReceiptStore.hasPendingImages() {
                    let datas = ShareReceiptStore.consumePendingImages()
                    if !datas.isEmpty {
                        Task { @MainActor in
                            await taskCenter.enqueue(images: datas, source: "share")
                        }
                    }
                }
            }
        }
    }

    /// 秒开模式：设置了「启动直接记账」时，主界面一出现就拉起记账页。
    /// 只在本次启动触发一次；有图片等着识别（分享扩展 / 截屏）时让位给识图流程。
    private func openEditorOnLaunchIfNeeded() {
        guard !didLaunchToEdit, UserDefaults.standard.bool(forKey: "nestkeep.launchToEdit") else { return }
        didLaunchToEdit = true
        guard !ShareReceiptStore.hasPendingImages(), !screenshotWatcher.hasPendingBatch,
              shareRelay.pendingImages.isEmpty else { return }
        // 等首帧布局稳定再弹，避免 onAppear 当帧弹 sheet 被系统丢弃
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            showAdd = true
        }
    }
}

// MARK: - 底部导航避让（环境值）

private struct MainTabBarInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// 浮层底部导航占用的高度；页面用它给滚动内容留出底部空白
    var mainTabBarInset: CGFloat {
        get { self[MainTabBarInsetKey.self] }
        set { self[MainTabBarInsetKey.self] = newValue }
    }
}

/// 底部导航栏的固定底色（与页面背景 systemGroupedBackground 同色：亮 #F2F2F7 / 暗 #1C1C1E）
private let tabBarBackgroundColor = Color(UIColor.systemGroupedBackground)

/// 底部 5 位导航栏。**固定式**底栏（对齐系统 Tab Bar 形态，非悬浮胶囊）：
/// 全宽不透明背景 + 顶部细分隔线，5 等分布局；
/// 中央加号是内嵌的主色圆钮（42×42），长按弹模板快捷菜单。
struct MainTabBar: View {
    @Binding var selection: MainTab
    let onAddTap: () -> Void
    let onAddLongPress: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // 顶部分隔细线（与页面内容分界）
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            HStack(spacing: 0) {
                ForEach(MainTab.allCases, id: \.rawValue) { tab in
                    if tab == .add {
                        addButton
                    } else {
                        tabButton(tab)
                    }
                }
            }
            .frame(height: 48)
            .padding(.horizontal, 4)
        }
        .background(
            tabBarBackgroundColor
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func tabButton(_ tab: MainTab) -> some View {
        Button {
            // 无动画即时切换（用户要求底栏点击不要动画）
            selection = tab
        } label: {
            VStack(spacing: 2) {
                // 自绘矢量图标：22pt（原 SF 20pt 字号字形约 17pt，此处墨迹 16pt，视觉持平）
                Image.homeIcon(tab.icon, size: 22)
                Text(tab.title)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundColor(selection == tab ? Theme.brand : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 中央加号：主色圆钮，内嵌在栏内（不再上探悬浮）
    private var addButton: some View {
        Button {
            onAddTap()
        } label: {
            // 自绘加号：26pt（源图线宽 2.6pt，缩到 26 后视觉 2.82pt）
            // 原 SF "plus" 22pt semibold 字形约 17pt，此处墨迹 16.9pt，视觉持平；
            // 白字压在渐变实心圆上，线宽必须比其余图标粗，否则会被底色吃掉重量
            Image.homeIcon("tab-add", size: 26)
                .foregroundColor(.white)
                .frame(width: 42, height: 42)
                .background(
                    Circle()
                        .fill(
                            LinearGradient(colors: [Theme.brand, Theme.brand.opacity(0.82)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                        .shadow(color: Theme.brand.opacity(0.32), radius: 5, x: 0, y: 3)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        // 长按弹出模板快捷菜单（对应 Web 的 @taphold）
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                .onEnded { _ in onAddLongPress() }
        )
    }
}
