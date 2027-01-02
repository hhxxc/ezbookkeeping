import SwiftUI
import UIKit

/// 「我的」页：账号信息、App 版本、后端版本、检查更新、退出登录
struct SettingsView: View {
    @EnvironmentObject private var auth: AuthManager
    @ObservedObject private var updateStore = UpdateStore.shared
    @ObservedObject private var settings = AppSettings.shared

    @State private var showUpdateSheet = false
    @State private var showLogoutConfirm = false
    @State private var showServerSheet = false
    @State private var serverDraft = ""
    @State private var showLanSheet = false
    @State private var lanDraft = ""
    /// 秒开模式（对齐钱迹）：打开 App 直接进记账页
    @AppStorage("nestkeep.launchToEdit") private var launchToEdit = false

    var body: some View {
        NavigationView {
            List {
                // 账号
                Section {
                    if let user = auth.currentUser {
                        HStack(spacing: 12) {
                            // 真实头像（登录用户上传过头像时展示），否则回退占位图标
                            if let avatarURL = AvatarUploader.displayURL(for: user.avatar) {
                                CachedAsyncImage(url: avatarURL) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    placeholderAvatar
                                }
                                .frame(width: 44, height: 44)
                                .clipShape(Circle())
                            } else {
                                placeholderAvatar
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(user.nickname?.isEmpty == false ? user.nickname! : (user.username ?? "已登录"))
                                    .font(.headline)
                                if let email = user.email, !email.isEmpty {
                                    Text(email).font(.footnote).foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        Text("已登录").foregroundColor(.secondary)
                    }
                    NavigationLink {
                        ProfileEditView()
                    } label: {
                        Label("个人资料", systemImage: "person.text.rectangle")
                    }
                    // 服务器地址：已登录也可查看/修改（地址脏了不必退出登录才能修，
                    // 也是排查「hostname could not be found」类问题的第一入口）
                    Button {
                        serverDraft = settings.primaryServerURL.absoluteString
                        showServerSheet = true
                    } label: {
                        HStack {
                            Label("服务器地址", systemImage: "server.rack")
                            Spacer()
                            Text(settings.primaryServerURL.absoluteString)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .foregroundColor(.primary)
                    // 局域网地址：在家 Wi-Fi 下自动优先走局域网直连（更快），不可达自动回退外网
                    Button {
                        lanDraft = settings.lanServerURL?.absoluteString ?? ""
                        showLanSheet = true
                    } label: {
                        HStack {
                            Label("局域网地址（可选）", systemImage: "wifi")
                            Spacer()
                            Text(settings.lanServerURL?.absoluteString ?? "未设置")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .foregroundColor(.primary)
                    if settings.lanServerURL != nil {
                        HStack {
                            Image(systemName: settings.isUsingLAN ? "checkmark.circle.fill" : "globe")
                                .font(.footnote)
                                .foregroundColor(settings.isUsingLAN ? Theme.brand : .secondary)
                            Text(settings.isUsingLAN ? "当前：局域网直连" : "当前：外网地址（局域网不可达时自动回退）")
                                .font(.footnote)
                                .foregroundColor(settings.isUsingLAN ? Theme.brand : .secondary)
                            Spacer(minLength: 0)
                        }
                    }
                }

                // 数据管理
                Section(header: Text("数据管理")) {
                    NavigationLink {
                        CategoriesView()
                    } label: {
                        Label("分类管理", systemImage: "square.grid.2x2")
                    }
                    NavigationLink {
                        TagsView()
                    } label: {
                        Label("标签管理", systemImage: "tag")
                    }
                    NavigationLink {
                        TemplatesView()
                    } label: {
                        Label("模板与计划账单", systemImage: "doc.on.doc")
                    }
                    NavigationLink {
                        DataManagementView()
                    } label: {
                        Label("数据管理", systemImage: "externaldrive")
                    }
                }

                // 页面与显示
                Section(header: Text("页面与显示")) {
                    NavigationLink {
                        ThemePickerView()
                    } label: {
                        Label("主题外观", systemImage: "paintpalette")
                    }
                    NavigationLink {
                        PageSettingsView()
                    } label: {
                        Label("页面设置", systemImage: "slider.horizontal.3")
                    }
                    NavigationLink {
                        TextSizeSettingsView()
                    } label: {
                        Label("字号", systemImage: "textformat.size")
                    }
                    NavigationLink {
                        ReminderSettingsView()
                    } label: {
                        Label("记账提醒", systemImage: "bell.badge")
                    }
                    Toggle(isOn: $launchToEdit) {
                        Label("启动直接记账", systemImage: "bolt")
                    }
                    NavigationLink {
                        AccountCategoryOrderView()
                    } label: {
                        Label("账户类别顺序", systemImage: "arrow.up.arrow.down")
                    }
                    NavigationLink {
                        AccountFilterSettingsView(type: "homePageOverview", title: "概览统计账户")
                    } label: {
                        Label("概览统计账户", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    NavigationLink {
                        CategoryFilterSettingsView(type: "homePageOverview", title: "概览统计分类")
                    } label: {
                        Label("概览统计分类", systemImage: "square.grid.2x2")
                    }
                    NavigationLink {
                        TagFilterSettingsView()
                    } label: {
                        Label("标签筛选", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }

                // 安全
                Section(header: Text("安全")) {
                    NavigationLink {
                        AppLockSettingsView()
                    } label: {
                        Label("应用锁", systemImage: "lock.shield")
                    }
                    NavigationLink {
                        TwoFactorAuthView()
                    } label: {
                        Label("两步验证", systemImage: "lock.rotation")
                    }
                    NavigationLink {
                        SessionsView()
                    } label: {
                        Label("设备与会话", systemImage: "iphone")
                    }
                }

                // 显示与汇率
                Section(header: Text("显示与汇率")) {
                    NavigationLink {
                        HomeBackgroundSettingsView()
                    } label: {
                        Label("首页背景图", systemImage: "photo")
                    }
                    NavigationLink {
                        ExchangeRatesView()
                    } label: {
                        Label("汇率", systemImage: "arrow.left.arrow.right")
                    }
                    NavigationLink {
                        BrowserCacheSettingsView()
                    } label: {
                        Label("缓存管理", systemImage: "internaldrive")
                    }
                    NavigationLink {
                        CloudSyncSettingsView()
                    } label: {
                        Label("设置云同步", systemImage: "icloud")
                    }
                }

                // 版本与更新
                Section(header: Text("关于")) {
                    NavigationLink {
                        AboutView()
                    } label: {
                        Label("关于巢记", systemImage: "info.circle")
                    }

                    HStack {
                        Text("版本")
                        Spacer()
                        Text(UpdateChecker.currentAppVersion)
                            .foregroundColor(.secondary)
                        Text("v\(UpdateChecker.currentBuildNumber)")
                            .font(.caption)
                            .foregroundColor(.secondary.opacity(0.6))
                    }

                    if let sv = updateStore.serverVersion, let v = sv.version {
                        HStack {
                            Text("服务器")
                            Spacer()
                            Text(v).foregroundColor(.secondary)
                        }
                    }

                    Button {
                        showUpdateSheet = true
                        Task { await updateStore.checkNow() }
                    } label: {
                        HStack {
                            Text("检查更新")
                            Spacer()
                            if updateStore.isChecking {
                                ProgressView()
                            } else {
                                // 有新版时在右侧给个红点提示
                                if case .updateAvailable = updateStore.result {
                                    Circle().fill(Theme.expense).frame(width: 8, height: 8)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .foregroundColor(.primary)
                }

                // 退出登录
                Section {
                    Button(role: .destructive) {
                        showLogoutConfirm = true
                    } label: {
                        Text("退出登录").frame(maxWidth: .infinity)
                    }
                }
            }
            .listStyle(.insetGrouped)
            // 底部避让由 MainTabView 整页容器统一施加，此处不再重复叠加
            .navigationTitle("设置")
            // 紧凑居中标题（不设的话根页默认出大标题，与二级页观感不一致）
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showUpdateSheet) {
                UpdateResultSheet(updateStore: updateStore)
            }
            .sheet(isPresented: $showServerSheet) {
                ServerAddressSheet(serverURL: $serverDraft) { newValue in
                    settings.setServerURL(newValue)
                }
            }
            .sheet(isPresented: $showLanSheet) {
                LanAddressSheet(serverURL: $lanDraft) { newValue in
                    settings.setLanServerURL(newValue)
                }
            }
            .confirmationDialog("确认退出登录？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) { auth.logout() }
                Button("取消", role: .cancel) {}
            }
        }
        // 关键：显式指定 Stack 样式。iOS 15 的 NavigationView 默认走 DoubleColumn
        //（侧栏）样式，嵌在 MainTabView 的 ZStack 布局里时导航栏安全区会失效——
        // 栏体顶进状态栏，返回按钮/标题与时间、电量图标重叠（统计页 b95c25e9、
        // 账户页 8eafd403 是同一问题，当时改了自绘顶栏）。详情 Tab 的 NavigationView
        // 一直带 .stack，其二级页（账单明细/日历/区间详情）从未出现过重叠，
        // 因此设置 Tab 的全部二级页统一跟随 .stack 方案修复。
        .navigationViewStyle(.stack)
    }

    /// 无头像时的占位图标
    private var placeholderAvatar: some View {
        ZStack {
            Circle().fill(Theme.brand.opacity(0.12))
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 34))
                .foregroundColor(Theme.brand)
        }
        .frame(width: 44, height: 44)
        .clipShape(Circle())
    }
}

/// 服务器地址编辑弹层（设置页「服务器地址」行呼出）。
/// 保存按钮在地址不合法时禁用（normalizeServerURL 会拒绝含全角符号等
/// 脏字符的地址——它们能过 URL 解析但 DNS 永远失败），避免存进坏值。
struct ServerAddressSheet: View {
    @Binding var serverURL: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    /// 归一化后的结果（非法为 nil，用于禁用保存按钮）
    private var normalized: URL? { AppSettings.normalizeServerURL(serverURL) }

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("修改后立即生效。地址错误（如粘贴时混入全角符号）会导致所有请求失败：A server with the specified hostname could not be found。")) {
                    TextField("https://example.com", text: $serverURL)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
            }
            .navigationTitle("服务器地址")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if let url = normalized {
                            onSave(url.absoluteString)
                        }
                        dismiss()
                    }
                    .disabled(normalized == nil)
                }
            }
        }
        // 与外层一致：iOS 15 默认 DoubleColumn 在 sheet 里也会出现安全区异常
        .navigationViewStyle(.stack)
    }
}

/// 局域网地址编辑弹层（可留空清除）
struct LanAddressSheet: View {
    @Binding var serverURL: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String {
        serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 留空表示清除；非空必须是合法 http(s) 地址
    private var isValid: Bool {
        trimmed.isEmpty || AppSettings.normalizeLanServerURL(trimmed) != nil
    }

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("在家里的 Wi-Fi 下，如果该地址可达会自动优先使用局域网直连（更快）；离开家或连接失败时自动回退到上面的服务器地址。留空保存即关闭。例：http://192.168.31.198:9180")) {
                    TextField("http://192.168.x.x:9180", text: $serverURL)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
            }
            .navigationTitle("局域网地址")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(trimmed)
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

/// 检查更新结果弹层
struct UpdateResultSheet: View {
    @ObservedObject var updateStore: UpdateStore
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    /// 是否已展开分步引导（点「直接唤起」后自动展开）
    @State private var showGuide = false
    /// 交给系统面板的文档控制器（必须强引用，否则面板秒关）
    @State private var docController: UIDocumentInteractionController?
    @State private var docHost = DocControllerHost()
    @State private var showNoTrollStoreAlert = false

    /// 换源后的最优安装直链（复制/唤起都用它，避免把 github.com 原链交给用户）。
    private func bestInstallURL(_ ipaURL: URL, version: String) -> URL {
        UpdateChecker.downloadCandidates(ipaURL: ipaURL, version: version).first ?? ipaURL
    }

    /// 跳转 TrollStore 安装（**备用路径**，主路径是「App 内下载 → 系统面板」）。
    ///
    /// 关于 `apple-magnifier` 的两个硬事实（决定了这里的设计）：
    /// 1. TrollStore 1.3+ **刻意用系统「放大器」的 scheme 替代自己的 scheme**
    ///    （规避越狱检测），且**没有提供任何自己的 URL scheme**。所以在装了
    ///    TrollStore 的设备上，调它会被系统转交 TrollStore 并弹安装确认；
    ///    在没有（或未接管）的设备上，就会**真的打开放大器**——这是设计如此，
    ///    不是 bug，App 侧无法区分、也无法阻止。
    /// 2. `UIApplication.open` 的 `opened` 回调**只表示"系统找到了处理者"**，
    ///    放大器也算处理者，所以 `opened == true` **不能作为"TrollStore 接住了"的依据**
    ///    （此前代码正是这么判的，导致兜底永远不触发、用户停在放大器）。
    ///
    /// 因此这里不再依赖 `opened` 做判断：无论跳转结果如何，都**同步给出兜底引导**
    /// （复制直链 + 分步说明），让用户无论如何都能完成安装。
    private func installToTrollStore(ipaURL: URL, version: String) {
        // 先复制直链（换源后的最优地址）：即使跳转失败用户也能直接去 TrollStore 粘贴。
        let best = bestInstallURL(ipaURL, version: version)
        UIPasteboard.general.string = best.absoluteString
        copied = true
        showGuide = true

        var comp = URLComponents()
        comp.scheme = "apple-magnifier"
        comp.host = "install"
        comp.queryItems = [URLQueryItem(name: "url", value: best.absoluteString)]
        guard let trollURL = comp.url else { return }

        // 仍尝试一次跳转（成功的话 TrollStore 会直接弹安装确认，最省事）。
        // 不依赖回调结果做任何判断——系统层面无法区分放大器与 TrollStore。
        UIApplication.shared.open(trollURL, options: [:], completionHandler: nil)
    }

    /// 把已下载的 IPA 交给系统「打开方式」面板，由用户选择 TrollStore 完成安装。
    ///
    /// TrollStore 注册了 .ipa/.tipa 文件类型（文件 App 里「分享 → TrollStore」走的
    /// 就是这条路），**不依赖 apple-magnifier scheme 的接管状态**，在哪台装了
    /// TrollStore 的设备上都能用。
    private func openInstallPanel(_ fileURL: URL) {
        let dic = UIDocumentInteractionController(url: fileURL)
        dic.delegate = docHost
        docController = dic

        guard let topVC = topPresentedViewController(), let view = topVC.view else {
            showNoTrollStoreAlert = true
            return
        }
        // 先试「打开方式」面板（只列声明了 .ipa 类型的 App，即 TrollStore）；
        // 无可用 App 时再试完整分享面板，仍不行才报错。
        if dic.presentOpenInMenu(from: view.bounds, in: view, animated: true) { return }
        if dic.presentOptionsMenu(from: view.bounds, in: view, animated: true) { return }
        docController = nil
        showNoTrollStoreAlert = true
    }

    /// 当前最上层 VC（更新弹层本身也是被 present 的，必须锚到它上面）。
    private func topPresentedViewController() -> UIViewController? {
        let root = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })?
            .rootViewController
        var top = root
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    /// 安装引导的一行：序号圆点 + 说明
    private func guideStep(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(index)")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Theme.brand))
            Text(text)
                .font(.footnote)
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 安装控件（App 内下载 → 系统面板交给 TrollStore）

    /// 主按钮：品牌色大按钮
    private func primaryButton(icon: String, title: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: icon)
                Text(title).bold()
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(Theme.brand)
            .foregroundColor(.white)
            .cornerRadius(12)
        }
        .padding(.horizontal, 32)
    }

    private func mbText(_ n: Int64) -> String {
        String(format: "%.1f MB", Double(n) / 1024 / 1024)
    }

    /// 按 IPA 下载状态渲染主路径控件（下载中 / 完成 / 失败各一态）。
    @ViewBuilder
    private func ipaInstallControls(latest: String, ipaURL: URL) -> some View {
        switch updateStore.downloadState {
        case .idle:
            primaryButton(icon: "arrow.down.app.fill", title: "下载并安装") {
                updateStore.startDownload(latest: latest, ipaURL: ipaURL)
            }
            Text("发现新版本后 App 会在闲时自动下载安装包（优先走你的 NAS，不连 GitHub），下次打开直接可装；也可以现在手动下载。")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            directJumpControls(latest: latest, ipaURL: ipaURL)

        case .downloading(let received, let total):
            if let total, total > 0 {
                VStack(spacing: 6) {
                    Text("\(Int(Double(received) / Double(total) * 100))%")
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                    ProgressView(value: Double(received), total: Double(total))
                    Text("\(mbText(received)) / \(mbText(total))")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 48)
            } else {
                VStack(spacing: 6) {
                    ProgressView()
                    Text("正在下载… \(mbText(received))")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 48)
            }
            Button("取消下载") { updateStore.cancelDownload() }
                .font(.footnote)
                .foregroundColor(.secondary)

        case .downloaded(let fileURL):
            primaryButton(icon: "arrow.up.forward.app.fill", title: "点此安装") {
                openInstallPanel(fileURL)
            }
            Text("安装包已提前在闲时下载完成，弹出系统面板后选择 TrollStore 确认安装即可（同变体会覆盖旧版并保留数据）。")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button {
                updateStore.cancelDownload()
                updateStore.startDownload(latest: latest, ipaURL: ipaURL)
            } label: {
                Text("重新下载").font(.footnote).foregroundColor(Theme.brand)
            }

        case .failed(let message):
            primaryButton(icon: "arrow.clockwise", title: "重试下载") {
                updateStore.startDownload(latest: latest, ipaURL: ipaURL)
            }
            Text("下载失败：\(message)")
                .font(.footnote)
                .foregroundColor(.orange)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 32)
            directJumpControls(latest: latest, ipaURL: ipaURL)
        }
    }

    /// 备用路径：不走 App 内下载，直接用 apple-magnifier scheme 唤起 TrollStore。
    /// 在「放大器接管」正常的设备上这是一步直达；接管失败只会打开放大器，
    /// 所以同时自动复制换源后的直链并给出分步引导。
    @ViewBuilder
    private func directJumpControls(latest: String, ipaURL: URL) -> some View {
        HStack(spacing: 24) {
            Button {
                installToTrollStore(ipaURL: ipaURL, version: latest)
            } label: {
                Text("直接唤起 TrollStore")
                    .font(.footnote)
                    .foregroundColor(Theme.brand)
                    .underline()
            }
            Button {
                UIPasteboard.general.string = bestInstallURL(ipaURL, version: latest).absoluteString
                copied = true
                showGuide = true
            } label: {
                Text(copied ? "已复制直链" : "复制直链")
                    .font(.footnote)
                    .foregroundColor(Theme.brand)
            }
        }

        if showGuide || copied {
            VStack(alignment: .leading, spacing: 8) {
                Text("安装链接已复制（已自动换成最快的源）。请按下面步骤完成安装：")
                    .font(.footnote)
                    .foregroundColor(Theme.brand)

                guideStep(1, "打开 TrollStore")
                guideStep(2, "点右上角「+」")
                guideStep(3, "选「从 URL 安装」，粘贴链接")
                guideStep(4, "确认安装（同变体才会覆盖旧版）")

                Text("提示：点「直接唤起」后如果跳到了「放大器」，说明这台设备上 TrollStore 没接管放大器 scheme，用上面的方式粘贴安装即可。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.brand.opacity(0.08))
            .cornerRadius(10)
            .padding(.horizontal, 32)
        }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                Spacer()

                if updateStore.isChecking {
                    ProgressView()
                    Text("正在检查更新…").foregroundColor(.secondary)
                } else if let result = updateStore.result {
                    switch result {
                    case .upToDate(let current):
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 56))
                            .foregroundColor(Theme.income)
                        Text("已是最新版本").font(.title3.bold())
                        Text("当前版本 \(current)").foregroundColor(.secondary)

                    case .updateAvailable(let current, let latest, let releaseURL, let ipaURL):
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 56))
                            .foregroundColor(Theme.brand)
                        Text("发现新版本 \(latest)").font(.title3.bold())
                        Text("当前版本 \(current)").foregroundColor(.secondary)

                        // 主路径：App 内下载（自动换源）→ 系统面板交给 TrollStore，
                        // 不再依赖 apple-magnifier scheme 的接管状态。
                        if let ipaURL = ipaURL {
                            ipaInstallControls(latest: latest, ipaURL: ipaURL)
                        }

                        // 次按钮：打开发布页
                        if let releaseURL = releaseURL {
                            Link(destination: releaseURL) {
                                Text("打开发布页")
                                    .frame(maxWidth: .infinity)
                                    .padding()
                                    .background(Theme.brand.opacity(0.12))
                                    .foregroundColor(Theme.brand)
                                    .cornerRadius(12)
                            }
                            .padding(.horizontal, 32)
                        }

                    case .failed(let message):
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 56))
                            .foregroundColor(.orange)
                        Text("检查失败").font(.title3.bold())
                        Text(message)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                }

                Spacer()
            }
            .navigationTitle("检查更新")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onChange(of: updateStore.isChecking) { checking in
                // 新一轮检查开始时才重置复制/引导状态；结束时不重置，
                // 否则会清掉「一键安装」刚设置的引导提示。
                if checking {
                    copied = false
                    showGuide = false
                }
            }
            .onChange(of: updateStore.downloadState) { state in
                // 下载完成自动弹出「打开方式」面板，少一次手动点按
                if case .downloaded(let fileURL) = state {
                    openInstallPanel(fileURL)
                }
            }
            .alert("未找到 TrollStore", isPresented: $showNoTrollStoreAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text("面板里没有出现 TrollStore。请确认设备已安装 TrollStore；或用「复制直链」到 TrollStore 里从 URL 安装。")
            }
        }
    }
}

/// UIDocumentInteractionController 的代理宿主（SwiftUI View 是 struct 当不了 NSObject）。
/// 面板的生命周期靠 @State 强引用控制器本身维持，这里无需实现任何回调。
private final class DocControllerHost: NSObject, UIDocumentInteractionControllerDelegate {}

// MARK: - 主题外观选择

/// 主题选择页（设置 push 进入）：2 列迷你预览卡（渐变底 + 模拟按钮/选中态），点选即生效
struct ThemePickerView: View {
    @ObservedObject private var theme = ThemeManager.shared

    private let columns = [GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(ThemeManager.themes) { t in
                    themeCard(t)
                }
            }
            .padding(16)

            Text("主题决定 App 的主色调：底栏选中态、按钮、加号、登录页等会一并换色；收支红绿与页面明暗（跟随系统）不变。")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("主题外观")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 主题预览卡：渐变底 + 模拟主按钮 + 模拟底栏选中态，右上角选中角标
    private func themeCard(_ t: AppTheme) -> some View {
        let selected = theme.currentID == t.id
        return Button {
            theme.select(t.id)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    LinearGradient(colors: [t.brand, t.deep],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(.white)
                            .padding(8)
                    }
                }
                .frame(height: 76)
                .overlay(alignment: .bottomLeading) {
                    // 模拟「主按钮」观感
                    Capsule()
                        .fill(Color.white.opacity(0.9))
                        .frame(width: 44, height: 14)
                        .padding(8)
                }
                .overlay(alignment: .bottomTrailing) {
                    // 模拟底栏选中图标
                    Image(systemName: "circle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.9))
                        .padding(8)
                }

                HStack(spacing: 6) {
                    Text(t.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(HomePalette.ink)
                    Spacer()
                    Circle()
                        .fill(t.brand)
                        .frame(width: 10, height: 10)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .background(HomePalette.card)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? Theme.brand : Color.clear, lineWidth: 2)
            )
            .shadow(color: Color.black.opacity(HomePalette.isDark ? 0.5 : 0.06), radius: 6, x: 0, y: 3)
        }
        .buttonStyle(.plain)
    }
}
