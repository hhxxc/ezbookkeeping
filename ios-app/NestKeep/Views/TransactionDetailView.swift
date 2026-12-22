import SwiftUI

/// 交易详情页：展示单笔交易的完整信息（对齐 Web 的 View 模式），
/// 并提供「复制」与「编辑」入口。
/// 2026-11 美化：卡片式重排（ScrollView+VStack 自控间距，与首页/编辑页同一设计语言）——
/// Hero 卡（分类色图标 + 金额 + 标签芯片）+ 信息卡（图标行）+ 备注卡 + 双按钮操作区。
struct TransactionDetailView: View {
    let transaction: Transaction
    /// 编辑/复制落库后通知上级刷新（上级列表自行 reload）
    var onChanged: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    /// 退款 / 报销标记执行中
    @State private var quickBusy = false
    @State private var quickError: String?
    /// 退款确认框
    @State private var showRefundConfirm = false
    /// 完整分类（icon/颜色映射）；内嵌 brief 只有 id/name
    @State private var category: TransactionCategory?
    /// 标签详情（名字 + 颜色，芯片渲染用）
    @State private var tagById: [String: TransactionTag] = [:]

    // MARK: - 派生数据

    private var amountText: String {
        switch transaction.transactionType {
        case .expense: return "-" + AmountFormat.format(transaction.sourceAmount, currency: transaction.currency)
        case .income: return "+" + AmountFormat.format(transaction.sourceAmount, currency: transaction.currency)
        case .transfer: return AmountFormat.format(transaction.sourceAmount, currency: transaction.currency)
        case .modifyBalance: return AmountFormat.format(transaction.sourceAmount, currency: transaction.currency)
        }
    }

    private var amountColor: Color {
        switch transaction.transactionType {
        case .expense: return Theme.expense
        case .income: return Theme.income
        case .transfer: return HomePalette.ink
        case .modifyBalance: return Theme.brand
        }
    }

    private var typeLabel: String {
        switch transaction.transactionType {
        case .expense: return "支出"
        case .income: return "收入"
        case .transfer: return "转账"
        case .modifyBalance: return "余额调整"
        }
    }

    /// 交易类型小图标（分类缺失/转账/余额调整时也作 Hero 图标兜底）
    private var typeSymbol: String {
        switch transaction.transactionType {
        case .expense: return "arrow.up.right"
        case .income: return "arrow.down.left"
        case .transfer: return "arrow.left.arrow.right"
        case .modifyBalance: return "equal.circle"
        }
    }

    private var typeTint: Color {
        switch transaction.transactionType {
        case .expense: return Theme.expense
        case .income: return Theme.income
        case .transfer: return .gray
        case .modifyBalance: return Theme.brand
        }
    }

    /// Hero 图标：支出/收入且能映射到分类 → 分类图标（分类色，与账单列表一致）；
    /// 否则回退交易类型图标
    private var heroSymbol: String {
        if transaction.transactionType == .expense || transaction.transactionType == .income,
           let c = category {
            return CategoryIconCatalog.symbol(c.icon)
        }
        return typeSymbol
    }

    /// Hero 图标底色：优先分类色，回退交易类型色
    private var heroTint: Color {
        if transaction.transactionType == .expense || transaction.transactionType == .income,
           let hex = category?.color, !hex.isEmpty {
            return Color(hex: hex)
        }
        return typeTint
    }

    /// Hero 副标题：类型 · 分类名（如「支出 · 食品」）；
    /// 完整分类未加载完时先用内嵌 brief 的分类名兜底（首帧即有）
    private var heroSubtitle: String {
        let name = category?.name ?? transaction.categoryName
        if let name = name, !name.isEmpty,
           transaction.transactionType == .expense || transaction.transactionType == .income {
            return typeLabel + " · " + name
        }
        return typeLabel
    }

    /// 标签芯片数据（名称/颜色；未加载完成时为空不显示）
    private var tagChips: [(name: String, color: Color?)] {
        let ids = transaction.tagIds ?? []
        return ids.compactMap { id in
            guard let t = tagById[id] else { return nil }
            return (t.name, t.color.flatMap { $0.isEmpty ? nil : Color(hex: $0) })
        }
    }

    var body: some View {
        NavigationView {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    heroCard
                    infoCard
                    if let comment = transaction.comment, !comment.isEmpty {
                        commentCard(comment)
                    }
                    actionBar
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("交易详情")
            .navigationBarTitleDisplayMode(.inline)
            .task { await loadContext() }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            // 退款确认：生成一笔关联的退款收入
            .confirmationDialog("为这笔支出记一笔退款？", isPresented: $showRefundConfirm, titleVisibility: .visible) {
                Button("记退款", role: .none) { Task { await runQuickAction { [try await TransactionQuickActions.createRefund(for: transaction)] } } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会新建一笔收入 \(AmountFormat.format(transaction.sourceAmount, currency: transaction.currency))，备注注明原账单，并打上「退款」标签。原账单保持不变。")
            }
        }
        .navigationViewStyle(.stack)
    }

    /// 执行退款 / 报销操作：成功后把变更的交易并入本机副本、带数据通知上级立即刷新，
    /// 并关闭详情；失败留在本页显示原因。
    /// isEdit：true = 替换已有交易（改标签/报销，只重渲染不做汇总累加）；false = 新增（退款）。
    private func runQuickAction(_ action: @escaping () async throws -> [Transaction], isEdit: Bool = false) async {
        quickBusy = true
        quickError = nil
        do {
            let changed = try await action()
            // 本地优先：改标签/报销是替换（insertTransactions 按 id 去重覆盖）、退款是新增
            if !changed.isEmpty {
                LocalLedgerStore.shared.insertTransactions(changed)
                var userInfo: [AnyHashable: Any] = [Notification.Name.transactionsChangedAddedKey: changed]
                if isEdit { userInfo[Notification.Name.transactionsChangedEditedKey] = true }
                NotificationCenter.default.post(
                    name: .transactionsChanged, object: nil, userInfo: userInfo
                )
            }
            onChanged?()
            dismiss()
        } catch {
            quickError = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
        quickBusy = false
    }

    // MARK: - Hero 卡（分类图标 + 金额 + 标签芯片）

    private var heroCard: some View {
        VStack(spacing: 0) {
            Image(systemName: heroSymbol)
                .font(.system(size: 26, weight: .semibold))
                .foregroundColor(heroTint)
                .frame(width: 64, height: 64)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(heroTint.opacity(0.14))
                )

            Text(amountText)
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(amountColor)
                .minimumScaleFactor(0.55)
                .lineLimit(1)
                .padding(.top, 14)

            Text(heroSubtitle)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(HomePalette.secondary)
                .padding(.top, 6)

            let chips = tagChips
            if !chips.isEmpty {
                let rows = Self.wrapRows(chips, availableWidth: UIScreen.main.bounds.width - 96)
                VStack(spacing: 8) {
                    ForEach(rows.indices, id: \.self) { rowIdx in
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            ForEach(rows[rowIdx].indices, id: \.self) { i in
                                tagChip(rows[rowIdx][i])
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
        .background(cardBackground)
    }

    private func tagChip(_ chip: (name: String, color: Color?)) -> some View {
        let color = chip.color ?? Theme.brand
        return Text(chip.name)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(color.opacity(0.12)))
            .lineLimit(1)
    }

    // MARK: - 信息卡（账户/时间/分期等）

    private var infoCard: some View {
        VStack(spacing: 0) {
            if transaction.transactionType == .transfer {
                infoRow("转出账户", icon: "arrow.up.right", tint: Theme.brand,
                        value: transaction.sourceAccount?.name ?? "—")
                cardDivider
                infoRow("转入账户", icon: "arrow.down.left", tint: Theme.brand,
                        value: transaction.destinationAccount?.name ?? "—")
                if let d = transaction.destinationAmount, d != transaction.sourceAmount {
                    cardDivider
                    infoRow("转入金额", icon: "banknote.fill", tint: Theme.brand,
                            value: AmountFormat.format(d, currency: transaction.currency))
                }
            } else {
                infoRow("账户",
                        icon: "creditcard.fill", tint: Theme.brand,
                        value: transaction.sourceAccount?.name ?? "—")
            }
            cardDivider
            infoRow("时间", icon: "clock.fill", tint: Theme.brand,
                    value: Self.fullDateTime(transaction.date))
            if transaction.installmentPlanId != nil {
                cardDivider
                infoRow("分期", icon: "calendar", tint: Theme.brand,
                        value: transaction.installmentLabel ?? "—")
            }
        }
        .padding(.vertical, 4)
        .background(cardBackground)
    }

    private func infoRow(_ title: String, icon: String, tint: Color, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tint.opacity(0.12))
                )
            Text(title)
                .font(.system(size: 15))
                .foregroundColor(HomePalette.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(HomePalette.ink)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var cardDivider: some View {
        Divider()
            .padding(.leading, 58)
    }

    // MARK: - 备注卡

    private func commentCard(_ comment: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Theme.brand.opacity(0.55))
                    .frame(width: 3, height: 13)
                Text("备注")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(HomePalette.secondary)
            }
            Text(comment)
                .font(.system(size: 15))
                .foregroundColor(HomePalette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(cardBackground)
    }

    // MARK: - 操作区（复制 + 编辑）

    private var actionBar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                // 复制 / 编辑：在当前 NavigationView 栈内 push（原先各弹一张新 sheet 叠在详情卡片上）；
                // 编辑页自带顶栏，push 目标隐藏系统导航栏
                editLink(title: "复制为新交易", icon: "doc.on.doc", primary: false,
                         disabled: transaction.transactionType == .modifyBalance,
                         destination: TransactionEditView(
                            transaction: transaction, mode: .duplicate,
                            onSaved: { onChanged?() }, pushed: true
                         ))
                editLink(title: "编辑", icon: "pencil", primary: true,
                         disabled: !(transaction.editable ?? true),
                         destination: TransactionEditView(
                            transaction: transaction, mode: .edit,
                            onSaved: {
                                // 保存/删除成功：编辑页自己会 pop 回详情；等返回动画结束再关详情，
                                // 回到列表由父级 sheet 的 onDismiss 统一刷新
                                // （避免 pop 与关 sheet 两个转场同时进行）
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { dismiss() }
                            },
                            pushed: true
                         ))
            }
            // 支出类快捷操作：退款（生成关联的退款收入）/ 报销标记（标签承载）
            if transaction.transactionType == .expense {
                HStack(spacing: 12) {
                    actionButton("退款", icon: "arrow.uturn.backward", primary: false,
                                 disabled: quickBusy || !(transaction.editable ?? true)) {
                        showRefundConfirm = true
                    }
                    actionButton(reimburseButtonTitle, icon: "checkmark.seal", primary: false,
                                 disabled: quickBusy || !(transaction.editable ?? true)) {
                        Task {
                            await runQuickAction({ [try await TransactionQuickActions.toggleReimburse(transaction)] }, isEdit: true)
                        }
                    }
                }
            }
            if let error = quickError {
                Text(error)
                    .font(.footnote)
                    .foregroundColor(Theme.expense)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, 4)
    }

    /// 报销按钮文案：未标记 →「标记待报销」；待报销 →「报销完成」；已报销 →「取消报销」
    private var reimburseButtonTitle: String {
        switch TransactionQuickActions.reimburseState(transaction, tagById: tagById) {
        case .none: return "标记待报销"
        case .pending: return "报销完成"
        case .done: return "取消报销"
        }
    }

    /// 栈内推送的编辑/复制入口（隐藏系统导航栏，用编辑页自带顶栏的返回键）
    private func editLink(title: String, icon: String, primary: Bool, disabled: Bool,
                          destination: TransactionEditView) -> some View {
        NavigationLink(destination: destination.navigationBarHidden(true)) {
            actionLabel(title, icon: icon, primary: primary, disabled: disabled)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func actionButton(_ title: String, icon: String, primary: Bool,
                              disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            actionLabel(title, icon: icon, primary: primary, disabled: disabled)
        }
        .disabled(disabled)
    }

    private func actionLabel(_ title: String, icon: String, primary: Bool, disabled: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
            Text(title)
                .font(.system(size: 15, weight: .semibold))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(primary ? AnyShapeStyle(Theme.aiGradient)
                              : AnyShapeStyle(Theme.brand.opacity(0.12)))
        )
        .foregroundColor(primary ? .white : Theme.brand)
        .opacity(disabled ? 0.4 : 1)
    }

    // MARK: - 复用样式

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(HomePalette.card)
    }

    // MARK: - 数据加载

    /// 分类 icon/颜色 + 标签名字/颜色（详情渲染用；失败静默，页面仍可用内嵌 brief 展示）
    private func loadContext() async {
        if transaction.transactionType == .expense || transaction.transactionType == .income {
            if let cats = try? await AppDataStore.shared.getCategories() {
                var flat: [TransactionCategory] = []
                for c in cats {
                    flat.append(c)
                    flat.append(contentsOf: c.subCategories ?? [])
                }
                category = flat.first { $0.id == transaction.categoryId }
            }
        }
        guard let ids = transaction.tagIds, !ids.isEmpty else { return }
        guard let result = try? await AppDataStore.shared.getTags() else { return }
        var map: [String: TransactionTag] = [:]
        for t in result.tags { map[t.id] = t }
        tagById = map
    }

    /// 芯片按估算宽度贪心分行（iOS 15 无 FlowLayout，与编辑页小类芯片同一策略）
    private static func wrapRows(_ chips: [(name: String, color: Color?)],
                                 availableWidth: CGFloat) -> [[(name: String, color: Color?)]] {
        var rows: [[(name: String, color: Color?)]] = []
        var current: [(name: String, color: Color?)] = []
        var currentWidth: CGFloat = 0
        for chip in chips {
            var textWidth: CGFloat = 0
            for ch in chip.name {
                let isWide = ch.unicodeScalars.first.map { $0.properties.isIdeographic || $0.value > 0x2E7F } ?? false
                textWidth += isWide ? 12 : 6.5
            }
            let chipWidth = textWidth + 20 + 8   // 水平 padding + 间距
            if currentWidth + chipWidth > availableWidth && !current.isEmpty {
                rows.append(current)
                current = []
                currentWidth = 0
            }
            current.append(chip)
            currentWidth += chipWidth
        }
        if !current.isEmpty { rows.append(current) }
        return rows
    }

    static func fullDateTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
         f.dateFormat = "yyyy年M月d日 HH:mm"
        return f.string(from: d)
    }
}

// MARK: - 快捷操作：退款 / 报销标记

/// 不改后端数据结构，用「标签 + 关联备注」承载退款与报销：
/// - 报销：给支出账单打「待报销」/「已报销」标签，在账单筛选里按标签筛选即可看待报销清单
/// - 退款：以原账单的金额和账户新建一笔收入，备注注明原账单，并打「退款」标签；原账单不动
///   （后端不接受负数金额，退款只能记成收入，会计入收入而不是冲减支出）
@MainActor
enum TransactionQuickActions {
    static let pendingReimburseTagName = "待报销"
    static let reimbursedTagName = "已报销"
    static let refundTagName = "退款"

    enum ReimburseState { case none, pending, done }

    static func reimburseState(_ tx: Transaction, tagById: [String: TransactionTag]) -> ReimburseState {
        let names = Set((tx.tagIds ?? []).compactMap { tagById[$0]?.name })
        if names.contains(reimbursedTagName) { return .done }
        if names.contains(pendingReimburseTagName) { return .pending }
        return .none
    }

    /// 切换报销标记：未标记 → 待报销 → 已报销 → 取消。返回更新后的交易供本地立即重渲染。
    static func toggleReimburse(_ tx: Transaction) async throws -> Transaction {
        let tags = try await AppDataStore.shared.getTags().tags
        var names: [String: String] = [:]
        for t in tags { names[t.name] = t.id }
        let pendingId = try await ensureTag(named: pendingReimburseTagName, knownIds: names)
        let doneId = try await ensureTag(named: reimbursedTagName, knownIds: names)

        var ids = Set(tx.tagIds ?? [])
        switch reimburseState(tx, tagById: nameToId(tags)) {
        case .none:
            ids.insert(pendingId)
        case .pending:
            ids.remove(pendingId)
            ids.insert(doneId)
        case .done:
            ids.remove(doneId)
        }
        return try await modify(tx, tagIds: Array(ids))
    }

    /// 生成一笔关联原账单的退款收入
    static func createRefund(for tx: Transaction) async throws -> Transaction {
        let categories = try await AppDataStore.shared.getCategories()
        let refundTagId = try await ensureTag(named: refundTagName, knownIds: [:])
        let now = Date()
        let req = TransactionCreateRequest(
            type: TransactionType.income.rawValue,
            categoryId: pickRefundCategory(categories),
            time: Int64(now.timeIntervalSince1970),
            utcOffset: TimeZone.current.secondsFromGMT(for: now) / 60,
            sourceAccountId: tx.sourceAccountId ?? "",
            destinationAccountId: nil,
            sourceAmount: tx.sourceAmount,
            destinationAmount: nil,
            comment: refundComment(for: tx),
            tagIds: [refundTagId],
            pictureIds: [],
            geoLocation: nil,
            clientSessionId: UUID().uuidString
        )
        let created: Transaction = try await APIClient.shared.request(
            "/api/v1/transactions/add.json", method: .POST, body: req
        )
        AppDataStore.shared.invalidateAccounts()
        return created
    }

    /// 退款记到哪个收入分类：优先名字含「退款」的，否则第一个可见的收入叶子分类
    private static func pickRefundCategory(_ categories: [TransactionCategory]) -> String {
        var leaves: [TransactionCategory] = []
        for cat in categories where cat.type == TransactionCategoryType.income.rawValue && cat.hidden != true {
            let subs = (cat.subCategories ?? []).filter { $0.hidden != true }
            if subs.isEmpty { leaves.append(cat) } else { leaves.append(contentsOf: subs) }
        }
        return leaves.first { $0.name.contains(refundTagName) }?.id ?? leaves.first?.id ?? ""
    }

    /// 退款备注：「退款：原备注（原账单 M月d日）」，原账单没有备注时用分类名
    private static func refundComment(for tx: Transaction) -> String {
        let origin = (tx.comment?.isEmpty == false) ? tx.comment! : (tx.categoryName ?? "")
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return "退款：\(origin)（原账单 \(f.string(from: tx.date))）"
    }

    /// 只改标签地保存：其余字段原样带回，图片 id 先从详情接口取回，避免被清空。
    /// 返回 modify.json 的更新后完整交易，供调用方并入本机副本立即重渲染（不白丢）。
    private static func modify(_ tx: Transaction, tagIds: [String]) async throws -> Transaction {
        let needsCategory = tx.transactionType == .expense || tx.transactionType == .income
        let isTransfer = tx.transactionType == .transfer
        let req = TransactionModifyRequest(
            id: tx.id,
            type: tx.transactionType.rawValue,
            categoryId: needsCategory ? (tx.categoryId ?? "0") : "0",
            time: tx.time,
            utcOffset: tx.utcOffset ?? (TimeZone.current.secondsFromGMT(for: tx.date) / 60),
            sourceAccountId: tx.sourceAccountId ?? "",
            destinationAccountId: isTransfer ? (tx.destinationAccountId ?? "0") : "0",
            sourceAmount: tx.sourceAmount,
            destinationAmount: isTransfer ? (tx.destinationAmount ?? 0) : 0,
            hideAmount: tx.hideAmount ?? false,
            tagIds: tagIds,
            pictureIds: try await pictureIds(of: tx.id),
            comment: tx.comment ?? "",
            geoLocation: tx.geoLocation
        )
        let updated: Transaction = try await APIClient.shared.request(
            "/api/v1/transactions/modify.json", method: .POST, body: req
        )
        return updated
    }

    private struct DetailWithPictures: Decodable { let pictures: [PictureRef]? }
    private struct PictureRef: Decodable { let id: String? }

    private static func pictureIds(of id: String) async throws -> [String] {
        let detail: DetailWithPictures = try await APIClient.shared.request(
            "/api/v1/transactions/get.json",
            query: [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "with_pictures", value: "true")
            ]
        )
        return (detail.pictures ?? []).compactMap(\.id)
    }

    private static func nameToId(_ tags: [TransactionTag]) -> [String: TransactionTag] {
        var map: [String: TransactionTag] = [:]
        for t in tags { map[t.id] = t }
        return map
    }

    /// 确保名为 name 的标签存在（没有就新建），返回 id。
    /// `knownIds` 是调用前已知的「名称 → id」，避免同一轮里重复查库
    private static func ensureTag(named name: String, knownIds: [String: String]) async throws -> String {
        if let id = knownIds[name] { return id }
        if let found = try await AppDataStore.shared.getTags().tags.first(where: { $0.name == name }) {
            return found.id
        }
        let _: EmptyResult = try await APIClient.shared.request(
            "/api/v1/transaction/tags/add.json", method: .POST,
            body: TagCreateRequest(groupId: "0", name: name)
        )
        AppDataStore.shared.invalidateTags()
        if let created = try await AppDataStore.shared.getTags(force: true).tags.first(where: { $0.name == name }) {
            return created.id
        }
        throw APIError.invalidResponse
    }
}
