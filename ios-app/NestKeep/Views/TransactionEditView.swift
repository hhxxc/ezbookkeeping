import SwiftUI
import Combine
import UIKit
import PhotosUI
import CoreLocation

/// 编辑模式
enum TransactionEditMode {
    case add            // 新增
    case edit           // 编辑已有（走 modify.json）
    case duplicate      // 复制新增（保留内容、不带 id，走 add.json）
}

/// 分类使用次数（本机统计）。记账页用它把常用分类排到前面，减少翻找。
/// 只记新增/复制的保存（编辑已有交易不算一次「使用」）；选小类时其所属大类也计一次。
enum CategoryUsage {
    private static let key = "nestkeep.categoryUsage"
    /// 防止无限增长：超过条数上限时丢掉计数最少的
    private static let maxEntries = 400

    static func counts() -> [String: Int] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
    }

    static func bump(categoryId: String, parentPrimaryId: String?) {
        guard !categoryId.isEmpty else { return }
        var c = counts()
        c[categoryId, default: 0] += 1
        if let parent = parentPrimaryId, parent != categoryId {
            c[parent, default: 0] += 1
        }
        if c.count > maxEntries {
            let keep = c.sorted { $0.value > $1.value }.prefix(maxEntries / 2)
            c = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(c, forKey: key)
    }

    /// 按使用次数降序稳定排序；次数相同（含都没用过）保持传入的原始顺序。
    /// 没有任何使用记录时原样返回。
    static func sorted<T>(_ items: [T], id: (T) -> String) -> [T] {
        let usage = counts()
        guard !usage.isEmpty else { return items }
        return items.enumerated()
            .sorted { a, b in
                let sa = usage[id(a.element)] ?? 0
                let sb = usage[id(b.element)] ?? 0
                return sa != sb ? sa > sb : a.offset < b.offset
            }
            .map(\.element)
    }
}

/// 新增 / 编辑 / 复制交易。
/// 支持 支出 / 收入 / 转账 / 余额调整 四种类型（对齐手机端 Web）。
@MainActor
final class TransactionEditViewModel: ObservableObject {
    var mode: TransactionEditMode
    var originalId: String?
    /// 待回填的原始交易（复制模式不带 id 保存）
    private var pending: Transaction?

    @Published var type: TransactionType = .expense
    @Published var amountText = ""
    @Published var sourceAccountId = ""
    @Published var destinationAccountId = ""
    @Published var categoryId = ""
    @Published var date = Date()
    @Published var comment = ""
    /// 交易时区（影响后端 utcOffset；默认当前设备时区）
    @Published var timeZoneIdentifier = TimeZone.current.identifier
    /// 地理位置（经度/纬度）
    @Published var geoLocation: TransactionGeoLocation?
    /// 分期：是否按分期保存（仅支出新增模式可用）
    @Published var installmentEnabled = false
    /// 分期：总期数（2~60）
    @Published var installmentPeriods = 12
    /// 分期：名称（如「iPhone 15 分期」）
    @Published var installmentName = ""
    @Published var accounts: [Account] = []
    @Published var categories: [TransactionCategory] = []
    @Published var isLoading = false
    @Published var error: String?
    @Published var didSave = false
    /// 保存前置校验失败计数（每次 +1）。视图据此触发一次错误触感；
    /// 用计数而非布尔值，保证连续点「保存」时每次都能重复触发
    @Published var validationFailureCount = 0
    /// 其中金额校验失败的次数（视图据此让金额卡抖动）
    @Published var amountValidationFailureCount = 0

    // 标签 / 图片
    @Published var tags: [TransactionTag] = []
    @Published var tagGroups: [TransactionTagGroup] = []
    @Published var selectedTagIds: Set<String> = []
    /// 已上传的图片（pictureId + 本地预览图，用于编辑页缩略图）
    @Published var pictures: [UploadedPictureItem] = []
    @Published var isUploadingPicture = false

    /// 单张已上传图片
    struct UploadedPictureItem: Identifiable, Equatable {
        let id: String          // pictureId
        let image: UIImage?
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }

    /// 编辑模式进入时的幂等会话 id（新增/复制每次保存唯一）
    private var clientSessionId = UUID().uuidString

    init(transaction: Transaction?, mode: TransactionEditMode = .add, defaultInstallment: Bool = false) {
        self.originalId = transaction?.id
        self.mode = mode
        self.pending = transaction
        self.installmentEnabled = defaultInstallment
    }

    /// sheet(item:) 复用同一 @StateObject VM 时按新交易重置状态。
    /// 不重置的话 didSave 残留 true：二次保存成功后 onChange 不再触发 → 页面不跳转（已实测的 bug）
    func retarget(transaction: Transaction?, mode: TransactionEditMode) {
        guard self.originalId != transaction?.id || self.mode != mode else { return }
        self.originalId = transaction?.id
        self.mode = mode
        self.pending = transaction
        didSave = false
        error = nil
        clientSessionId = UUID().uuidString
    }

    /// 保存标记复位：dismiss 后调用，保证同一 VM 的下一次保存仍能触发 onChange
    func resetSaveFlag() {
        didSave = false
    }

    var navigationTitle: String {
        switch mode {
        case .add: return "记一笔"
        case .edit: return "编辑"
        case .duplicate: return "复制"
        }
    }

    /// 余额调整的账户只能改余额，不需要分类
    var needsCategory: Bool { type != .modifyBalance && type != .transfer }

    func load() async {
        isLoading = true
        error = nil
        do {
            // 引用数据走共享缓存：高频入口不再每次 4 连拉（缓存 120s 内直接复用）
            async let accs = AppDataStore.shared.getAccounts()
            async let cats = AppDataStore.shared.getCategories()
            async let tg = AppDataStore.shared.getTags()
            accounts = try await accs
            categories = try await cats
            let fetched = (try? await tg) ?? (tags: [], groups: [])
            tags = fetched.tags
            tagGroups = fetched.groups

            if let tx = pending {
                type = tx.transactionType
                amountText = AmountFormat.centsToText(tx.sourceAmount)
                sourceAccountId = tx.sourceAccountId ?? ""
                categoryId = tx.categoryId ?? ""
                // 复制 = 「照着再记一笔」：时间用当下、时区用设备当前时区，
                // 不把老交易的时间带过来；编辑模式才回填原时间/原时区
                if mode == .duplicate {
                    date = Date()
                    timeZoneIdentifier = TimeZone.current.identifier
                } else {
                    date = tx.date
                    // 由 utcOffset 反推时区（找不到精确匹配就回退设备时区）
                    if let offset = tx.utcOffset {
                        timeZoneIdentifier = TimeZone.knownTimeZoneIdentifiers.first {
                            TimeZone(identifier: $0)?.secondsFromGMT(for: tx.date) == offset * 60
                        } ?? TimeZone.current.identifier
                    }
                }
                comment = tx.comment ?? ""
                selectedTagIds = Set(tx.tagIds ?? [])
                geoLocation = tx.geoLocation
                if tx.transactionType == .transfer {
                    destinationAccountId = tx.destinationAccountId ?? ""
                    if let d = tx.destinationAmount { amountText = AmountFormat.centsToText(d) }
                }
            } else {
                sourceAccountId = accounts.first?.id ?? ""
                categoryId = defaultCategoryId()
            }
            isLoading = false
        } catch {
            isLoading = false
            self.error = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 上传一张图片并加入列表（编辑页选图后调用）
    func uploadPicture(_ data: Data) async {
        isUploadingPicture = true
        defer { isUploadingPicture = false }
        do {
            let uploaded = try await PictureUploader.upload(imageData: data)
            let img = UIImage(data: data)
            pictures.append(UploadedPictureItem(id: uploaded.pictureId, image: img))
        } catch {
            self.error = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    func removePicture(_ id: String) {
        pictures.removeAll { $0.id == id }
    }

    private func defaultCategoryId() -> String {
        let wantType = type == .income
            ? TransactionCategoryType.income.rawValue
            : TransactionCategoryType.expense.rawValue
        // 对齐 Web 端口径：默认选中第一个可见的**叶子**分类（大类有子分类时选其第一个子分类）
        guard let first = categories.first(where: { $0.type == wantType && $0.hidden != true }) else { return "" }
        let subs = (first.subCategories ?? []).filter { $0.hidden != true }
        return subs.first?.id ?? first.id
    }

    /// 切换类型时同步修正默认分类：分类类型与新交易类型不匹配则重置
    func typeChanged() {
        guard needsCategory else { return }
        let wantType = type == .income
            ? TransactionCategoryType.income.rawValue
            : TransactionCategoryType.expense.rawValue
        if let current = categories.first(where: { $0.id == categoryId }), current.type == wantType { return }
        categoryId = defaultCategoryId()
    }

    /// 保存；`keepOpen` = 「再记」：成功后不关页，重置内容继续记下一笔
    func save(keepOpen: Bool = false) async {
        // 金额支持简单表达式（如 12+34.5-3），顺序求值（记账计算器口径）
        guard let amount = Self.evaluateExpression(amountText.trimmingCharacters(in: .whitespaces)), amount > 0 else {
            error = "请输入有效金额"
            validationFailureCount += 1
            amountValidationFailureCount += 1
            return
        }
        guard !sourceAccountId.isEmpty else {
            error = "请选择账户"
            validationFailureCount += 1
            return
        }
        if type == .transfer && destinationAccountId.isEmpty {
            error = "请选择目标账户"
            validationFailureCount += 1
            return
        }
        if needsCategory && categoryId.isEmpty {
            error = "请选择分类"
            validationFailureCount += 1
            return
        }
        // 分期保存的前置校验（金额为全部期次总额）
        let isInstallmentSave = mode == .add && installmentEnabled && type == .expense
        let trimmedInstallmentName = installmentName.trimmingCharacters(in: .whitespacesAndNewlines)
        if isInstallmentSave {
            if trimmedInstallmentName.isEmpty {
                error = "请填写分期名称"
                validationFailureCount += 1
                return
            }
            if installmentPeriods < 2 {
                error = "分期至少 2 期"
                validationFailureCount += 1
                return
            }
        }

        let cents = Self.toCents(amount)
        // 服务端上限：sourceAmount 必须小于 9999999999 分，超限时本地直接提示，避免等服务端报英文错误
        if cents >= 9_999_999_999 {
            error = "金额超出上限（单笔不能超过 99,999,999.98）"
            validationFailureCount += 1
            amountValidationFailureCount += 1
            return
        }
        let utcOffset = (TimeZone(identifier: timeZoneIdentifier) ?? .current).secondsFromGMT(for: date) / 60
        isLoading = true
        error = nil
        /// 本次新增成功的交易（add.json 返回含真实 id 的完整对象），用于本地优先渲染
        var createdTransactions: [Transaction] = []

        do {
            let tagIdList = Array(selectedTagIds)
            let pictureIdList = pictures.map { $0.id }
            if isInstallmentSave {
                // 分期：一次性生成全部期次，后端均摊金额（余数放最后一期），日期按月推进
                let req = InstallmentCreateRequest(
                    name: trimmedInstallmentName,
                    type: TransactionType.expense.rawValue,
                    categoryId: categoryId,
                    time: Int64(date.timeIntervalSince1970),
                    utcOffset: utcOffset,
                    sourceAccountId: sourceAccountId,
                    sourceAmount: cents,
                    totalPeriods: installmentPeriods,
                    hideAmount: false,
                    tagIds: tagIdList,
                    comment: comment
                )
                let _: InstallmentPlan = try await APIClient.shared.request(
                    "/api/v1/transactions/installments/add.json", method: .POST, body: req
                )
            } else if mode == .edit, let id = originalId {
                // 编辑已有交易：走 modify.json
                let req = TransactionModifyRequest(
                    id: id,
                    categoryId: needsCategory ? categoryId : "0",
                    time: Int64(date.timeIntervalSince1970),
                    utcOffset: utcOffset,
                    sourceAccountId: sourceAccountId,
                    destinationAccountId: type == .transfer ? destinationAccountId : "0",
                    sourceAmount: cents,
                    destinationAmount: type == .transfer ? cents : 0,
                    hideAmount: false,
                    tagIds: tagIdList,
                    pictureIds: pictureIdList,
                    comment: comment,
                    geoLocation: geoLocation
                )
                let updated: Transaction = try await APIClient.shared.request(
                    "/api/v1/transactions/modify.json", method: .POST, body: req
                )
                // modify.json 返回更新后的完整交易（含 id），并入本机副本按 id 去重替换，
                // 列表下一帧即用新分类/新类型重渲染，不必等 5 秒防抖整月拉取
                createdTransactions = [updated]
            } else {
                // 新增 / 复制：走 add.json
                let req = TransactionCreateRequest(
                    type: type.rawValue,
                    categoryId: needsCategory ? categoryId : "0",
                    time: Int64(date.timeIntervalSince1970),
                    utcOffset: utcOffset,
                    sourceAccountId: sourceAccountId,
                    destinationAccountId: type == .transfer ? destinationAccountId : nil,
                    sourceAmount: cents,
                    destinationAmount: type == .transfer ? cents : nil,
                    comment: comment.isEmpty ? nil : comment,
                    tagIds: tagIdList,
                    pictureIds: pictureIdList,
                    geoLocation: geoLocation,
                    clientSessionId: clientSessionId
                )
                let created: Transaction = try await APIClient.shared.request(
                    "/api/v1/transactions/add.json", method: .POST, body: req
                )
                // add.json 返回的是创建后的完整交易（含服务端 id）；原来解 EmptyResult 白丢，
                // 页面只能等 5 秒防抖后的整月同步才看得到这笔
                createdTransactions = [created]
            }
            isLoading = false
            // 交易落库改变账户余额 → 失效账户缓存（AppDataStore 也监听 transactionsChanged，此处直接调用更可靠）
            AppDataStore.shared.invalidateAccounts()
            // 记一次分类使用次数：下次进记账页，常用分类排在前面
            recordCategoryUsage()
            // 本地优先：先把新交易并进本机副本，首页/账单列表收到通知即可重渲染
            // （后台同步随后用服务端整月数据覆盖，最终以服务端为准）
            if !createdTransactions.isEmpty {
                LocalLedgerStore.shared.insertTransactions(createdTransactions)
            }
            // 广播变更：首页/账单列表等监听者自动刷新（中央加号新增的 sheet 没有
            // onDismiss 钩子，靠这里才能让背后页面及时更新；「再记」keepOpen 同样依赖）。
            // 带 userInfo 时接收方会立即渲染新增/替换交易，不带（删除）则只安排后台同步。
            // 编辑场景额外带 edited 标记：接收方只重渲染列表、不做汇总乐观累加（避免改类型翻倍）。
            let userInfo: [AnyHashable: Any]?
            if createdTransactions.isEmpty {
                userInfo = nil
            } else if mode == .edit {
                userInfo = [
                    Notification.Name.transactionsChangedAddedKey: createdTransactions,
                    Notification.Name.transactionsChangedEditedKey: true
                ]
            } else {
                userInfo = [Notification.Name.transactionsChangedAddedKey: createdTransactions]
            }
            NotificationCenter.default.post(name: .transactionsChanged, object: nil, userInfo: userInfo)
            if keepOpen {
                resetForNextEntry()
            } else {
                didSave = true
            }
        } catch {
            isLoading = false
            self.error = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 「再记」成功后重置内容：金额/备注/图片/标签/位置/分期清空，类型/账户/分类/日期保留
    func resetForNextEntry() {
        amountText = ""
        comment = ""
        pictures = []
        selectedTagIds = []
        geoLocation = nil
        date = Date()
        error = nil
        installmentEnabled = false
        installmentName = ""
        clientSessionId = UUID().uuidString
    }

    /// 统计本次保存用到的分类（仅新增/复制；编辑已有交易不计）
    private func recordCategoryUsage() {
        guard mode != .edit, needsCategory else { return }
        var parentId: String?
        for cat in categories {
            if cat.id == categoryId { break }
            if let subs = cat.subCategories, subs.contains(where: { $0.id == categoryId }) {
                parentId = cat.id
                break
            }
        }
        CategoryUsage.bump(categoryId: categoryId, parentPrimaryId: parentId)
    }

    /// 删除当前编辑的交易（仅编辑模式）。成功后置 didSave，由页面统一关闭并回调 onSaved。
    /// 接口与账单列表左滑删除一致：POST /transactions/delete.json
    func delete() async {
        guard mode == .edit, let id = originalId else { return }
        isLoading = true
        error = nil
        do {
            let req = TransactionDeleteRequest(id: id)
            let _: EmptyResult = try await APIClient.shared.request(
                "/api/v1/transactions/delete.json", method: .POST, body: req
            )
            isLoading = false
            AppDataStore.shared.invalidateAccounts()
            // 本机副本同步移除（按原交易日期定位所在月份：编辑页里日期可能已被改过）；
            // 汇总/账户余额交给自动同步收尾
            LocalLedgerStore.shared.removeTransaction(id: id, at: pending?.date ?? date)
            NotificationCenter.default.post(name: .transactionsChanged, object: nil)
            didSave = true
        } catch {
            isLoading = false
            self.error = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 计算器表达式求值：数字 + 加号/减号，顺序求值（无优先级，与记账 App 一致）。
    /// 纯数字（如 "12.5"）也走这条路径；任一段非法返回 nil。
    static func evaluateExpression(_ raw: String) -> Decimal? {
        guard !raw.isEmpty else { return nil }
        let locale = Locale(identifier: "zh_CN")
        var total = Decimal.zero
        var current = ""
        var pendingOp: Character = "+"
        for ch in raw {
            if ch == "+" || ch == "-" {
                guard let v = Decimal(string: current, locale: locale) else { return nil }
                total = pendingOp == "+" ? total + v : total - v
                pendingOp = ch
                current = ""
            } else if ch.isNumber || ch == "." {
                current.append(ch)
            } else {
                return nil
            }
        }
        guard let last = Decimal(string: current, locale: locale) else { return nil }
        return pendingOp == "+" ? total + last : total - last
    }

    /// 元 -> 分。Xcode 26 / Swift 6 下 `Decimal * 100` 会被推断成 Float16，
    /// 必须走 NSDecimalNumber 显式乘法。
    static func toCents(_ amount: Decimal) -> Int64 {
        let handler = NSDecimalNumberHandler(
            roundingMode: .plain, scale: 0,
            raiseOnExactness: false, raiseOnOverflow: false,
            raiseOnUnderflow: false, raiseOnDivideByZero: false
        )
        return NSDecimalNumber(decimal: amount)
            .multiplying(by: NSDecimalNumber(value: 100))
            .rounding(accordingToBehavior: handler)
            .int64Value
    }
}

/// 键盘按键
private enum EditKey: Hashable {
    case digit(String)
    case dot
    case del
    case op(String)
    case again
    case save
}

/// 计算器键盘按压态样式：按下轻微缩小 + 变暗，松手回弹（0.08s 跟手）
private struct EditKeyStyle: ButtonStyle {
    var isPrimary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .opacity(configuration.isPressed ? (isPrimary ? 0.82 : 0.6) : 1.0)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// 水平抖动动效：金额校验失败时提醒。animatableData 每走 1 个单位 = 左右 3 个来回，
/// 停在整数时位移为 0（不改变静止时的位置）
private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        let translation = 8 * sin(animatableData * .pi * 6)
        return ProjectionTransform(CGAffineTransform(translationX: translation, y: 0))
    }
}

/// 骨架呼吸动效：缓慢明暗交替；系统「减弱动态效果」开启时保持静止
private struct SkeletonPulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    func body(content: Content) -> some View {
        content
            .opacity(dimmed ? 0.45 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
    }
}

/// 记账页（计算器风格）：
/// 顶栏 关闭 · 类型切换 · 更多 → 分类图标网格 → 快捷条（账户/日期/图片）→ 备注+金额 → 自绘数字键盘。
/// 金额支持 12+34.5-3 形式的顺序表达式；「再记」保存后不关页继续记下一笔。
struct TransactionEditView: View {
    @StateObject private var vm: TransactionEditViewModel
    /// 当前编辑的交易：sheet(item:) 复用本视图时用于感知切换（VM 随之 retarget 重载）
    var transaction: Transaction?
    var mode: TransactionEditMode = .add
    @Environment(\.dismiss) private var dismiss

    @State private var showAccountSheet = false
    @State private var showDestAccountSheet = false
    @State private var showDateSheet = false
    @State private var showPictureSheet = false
    @State private var showMoreSheet = false
    /// 当前展开「小类芯片行」的大类 id（nil=未展开）
    @State private var expandedPrimaryId: String?
    /// 分期名称输入框聚焦状态：聚焦即弹系统键盘，
    /// 此时必须隐藏自绘数字键盘，否则两块键盘叠加占满整屏
    /// （备注已改成独立面板输入，不再参与这个切换）
    @FocusState private var installmentFieldFocused: Bool
    /// 系统键盘是否正在显示（分期名称聚焦中）
    private var systemKeyboardShown: Bool { installmentFieldFocused }
    /// 「再记」成功后的轻提示
    @State private var flashText: String?
    /// 复制/编辑带入了原金额：下一次按数字键先清空再输入，避免 100.00 变成 100.005
    @State private var amountReplaceNext = false
    /// 备注编辑面板（独立 sheet 输入，避免系统键盘挤掉自绘数字键盘后页面中段留一大片空白）
    @State private var showNoteSheet = false
    /// 点「清空备注」的瞬间屏蔽整行点击，避免同一次触摸又把备注面板弹出来
    @State private var suppressNoteSheetTap = false
    /// 金额卡抖动计数（金额校验失败时 +1）
    @State private var amountShakeCount: CGFloat = 0
    /// 保存成功后的回调（识图页预填编辑场景：成功后从识别结果列表移除该条）
    var onSaved: (() -> Void)? = nil

    init(transaction: Transaction?, mode: TransactionEditMode = .add, onSaved: (() -> Void)? = nil, defaultInstallment: Bool = false) {
        _vm = StateObject(wrappedValue: TransactionEditViewModel(transaction: transaction, mode: mode, defaultInstallment: defaultInstallment))
        self.onSaved = onSaved
    }

    /// 键盘布局：4 列 × 4 行（对齐主流记账 App 的计算器键盘）
    private let keys: [EditKey] = [
        .digit("1"), .digit("2"), .digit("3"), .del,
        .digit("4"), .digit("5"), .digit("6"), .op("-"),
        .digit("7"), .digit("8"), .digit("9"), .op("+"),
        .again, .digit("0"), .dot, .save
    ]
    private let keyColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
    private let categoryColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                        // 编辑 / 复制：左上角点明当前在做什么（新增是默认场景，不占这一行）
                        if let title = modeTitle {
                            Text(title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        // 转账：转出/转入账户卡
                        if vm.type == .transfer {
                            transferCard
                        }
                        // 余额调整：单账户卡
                        if vm.type == .modifyBalance {
                            adjustCard
                        }
                        // 分类图标网格（数据未到时先用骨架占位，避免分类区一片空白）
                        if vm.needsCategory {
                            Group {
                                if categorySkeletonActive {
                                    categorySkeleton
                                        .transition(.opacity)
                                } else {
                                    categoryGrid
                                        .transition(.opacity)
                                }
                            }
                            .animation(.easeInOut(duration: 0.2), value: categorySkeletonActive)
                        }
                        chipsRow
                        amountRow
                        if installmentAvailable && vm.installmentEnabled {
                            installmentCard
                        }
                        noteRow
                        if let error = vm.error {
                            Text(error)
                                .font(.footnote)
                                .foregroundColor(Theme.expense)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else if let flash = flashText {
                            Text(flash)
                                .font(.footnote)
                                .foregroundColor(Theme.income)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 14)
            }

            keypadHiddenByKeyboard
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        // 键盘显隐切换平滑过渡（自绘键盘收起/恢复）
        .animation(.easeInOut(duration: 0.18), value: systemKeyboardShown)
        .toolbar {
            // 分期名称输入的系统键盘加个「完成」
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            }
        }
        .task { await vm.load() }
        // 复制/编辑会带入原金额，默认进入「按数字键即替换」状态；新增从 0 开始不需要
        .onAppear { amountReplaceNext = mode != .add }
        .onChange(of: vm.didSave) { saved in
            if saved {
                dismiss()
                onSaved?()
                // 立即复位：sheet(item:) 复用 VM 时，下一次保存才能再次触发本回调
                vm.resetSaveFlag()
            }
        }
        .onChange(of: transaction?.id ?? "") { _ in
            // sheet(item:) 换了交易（VM 复用）：按新交易重置并重载
            vm.retarget(transaction: transaction, mode: mode)
            amountReplaceNext = mode != .add
            Task { await vm.load() }
        }
        // 校验失败反馈：一次错误触感；金额类失败再让金额卡抖一下（原来只有一行红字，容易漏看）
        .onChange(of: vm.validationFailureCount) { _ in
            Self.errorHaptic.prepare()
            Self.errorHaptic.notificationOccurred(.error)
        }
        .onChange(of: vm.amountValidationFailureCount) { _ in
            withAnimation(.easeInOut(duration: 0.4)) { amountShakeCount += 1 }
        }
        .sheet(isPresented: $showAccountSheet) {
            EditAccountPickerSheet(
                title: vm.type == .transfer ? "选择转出账户" : "选择账户",
                accounts: vm.accounts,
                selectedId: vm.sourceAccountId,
                excludeId: nil
            ) { vm.sourceAccountId = $0 }
        }
        .sheet(isPresented: $showDestAccountSheet) {
            EditAccountPickerSheet(
                title: "选择转入账户",
                accounts: vm.accounts,
                selectedId: vm.destinationAccountId,
                excludeId: vm.sourceAccountId
            ) { vm.destinationAccountId = $0 }
        }
        .sheet(isPresented: $showDateSheet) {
            TransactionDateSheet(date: $vm.date)
        }
        .sheet(isPresented: $showNoteSheet) {
            TransactionNoteSheet(comment: $vm.comment)
        }
        .sheet(isPresented: $showPictureSheet) {
            TransactionPictureSheet(vm: vm)
        }
        .sheet(isPresented: $showMoreSheet) {
            TransactionMoreSheet(vm: vm)
        }
    }

    // MARK: - 顶栏

    /// 非「新增」模式的页面标题：编辑 →「编辑交易」，复制 →「复制为新交易」
    private var modeTitle: String? {
        switch mode {
        case .edit: return "编辑交易"
        case .duplicate: return "复制为新交易"
        case .add: return nil
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            // 关闭
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(HomePalette.ink)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            // 类型切换：常驻三段；余额调整是低频操作，入口放在「更多」里
            Picker("", selection: $vm.type) {
                Text("支出").tag(TransactionType.expense)
                Text("收入").tag(TransactionType.income)
                Text("转账").tag(TransactionType.transfer)
                // 处于余额调整模式时补上这一段，保证分段控件始终有选中态
                // （selection 不在选项里时选中项会丢失），点其余三段即可退出
                if vm.type == .modifyBalance {
                    Text("余额调整").tag(TransactionType.modifyBalance)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 260)
            .onChange(of: vm.type) { _ in vm.typeChanged() }

            Spacer(minLength: 8)

            // 更多（时区/位置/标签）：与左侧关闭键同款 34pt 圆形底衬，图标换成省略号
            // （原来的 plus.circle 看着像「新增」）
            Button {
                showMoreSheet = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(HomePalette.ink)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更多设置")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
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

    // MARK: - 分类网格（先大类、点击展开小类，对齐移动端 Web 快捷布局交互）

    /// 当前交易类型的一级分类（过滤隐藏；常用靠前）
    private var primaryCategories: [TransactionCategory] {
        CategoryUsage.sorted(vm.categories.filter { cat in
            if cat.hidden == true { return false }
            if vm.type == .income { return cat.type == TransactionCategoryType.income.rawValue }
            if vm.type == .expense { return cat.type == TransactionCategoryType.expense.rawValue }
            return true
        }, id: \.id)
    }

    /// 某大类下可见的子分类（常用靠前）
    private func visibleSubCategories(of cat: TransactionCategory) -> [TransactionCategory] {
        CategoryUsage.sorted((cat.subCategories ?? []).filter { $0.hidden != true }, id: \.id)
    }

    /// 按 id 定位分类：返回其所属大类与自身（若自身即大类则 sub 为 nil）
    private func locateCategory(_ id: String) -> (parent: TransactionCategory, sub: TransactionCategory?)? {
        guard !id.isEmpty else { return nil }
        for cat in vm.categories {
            if cat.id == id { return (cat, nil) }
            if let subs = cat.subCategories, let sub = subs.first(where: { $0.id == id }) {
                return (cat, sub)
            }
        }
        return nil
    }

    /// 当前选中分类所属的大类 id（用于宫格高亮）
    private var currentPrimaryId: String? {
        locateCategory(vm.categoryId)?.parent.id
    }

    /// 分类数据尚未到达（加载中且当前类型下一个分类都没有）
    private var categorySkeletonActive: Bool {
        vm.isLoading && primaryCategories.isEmpty
    }

    /// 分类区骨架：与真实网格同尺寸的圆 + 短条占位。淡入 0.2s，引用数据命中缓存时
    /// 加载在几毫秒内完成，骨架基本不可见，不会闪一下
    private var categorySkeleton: some View {
        LazyVGrid(columns: categoryColumns, spacing: 14) {
            ForEach(0..<10, id: \.self) { _ in
                VStack(spacing: 5) {
                    Circle()
                        .fill(Color.primary.opacity(0.06))
                        .frame(width: 44, height: 44)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .frame(width: 28, height: 14)
                }
            }
        }
        .padding(.vertical, 4)
        .modifier(SkeletonPulse())
        .accessibilityHidden(true)
    }

    private var categoryGrid: some View {
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: categoryColumns, spacing: 14) {
                ForEach(primaryCategories, id: \.id) { cat in
                    let selected = currentPrimaryId == cat.id
                    let catColor = (cat.color?.isEmpty == false ? Color(hex: cat.color!) : Theme.brand)
                    let subs = visibleSubCategories(of: cat)
                    Button {
                        if subs.isEmpty {
                            expandedPrimaryId = nil
                            vm.categoryId = cat.id
                        } else {
                            expandedPrimaryId = cat.id
                            vm.categoryId = subs[0].id
                        }
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: CategoryIconCatalog.symbol(cat.icon))
                                .font(.system(size: 17, weight: .medium))
                                .foregroundColor(selected ? .white : HomePalette.ink)
                                .frame(width: 44, height: 44)
                                .background(
                                    Circle().fill(selected ? catColor : Color.primary.opacity(0.06))
                                )
                                .overlay(alignment: .topTrailing) {
                                    // 有小类的大类：右上角小圆点提示可展开
                                    if !subs.isEmpty {
                                        Circle()
                                            .fill(selected ? Color.white.opacity(0.9) : catColor.opacity(0.55))
                                            .frame(width: 6, height: 6)
                                            .offset(x: 3, y: -1)
                                    }
                                }
                            Text(cat.name)
                                .font(.system(size: 13))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundColor(selected ? catColor : HomePalette.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if let expandedId = expandedPrimaryId,
               let parent = primaryCategories.first(where: { $0.id == expandedId }),
               !visibleSubCategories(of: parent).isEmpty {
                subCategoryChipBar(parent)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: expandedPrimaryId)
        .padding(.vertical, 4)
        .onChange(of: vm.categoryId) { newId in
            // 编辑已有交易/切换类型回填分类后，自动展开其所属大类的芯片行
            if let (parent, sub) = locateCategory(newId), sub != nil {
                expandedPrimaryId = parent.id
            }
        }
    }

    /// 小类芯片行：按估算宽度贪心换行（iOS 15 无 FlowLayout，中文宽度可准确估算）
    private func subCategoryChipBar(_ parent: TransactionCategory) -> some View {
        let subs = visibleSubCategories(of: parent)
        let rows = wrapChipRows(subs, availableWidth: UIScreen.main.bounds.width - 32)
        let parentColor = (parent.color?.isEmpty == false ? Color(hex: parent.color!) : Theme.brand)
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(rows.indices, id: \.self) { rowIdx in
                HStack(spacing: 8) {
                    ForEach(rows[rowIdx], id: \.id) { sub in
                        let selected = sub.id == vm.categoryId
                        Text(sub.name)
                            .font(.system(size: 13))
                            .foregroundColor(selected ? .white : HomePalette.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(selected ? parentColor : Color.primary.opacity(0.06))
                            )
                            .onTapGesture { vm.categoryId = sub.id }
                    }
                }
            }
        }
        .padding(.top, 12)
    }

    /// 把芯片按估算宽度贪心分行：中文/全角字符≈字号宽，其余≈0.55 倍字号
    private func wrapChipRows(_ subs: [TransactionCategory], availableWidth: CGFloat) -> [[TransactionCategory]] {
        var rows: [[TransactionCategory]] = []
        var current: [TransactionCategory] = []
        var currentWidth: CGFloat = 0
        for sub in subs {
            var textWidth: CGFloat = 0
            for ch in sub.name {
                let isWide = ch.unicodeScalars.first.map { $0.properties.isIdeographic || $0.value > 0x2E7F } ?? false
                textWidth += isWide ? 13 : 7.5
            }
            let chipWidth = textWidth + 24 + 8   // 水平 padding + 间距
            if currentWidth + chipWidth > availableWidth && !current.isEmpty {
                rows.append(current)
                current = []
                currentWidth = 0
            }
            current.append(sub)
            currentWidth += chipWidth
        }
        if !current.isEmpty { rows.append(current) }
        return rows
    }

    // MARK: - 转账 / 余额调整账户卡

    private var transferCard: some View {
        VStack(spacing: 0) {
            accountCardRow(title: "转出账户", accountId: vm.sourceAccountId) {
                showAccountSheet = true
            }
            Divider().padding(.leading, 14)
            accountCardRow(title: "转入账户", accountId: vm.destinationAccountId) {
                showDestAccountSheet = true
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var adjustCard: some View {
        VStack(spacing: 0) {
            accountCardRow(title: "调整账户", accountId: vm.sourceAccountId) {
                showAccountSheet = true
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func accountCardRow(title: String, accountId: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 14))
                    .foregroundColor(HomePalette.secondary)
                Spacer()
                Text(vm.accounts.first { $0.id == accountId }?.name ?? "请选择")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(accountId.isEmpty ? HomePalette.secondary : HomePalette.ink)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(.tertiaryLabel))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 快捷条 + 备注行

    private var chipsRow: some View {
        HStack(spacing: 8) {
            if vm.type != .transfer && vm.type != .modifyBalance {
                chip(icon: "creditcard", label: accountChipLabel) {
                    showAccountSheet = true
                }
            }
            chip(icon: "calendar", label: dateChipLabel) {
                showDateSheet = true
            }
            chip(icon: "photo", label: vm.pictures.isEmpty ? "图片" : "图片 \(vm.pictures.count)") {
                showPictureSheet = true
            }
            if installmentAvailable {
                chip(icon: "repeat", label: vm.installmentEnabled ? "分期 \(vm.installmentPeriods) 期" : "分期") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        vm.installmentEnabled.toggle()
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - 分期

    /// 分期入口仅在「新增支出」时可用
    private var installmentAvailable: Bool {
        vm.mode == .add && vm.type == .expense
    }

    /// 分期设置卡：名称 + 期数 + 摊还预览
    private var installmentCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("分期名称（如：iPhone 分期）", text: $vm.installmentName)
                .font(.system(size: 14))
                .focused($installmentFieldFocused)

            HStack(spacing: 12) {
                Text("期数")
                    .font(.system(size: 14))
                    .foregroundColor(HomePalette.secondary)
                Spacer(minLength: 8)
                periodAdjustButton(icon: "minus", disabled: vm.installmentPeriods <= 2) {
                    vm.installmentPeriods = max(2, vm.installmentPeriods - 1)
                }
                Text("\(vm.installmentPeriods) 期")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .frame(minWidth: 44)
                periodAdjustButton(icon: "plus", disabled: vm.installmentPeriods >= 60) {
                    vm.installmentPeriods = min(60, vm.installmentPeriods + 1)
                }
            }

            installmentPreview
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func periodAdjustButton(icon: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(disabled ? Color(.tertiaryLabel) : HomePalette.ink)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    /// 摊还预览：每期金额 + 首期日期说明
    @ViewBuilder
    private var installmentPreview: some View {
        let trimmed = vm.amountText.trimmingCharacters(in: .whitespaces)

        if let total = TransactionEditViewModel.evaluateExpression(trimmed), total > 0 {
            let cents = TransactionEditViewModel.toCents(total)
            let periods = max(2, vm.installmentPeriods)
            let per = cents / Int64(periods)
            let last = cents - per * Int64(periods - 1)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text("共 \(periods) 期")
                        .foregroundColor(HomePalette.ink)
                    Text("· 每期 \(AmountFormat.format(per))")
                        .foregroundColor(HomePalette.secondary)
                    if last != per {
                        Text("· 末期 \(AmountFormat.format(last))")
                            .foregroundColor(HomePalette.secondary)
                    }
                }
                .font(.system(size: 13, design: .rounded))

                Text("首期 \(Self.chipDateFormatter.string(from: vm.date)) 起，每月一期按月预记")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } else {
            Text("输入总金额后自动按期均摊")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    private func chip(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12))
                Text(label).font(.system(size: 13)).lineLimit(1)
            }
            .foregroundColor(HomePalette.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }

    /// 金额编辑行：独立出来，不再藏在备注行右侧当只读文字。
    /// 点整行 = 「按数字键重新输金额」；右侧 × 一键清空；复制/编辑带入金额时自动进替换态。
    private var amountRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            // 表达式原式：金额区显示的是求值结果，输完运算符后的数字就看不到自己敲了什么，
            // 这里补一行小字回显原式（只在含运算符且已求出结果时出现）
            if let tape = expressionTape {
                HStack {
                    Spacer(minLength: 0)
                    Text(tape)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .transition(.opacity)
            }

            HStack(spacing: 10) {
                Text("金额")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)

                Spacer(minLength: 0)

                Text("¥")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.secondary)

                Text(displayAmount)
                    .font(.system(size: 30, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(amountColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(amountReplaceNext && !vm.amountText.isEmpty
                                  ? Theme.brand.opacity(0.14) : Color.clear)
                    )

                // 清空键固定占位在金额右侧（与备注行的清空键位置一致）：
                // 空金额时只是透明隐藏，不摘掉视图——否则输入第一位数字时金额会整体跳动
                Button {
                    vm.amountText = ""
                    amountReplaceNext = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(Color(.tertiaryLabel))
                        .frame(width: 34, height: 34)
                        .opacity(vm.amountText.isEmpty ? 0 : 1)
                }
                .buttonStyle(.plain)
                .disabled(vm.amountText.isEmpty)
                .accessibilityLabel("清空金额")
                .accessibilityHidden(vm.amountText.isEmpty)
                .animation(.easeInOut(duration: 0.15), value: vm.amountText.isEmpty)
            }

            if amountReplaceNext && !vm.amountText.isEmpty {
                Text("按数字键直接替换金额；按 + − 可接着原金额运算")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .modifier(ShakeEffect(animatableData: amountShakeCount))
        .animation(.easeInOut(duration: 0.15), value: expressionTape)
        .onTapGesture {
            // 分期名称键盘弹着时点金额，先收键盘再切回自绘数字键盘
            installmentFieldFocused = false
            amountReplaceNext = true
        }
    }

    /// 表达式原式回显（如「12 + 34 =」）：仅当含运算符且表达式完整（能求出结果）时返回；
    /// 未输完时金额区本身就显示原式，不重复
    private var expressionTape: String? {
        let trimmed = vm.amountText.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("+") || trimmed.contains("-"),
              TransactionEditViewModel.evaluateExpression(trimmed) != nil else { return nil }
        return trimmed.map { ch -> String in
            switch ch {
            case "+": return " + "
            case "-": return " − "
            default: return String(ch)
            }
        }.joined() + " ="
    }

    /// 备注行：只展示文本，点整行 / ✎ 进独立备注面板编辑。
    /// 不做内联 TextField：内联输入会弹系统键盘、把自绘数字键盘挤掉，
    /// 内容不到一屏时页面中段会出现一大片空白（观感像页面错位）。
    private var noteRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "text.alignleft")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color(.tertiaryLabel))

            Text(vm.comment.isEmpty ? "备注（可选）" : vm.comment)
                .font(.system(size: 14))
                .foregroundColor(vm.comment.isEmpty ? Color(.placeholderText) : .primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            // 跟金额行对称：备注有内容时给一键清空
            if !vm.comment.isEmpty {
                Button {
                    vm.comment = ""
                    suppressNoteSheetTap = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        suppressNoteSheetTap = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(Color(.tertiaryLabel))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空备注")
            }

            Button {
                showNoteSheet = true
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 15))
                    .foregroundColor(Theme.brand)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Theme.brand.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑备注")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        // 整行可点：点空白处/图标也能进备注面板
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            guard !suppressNoteSheetTap else { return }
            showNoteSheet = true
        }
    }

    private var accountChipLabel: String {
        vm.accounts.first { $0.id == vm.sourceAccountId }?.name ?? "选择账户"
    }

    private var dateChipLabel: String {
        // 非今天带出具体时刻（HH:mm），今天显示「今天 + 时刻」
        if Calendar.current.isDateInToday(vm.date) {
            return "今天 " + Self.chipTimeFormatter.string(from: vm.date)
        }
        return Self.chipDateTimeFormatter.string(from: vm.date)
    }

    /// 金额展示：表达式未输完（末尾是运算符/小数点）时显示原文，否则显示求值结果
    private var displayAmount: String {
        if vm.amountText.isEmpty { return "0.00" }
        let trimmed = vm.amountText.trimmingCharacters(in: .whitespaces)
        if let last = trimmed.last, last == "+" || last == "-" || last == "." {
            return trimmed
        }
        if let value = TransactionEditViewModel.evaluateExpression(trimmed) {
            return Self.amountFormatter.string(from: NSDecimalNumber(decimal: value)) ?? trimmed
        }
        return trimmed
    }

    private var amountColor: Color {
        switch vm.type {
        case .expense: return Theme.expense
        case .income: return Theme.income
        default: return HomePalette.ink
        }
    }

    // MARK: - 键盘

    /// 备注等系统键盘弹出时隐藏自绘数字键盘（否则双键盘叠加占满整屏）；
    /// 失焦后自绘键盘滑回。保持占位高度过渡平滑用 conditional + transition 即可
    @ViewBuilder
    private var keypadHiddenByKeyboard: some View {
        if !systemKeyboardShown {
            keypad
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var keypad: some View {
        LazyVGrid(columns: keyColumns, spacing: 8) {
            ForEach(keys, id: \.self) { key in
                keyButton(key)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 0.5)
                Color(.systemGroupedBackground)
            }
            .ignoresSafeArea(edges: .bottom)
        )
    }

    @ViewBuilder
    private func keyButton(_ key: EditKey) -> some View {
        let isSave = key == .save
        let disabled = (isSave || key == .again) && vm.isLoading
        let btn = Button {
            tapKey(key)
        } label: {
            keyLabel(key)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isSave ? Theme.brand : Color.primary.opacity(0.06))
                )
                .foregroundColor(isSave ? .white : HomePalette.ink)
                .opacity(disabled ? 0.5 : 1)
        }
        // 按压态：轻微缩小 + 变暗（实时跟手），松手回弹
        .buttonStyle(EditKeyStyle(isPrimary: isSave))
        .disabled(disabled)
        // 退格键长按 0.4s 一键清空表达式（点击仍是删一位）；清空后松手触发的
        // tapKey(.del) 因 amountText 已空而空转，无需额外状态
        if key == .del {
            btn.simultaneousGesture(
                LongPressGesture(minimumDuration: 0.4)
                    .onEnded { _ in
                        guard !vm.amountText.isEmpty else { return }
                        vm.amountText = ""
                        amountReplaceNext = false
                    }
            )
        } else {
            btn
        }
    }

    @ViewBuilder
    private func keyLabel(_ key: EditKey) -> some View {
        switch key {
        case .digit(let d):
            Text(d).font(.system(size: 20, weight: .medium))
        case .dot:
            Text(".").font(.system(size: 24, weight: .medium))
        case .del:
            Image(systemName: "delete.left").font(.system(size: 18))
        case .op(let o):
            Text(o).font(.system(size: 22, weight: .medium))
        case .again:
            Text("再记").font(.system(size: 15, weight: .medium)).foregroundColor(Theme.brand)
        case .save:
            Text(vm.isLoading ? "保存中…" : (installmentAvailable && vm.installmentEnabled ? "保存分期" : "保存"))
                .font(.system(size: 16, weight: .semibold))
        }
    }

    /// 保存键触感生成器缓存复用：每次新建实例首次触发有明显延迟（预热 + 实例化开销），
    /// 复用 + prepare 是一次到位的确认反馈的关键；金额输入键已不再使用
    private static let lightHaptic = UIImpactFeedbackGenerator(style: .light)
    private static let mediumHaptic = UIImpactFeedbackGenerator(style: .medium)
    /// 校验失败时的一次错误触感（只在保存前置校验不通过时触发，与逐键输入无关）
    private static let errorHaptic = UINotificationFeedbackGenerator()

    private func tapKey(_ key: EditKey) {
        // 编辑金额时逐键震动很吵：数字/小数点/运算符/退格一律不触发触感，
        // 只在保存类按键保留一次确认反馈
        if key == .save || key == .again {
            let generator = key == .save ? Self.mediumHaptic : Self.lightHaptic
            generator.prepare()
            generator.impactOccurred()
        }
        switch key {
        case .digit(let d):
            // 复制/编辑带入的原金额，第一次按数字键先清掉（100.00 → 5，而不是 100.005）
            if amountReplaceNext {
                vm.amountText = ""
                amountReplaceNext = false
            }
            appendDigit(d)
        case .dot:
            if amountReplaceNext {
                vm.amountText = ""
                amountReplaceNext = false
            }
            appendDot()
        case .del:
            amountReplaceNext = false
            if !vm.amountText.isEmpty { vm.amountText.removeLast() }
        case .op(let o):
            // 运算符表示基于原金额继续算（100.00+5），不替换
            amountReplaceNext = false
            appendOperator(o)
        case .again:
            amountReplaceNext = false
            Task {
                await vm.save(keepOpen: true)
                if vm.error == nil {
                    flashText = "已记一笔 ✓"
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    flashText = nil
                }
            }
        case .save:
            Task { await vm.save() }
        }
    }

    /// 当前正在输入的数字段（最后一个运算符之后的部分）
    private var currentSegment: String {
        if let range = vm.amountText.rangeOfCharacter(from: CharacterSet(charactersIn: "+-"), options: .backwards) {
            return String(vm.amountText[range.upperBound...])
        }
        return vm.amountText
    }

    private func appendDigit(_ d: String) {
        guard vm.amountText.count < 24 else { return }
        let segment = currentSegment
        if segment == "0" {
            // 前导 0 直接替换（0 → 5，而不是 05）
            vm.amountText.removeLast()
        } else if segment == "-0" {
            vm.amountText.removeLast(2)
        }
        vm.amountText += d
    }

    private func appendDot() {
        let segment = currentSegment
        if segment.contains(".") { return }
        if segment.isEmpty {
            vm.amountText += "0."
        } else {
            vm.amountText += "."
        }
    }

    private func appendOperator(_ o: String) {
        guard let last = vm.amountText.last else { return }
        if last == "+" || last == "-" {
            // 连按运算符 → 替换
            vm.amountText.removeLast()
        } else if last == "." {
            vm.amountText.removeLast()
        }
        vm.amountText += o
    }

    // MARK: - 展示辅助

    private static let amountFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f
    }()

    /// 日期（不含时刻）：分期首期文案用
    private static let chipDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f
    }()

    /// 日期 + 时刻：时间胶囊标签用
    private static let chipDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    private static let chipTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()
}

/// 账户选择弹层（单选，点选即回填并关闭）
private struct EditAccountPickerSheet: View {
    let title: String
    let accounts: [Account]
    let selectedId: String
    let excludeId: String?
    let onSelect: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                ForEach(accounts.filter { $0.id != excludeId }, id: \.id) { acc in
                    Button {
                        onSelect(acc.id)
                        dismiss()
                    } label: {
                        HStack {
                            Text(acc.name)
                                .foregroundColor(.primary)
                            Spacer()
                            Text(AmountFormat.format(acc.balance))
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            if acc.id == selectedId {
                                Image(systemName: "checkmark")
                                    .foregroundColor(Theme.brand)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 卡片风弹层（图片 / 更多）

/// 卡片风弹层的分区：小标题 + 14pt 圆角卡片（与记账页主体卡片同一套视觉）
private struct SheetCard<Content: View>: View {
    let title: String
    private let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

/// 弹层底部主按钮（渐变主色，与日期弹层一致）
private struct CardSheetPrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Theme.aiGradient)
                )
        }
        .buttonStyle(.plain)
    }
}

/// 弹层卡片内的「标题 + 当前值 + 箭头/对勾」行
private struct SheetCardRow: View {
    let title: String
    var value: String? = nil
    var isActive: Bool = false
    var showChevron: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 14))
                .foregroundColor(HomePalette.ink)
            Spacer()
            if let value = value {
                Text(value)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(HomePalette.ink)
                    .lineLimit(1)
            }
            if isActive {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.brand)
            } else if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(.tertiaryLabel))
            }
        }
        .contentShape(Rectangle())
    }
}

/// 图片弹层：已上传缩略图 + 添加按钮，卡片风
private struct TransactionPictureSheet: View {
    @ObservedObject var vm: TransactionEditViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        SheetCard(title: vm.pictures.isEmpty ? "图片" : "已添加 \(vm.pictures.count) 张") {
                            PicturePickerSection(vm: vm)
                        }
                        Text("图片在保存时随交易一并上传")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .padding(16)
                }
                CardSheetPrimaryButton(title: "完成") { dismiss() }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("图片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
        // iOS 15：sheet 内 NavigationView 压成 stack
        .navigationViewStyle(.stack)
    }
}

/// 「更多」弹层：时区 / 地理位置 / 标签 / 交易类型，卡片风
private struct TransactionMoreSheet: View {
    @ObservedObject var vm: TransactionEditViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        SheetCard(title: "时区") {
                            NavigationLink {
                                TimeZonePickerList(selection: $vm.timeZoneIdentifier)
                            } label: {
                                SheetCardRow(
                                    title: "当前时区",
                                    value: TimeZonePickerList.displayName(vm.timeZoneIdentifier),
                                    showChevron: true
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        SheetCard(title: "地理位置") {
                            GeoLocationRow(geoLocation: $vm.geoLocation)
                        }

                        if !vm.tags.isEmpty {
                            SheetCard(title: "标签") {
                                TagSelector(tags: vm.tags, groups: vm.tagGroups, selected: $vm.selectedTagIds)
                            }
                        }

                        SheetCard(title: "交易类型") {
                            Button {
                                vm.type = vm.type == .modifyBalance ? .expense : .modifyBalance
                                dismiss()
                            } label: {
                                SheetCardRow(
                                    title: vm.type == .modifyBalance ? "余额调整（已开启）" : "余额调整",
                                    isActive: vm.type == .modifyBalance
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        // 仅编辑模式：删除入口（原来要退出编辑页另找）
                        if vm.mode == .edit {
                            Button {
                                confirmDelete = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "trash")
                                    Text("删除这笔交易")
                                }
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(Theme.expense)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Theme.expense.opacity(0.12))
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(vm.isLoading)
                        }
                    }
                    .padding(16)
                }
                CardSheetPrimaryButton(title: "完成") { dismiss() }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("更多")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .confirmationDialog("删除这笔交易？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    Task {
                        // 先收起「更多」弹层再删：删除成功会关闭整个编辑页，
                        // 嵌套弹层没收完时 dismiss 只会关掉最上面那层
                        dismiss()
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        await vm.delete()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后无法恢复")
            }
        }
        // iOS 15：sheet 内 NavigationView 压成 stack
        .navigationViewStyle(.stack)
    }
}

/// 时区选择列表（东八区排最前，其余按 offset 升序；点选即回写）
private struct TimeZonePickerList: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss

    private static let all: [String] = {
        var ids = TimeZone.knownTimeZoneIdentifiers.sorted {
            let a = TimeZone(identifier: $0)?.secondsFromGMT() ?? 0
            let b = TimeZone(identifier: $1)?.secondsFromGMT() ?? 0
            return a < b
        }
        // 把「上海」提到最前（国内用户默认）
        let asiaShanghai = "Asia/Shanghai"
        if let idx = ids.firstIndex(of: asiaShanghai) {
            ids.remove(at: idx)
            ids.insert(asiaShanghai, at: 0)
        }
        return ids
    }()

    /// 时区显示名（中文名 + UTC 偏移）
    static func displayName(_ id: String) -> String {
        guard let tz = TimeZone(identifier: id) else { return id }
        let offset = tz.secondsFromGMT() / 60
        let sign = offset >= 0 ? "+" : ""
        let hours = offset / 60
        let mins = abs(offset) % 60
        let offsetStr = mins == 0 ? "\(sign)\(hours)" : "\(sign)\(hours):\(String(format: "%02d", mins))"
        let name = tz.localizedName(for: .standard, locale: Locale(identifier: "zh_CN")) ?? id
        return "\(name) (UTC\(offsetStr))"
    }

    var body: some View {
        List {
            ForEach(Self.all, id: \.self) { tz in
                Button {
                    selection = tz
                    dismiss()
                } label: {
                    HStack {
                        Text(Self.displayName(tz))
                            .foregroundColor(.primary)
                        Spacer()
                        if tz == selection {
                            Image(systemName: "checkmark")
                                .foregroundColor(Theme.brand)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("时区")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 日期时间选择

/// 交易日期 / 时间选择弹层。
/// 原来是一个五列合并滚轮（年月日 + 时分挤在一起），滑起来又长又容易滑错；
/// 这里拆成「日期 / 时间」两段各自独立的滚轮，并在顶部给今天/昨天/前天快捷切换
/// （保留已选时刻，补记几天前的账一键到位）。
private struct TransactionDateSheet: View {
    @Binding var date: Date
    @Environment(\.dismiss) private var dismiss
    /// 0 = 日期，1 = 时间（记账多数只改日期，默认停在日期段）
    @State private var segment = 0
    /// 草稿值：点「完成」才回写，取消不影响原值
    @State private var working: Date

    init(date: Binding<Date>) {
        _date = date
        _working = State(initialValue: date.wrappedValue)
    }

    /// 日期滚轮：只取年月日，时刻沿用已选值（避免选日期时把时间冲成 00:00）
    private var datePart: Binding<Date> {
        Binding(
            get: { working },
            set: { newValue in
                let cal = Calendar.current
                let d = cal.dateComponents([.year, .month, .day], from: newValue)
                let t = cal.dateComponents([.hour, .minute], from: working)
                working = cal.date(from: DateComponents(year: d.year, month: d.month, day: d.day,
                                                        hour: t.hour, minute: t.minute, second: 0)) ?? newValue
            }
        )
    }

    /// 时间滚轮：只取时分，日期沿用已选值
    private var timePart: Binding<Date> {
        Binding(
            get: { working },
            set: { newValue in
                let cal = Calendar.current
                let t = cal.dateComponents([.hour, .minute], from: newValue)
                let d = cal.dateComponents([.year, .month, .day], from: working)
                working = cal.date(from: DateComponents(year: d.year, month: d.month, day: d.day,
                                                        hour: t.hour, minute: t.minute, second: 0)) ?? newValue
            }
        )
    }

    private let quickDays: [(title: String, offset: Int)] = [("今天", 0), ("昨天", -1), ("前天", -2)]

    /// 以今天为基准偏移若干天，时刻沿用当前草稿值
    private func shiftedDay(_ days: Int) -> Date {
        let cal = Calendar.current
        let base = cal.date(byAdding: .day, value: days, to: Date()) ?? Date()
        let t = cal.dateComponents([.hour, .minute], from: working)
        return cal.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: base) ?? base
    }

    private func quickChip(_ title: String, days: Int) -> some View {
        let on = Calendar.current.isDate(working, inSameDayAs: shiftedDay(days))
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                working = shiftedDay(days)
            }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: on ? .semibold : .regular))
                .foregroundColor(on ? .white : HomePalette.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Capsule().fill(on ? Theme.brand : Color.primary.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Text(Self.titleFormatter.string(from: working))
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .foregroundColor(HomePalette.ink)
                    .padding(.top, 14)

                HStack(spacing: 8) {
                    ForEach(quickDays.indices, id: \.self) { i in
                        quickChip(quickDays[i].title, days: quickDays[i].offset)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)

                Picker("", selection: $segment) {
                    Text("日期").tag(0)
                    Text("时间").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.top, 16)

                Group {
                    if segment == 0 {
                        DatePicker("", selection: datePart, displayedComponents: .date)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                            // 滚轮强制中文（年/月/日），不随系统语言变英文
                            .environment(\.locale, Locale(identifier: "zh_CN"))
                    } else {
                        DatePicker("", selection: timePart, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                            .environment(\.locale, Locale(identifier: "zh_CN"))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 216)
                .padding(.top, 8)

                Spacer(minLength: 0)

                Button {
                    date = working
                    dismiss()
                } label: {
                    Text("完成")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Theme.aiGradient))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("选择时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
        // iOS 15：sheet 内的 NavigationView 一律压成 stack，避免 iPad/横屏被拆成分栏
        .navigationViewStyle(.stack)
    }

    /// 「12月7日 周一 16:45」——带星期，方便核对补记的是哪天
    private static let titleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE HH:mm"
        return f
    }()
}

// MARK: - 备注编辑面板

/// 备注独立编辑面板：多行输入、自动聚焦、「完成」回写。
/// 放在独立 sheet 里而不是主编辑页内联输入：内联输入会弹系统键盘、把自绘数字键盘顶掉，
/// 内容不到一屏时页面中段会出现一大片空白，观感像页面错位。
private struct TransactionNoteSheet: View {
    @Binding var comment: String
    @Environment(\.dismiss) private var dismiss
    /// 草稿：点「完成」才回写，取消不影响原值
    @State private var draft: String
    @FocusState private var focused: Bool

    init(comment: Binding<String>) {
        _comment = comment
        _draft = State(initialValue: comment.wrappedValue)
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $draft)
                        .focused($focused)
                        .font(.system(size: 15))
                        .frame(maxWidth: .infinity)
                        .frame(height: 200)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)

                    // 占位提示放在 TextEditor 之上（TextEditor 自带背景会盖住底层文字）
                    if draft.isEmpty {
                        Text("备注（可选）")
                            .font(.system(size: 15))
                            .foregroundColor(Color(.placeholderText))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                Text("备注会随这笔交易一起保存")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        comment = draft
                        dismiss()
                    }
                    .font(.system(size: 16, weight: .semibold))
                }
            }
        }
        // iOS 15：sheet 内 NavigationView 压成 stack
        .navigationViewStyle(.stack)
        .onAppear {
            // 等 sheet 转场结束再聚焦，避免键盘与转场动画抢时序
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                focused = true
            }
        }
    }
}

// MARK: - 地理位置（CoreLocation 获取）

/// 地理位置行：展示当前经纬度 + 获取/清除按钮。
struct GeoLocationRow: View {
    @Binding var geoLocation: TransactionGeoLocation?
    @State private var isLocating = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let geo = geoLocation {
                Text("\(geo.latitude, specifier: "%.6f"), \(geo.longitude, specifier: "%.6f")")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            } else if let error = error {
                Text(error).font(.footnote).foregroundColor(Theme.expense)
            }

            HStack(spacing: 10) {
                Button {
                    requestLocation()
                } label: {
                    HStack(spacing: 5) {
                        if isLocating {
                            ProgressView()
                        } else {
                            Image(systemName: "location")
                        }
                        Text(isLocating ? "定位中…" : "获取当前位置")
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.brand)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(Theme.brand.opacity(0.12)))
                    .opacity(isLocating ? 0.6 : 1)
                }
                .buttonStyle(.plain)
                .disabled(isLocating)

                if geoLocation != nil {
                    Button {
                        geoLocation = nil
                    } label: {
                        Text("清除")
                            .font(.system(size: 14))
                            .foregroundColor(Theme.expense)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Theme.expense.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func requestLocation() {
        isLocating = true
        error = nil
        LocationHelper.shared.requestCurrentLocation { result in
            DispatchQueue.main.async {
                isLocating = false
                switch result {
                case .success(let coord):
                    geoLocation = TransactionGeoLocation(latitude: coord.latitude, longitude: coord.longitude)
                case .failure(let err):
                    error = err.errorDescription
                }
            }
        }
    }
}

/// CoreLocation 单次定位封装（iOS 15 无 async CLLocationManager，用 delegate 回调）
final class LocationHelper: NSObject, CLLocationManagerDelegate {
    /// 定位错误（供 Result 使用）
    enum LocationError: LocalizedError {
        case denied
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .denied: return "未授权定位，请在系统设置中开启"
            case .failed(let msg): return "定位失败：\(msg)"
            }
        }
    }

    static let shared = LocationHelper()

    private var manager: CLLocationManager?
    private var completion: ((Result<CLLocationCoordinate2D, LocationError>) -> Void)?

    func requestCurrentLocation(_ completion: @escaping (Result<CLLocationCoordinate2D, LocationError>) -> Void) {
        self.completion = completion
        let manager = CLLocationManager()
        self.manager = manager
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters

        let status = manager.authorizationStatus
        switch status {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        default:
            self.completion?(.failure(.denied))
            self.completion = nil
            self.manager = nil
        }
    }

    func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.requestLocation()
        } else if status == .denied || status == .restricted {
            completion?(.failure(.denied))
            completion = nil
            self.manager = nil
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        completion?(.success(loc.coordinate))
        completion = nil
        self.manager = nil
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        completion?(.failure(.failed(error.localizedDescription)))
        completion = nil
        self.manager = nil
    }
}

// MARK: - 标签多选

/// 标签多选：按标签组分组，点击切换选中（chip 风格，与 Web 一致）
struct TagSelector: View {
    let tags: [TransactionTag]
    let groups: [TransactionTagGroup]
    @Binding var selected: Set<String>

    private let columns = [GridItem(.adaptive(minimum: 76), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(TagGrouping.sections(tags: tags, groups: groups)) { section in
                VStack(alignment: .leading, spacing: 6) {
                    Text(section.name)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(section.tags) { tag in
                            chip(tag)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func chip(_ tag: TransactionTag) -> some View {
        let on = selected.contains(tag.id)
        return Button {
            if on { selected.remove(tag.id) } else { selected.insert(tag.id) }
        } label: {
            HStack(spacing: 4) {
                if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                Text(tag.name).lineLimit(1)
            }
            .font(.footnote)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(on ? Theme.brand : Color(.tertiarySystemFill))
            .foregroundColor(on ? .white : .primary)
            .cornerRadius(14)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 图片选择与预览

/// 图片区：已上传缩略图（可删）+ 添加按钮（相册选图）
struct PicturePickerSection: View {
    @ObservedObject var vm: TransactionEditViewModel
    @State private var showPicker = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !vm.pictures.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(vm.pictures) { p in
                            ZStack(alignment: .topTrailing) {
                                Group {
                                    if let img = p.image {
                                        Image(uiImage: img).resizable().scaledToFill()
                                    } else {
                                        Color(.tertiarySystemFill)
                                            .overlay(Image(systemName: "photo").foregroundColor(.secondary))
                                    }
                                }
                                .frame(width: 72, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 10))

                                Button {
                                    vm.removePicture(p.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 16))
                                        .foregroundColor(.white)
                                        .background(Circle().fill(Color.black.opacity(0.5)))
                                }
                                .buttonStyle(.plain)
                                .offset(x: 5, y: -5)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }

            Button {
                showPicker = true
            } label: {
                HStack(spacing: 6) {
                    if vm.isUploadingPicture {
                        ProgressView()
                    } else {
                        Image(systemName: "photo")
                    }
                    Text(vm.isUploadingPicture ? "上传中…" : "添加图片")
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Theme.brand)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Capsule().fill(Theme.brand.opacity(0.12)))
                .opacity(vm.isUploadingPicture ? 0.6 : 1)
            }
            .buttonStyle(.plain)
            .disabled(vm.isUploadingPicture)
        }
        .sheet(isPresented: $showPicker) {
            PhotoPicker { imageData in
                Task { await vm.uploadPicture(imageData) }
            }
        }
    }
}

// MARK: - 相册选图（PHPicker，免权限）

/// 最小化的 PHPicker 封装：单选一张，回调 JPEG 数据。
/// 用 PHPickerViewController 而非 UIImagePickerController，避免相册权限弹窗。
struct PhotoPicker: UIViewControllerRepresentable {
    let onPicked: (Data) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: (Data) -> Void
        init(onPicked: @escaping (Data) -> Void) { self.onPicked = onPicked }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else { return }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                guard let image = object as? UIImage,
                      let data = Self.downsampledJPEGData(image, maxDimension: 1600) else { return }
                DispatchQueue.main.async { self.onPicked(data) }
            }
        }

        /// 落库前压图：长边压到 maxDimension（与 AI 识图同口径），避免 48MP 原图整解码上传
        private static func downsampledJPEGData(_ image: UIImage, maxDimension: CGFloat) -> Data? {
            let longEdge = max(image.size.width, image.size.height) * image.scale
            guard longEdge > maxDimension else { return image.jpegData(compressionQuality: 0.8) }
            let ratio = maxDimension / longEdge
            let newSize = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
            let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
            return resized.jpegData(compressionQuality: 0.8)
        }
    }
}
