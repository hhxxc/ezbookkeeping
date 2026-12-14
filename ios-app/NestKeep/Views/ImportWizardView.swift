import SwiftUI
import UniformTypeIdentifiers

/// 原生账单导入向导。
/// - ezBookkeeping 自家导出的 CSV/TSV：后端内置解析器，零列映射，选文件即可导入。
/// - 支付宝 / 微信支付账单 CSV：后端已有解析器，解析后需要把账单里的账户名、分类名
///   对应到本账户已有的账户和分类（与网页版导入向导同一步骤），对应完再导入。
/// 流程：选格式 → 选文件 → 后端解析预览 →（第三方账单：账户/分类对应）→ 确认导入。
/// 自定义格式（列映射/类型映射）仍请用 Web 端数据管理页。
struct ImportWizardView: View {
    /// 导入成功后回调（外层刷新列表/汇总）
    let onImported: () -> Void
    @Environment(\.dismiss) private var dismiss

    @StateObject private var vm = ImportWizardViewModel()

    enum ImportFormat: String, CaseIterable, Identifiable {
        case csv = "ezbookkeeping_csv"
        case tsv = "ezbookkeeping_tsv"
        case alipayApp = "alipay_app_csv"
        case alipayWeb = "alipay_web_csv"
        case wechat = "wechat_pay_app_csv"

        var id: String { rawValue }
        var label: String {
            switch self {
            case .csv: return "巢记 CSV（逗号分隔）"
            case .tsv: return "巢记 TSV（制表符分隔）"
            case .alipayApp: return "支付宝账单（App 导出 CSV）"
            case .alipayWeb: return "支付宝账单（网页导出 CSV）"
            case .wechat: return "微信支付账单（CSV）"
            }
        }
        var fileExtension: String { self == .tsv ? "tsv" : "csv" }
        /// 第三方账单：解析后要把账单里的账户名 / 分类名对应到本账户的账户和分类
        var needsMapping: Bool { self != .csv && self != .tsv }
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("文件格式"), footer: Text("巢记格式支持本 App 导出的 CSV/TSV 文件（设置 → 数据管理 → 导出）。支付宝 / 微信账单请先在电脑或解压工具里取出 CSV 文件再选择，不支持直接选 zip 压缩包。其他格式（自定义列映射等）请使用网页版导入。")) {
                    Picker("格式", selection: $vm.format) {
                        ForEach(ImportFormat.allCases) { f in
                            Text(f.label).tag(f)
                        }
                    }
                }

                Section {
                    Button {
                        vm.showFilePicker = true
                    } label: {
                        Label(vm.fileName.isEmpty ? "选择文件" : "重新选择：\(vm.fileName)",
                              systemImage: "doc.badge.plus")
                    }
                    .disabled(vm.busy)
                } header: {
                    Text("选择文件")
                }

                switch vm.phase {
                case .parsing:
                    Section {
                        HStack(spacing: 8) {
                            Spacer()
                            ProgressView()
                            Text("正在解析…").font(.footnote).foregroundColor(.secondary)
                            Spacer()
                        }
                    }
                case .parseFailed:
                    Section {
                        Label(vm.error ?? "解析失败", systemImage: "exclamationmark.triangle")
                            .foregroundColor(.orange)
                            .font(.footnote)
                    }
                case .parsed, .importing, .imported:
                    Section(header: Text("解析结果")) {
                        Text("共解析出 \(vm.parsed.count) 笔账单")
                            .font(.subheadline)
                        ForEach(Array(vm.parsed.prefix(50).enumerated()), id: \.offset) { _, tx in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(Self.typeLabel(tx.type))
                                        .font(.footnote)
                                        .foregroundColor(Self.typeColor(tx.type))
                                    Spacer()
                                    Text(Self.amountText(tx))
                                        .font(.subheadline.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundColor(Self.typeColor(tx.type))
                                }
                                HStack(spacing: 6) {
                                    Text(Self.timeText(tx))
                                    if let cat = tx.originalCategoryName, !cat.isEmpty {
                                        Text("· \(cat)")
                                    }
                                    if let acc = tx.originalSourceAccountName, !acc.isEmpty {
                                        Text("· \(acc)")
                                    }
                                    if let comment = tx.comment, !comment.isEmpty {
                                        Text("· \(comment)").lineLimit(1)
                                    }
                                }
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            }
                            .padding(.vertical, 2)
                        }
                        if vm.parsed.count > 50 {
                            Text("…仅预览前 50 笔，导入时包含全部")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                    }

                    switch vm.phase {
                    case .importing:
                        Section {
                            HStack(spacing: 8) {
                                Spacer()
                                ProgressView()
                                Text("正在导入…").font(.footnote).foregroundColor(.secondary)
                                Spacer()
                            }
                        }
                    case .imported:
                        Section {
                            Label("导入成功：共 \(vm.importedCount) 笔", systemImage: "checkmark.circle.fill")
                                .foregroundColor(.green)
                        }
                    default:
                        Section {
                            Button {
                                Task { await vm.submitImport(onImported: onImported) }
                            } label: {
                                Text("确认导入 \(vm.parsed.count) 笔")
                                    .frame(maxWidth: .infinity)
                            }
                            .disabled(vm.busy || vm.parsed.isEmpty || (vm.format.needsMapping && !vm.mappingComplete))
                        } footer: {
                            if vm.format.needsMapping && !vm.mappingComplete {
                                Text("请先把下方「账户对应」「分类对应」全部选好，再导入。")
                            } else {
                                Text("导入前建议先在数据管理页导出一份备份。重复导入同一文件可能产生重复账单。")
                            }
                        }

                        // 第三方账单：账单里的账户名 / 分类名 → 本账户的账户 / 分类
                        if vm.format.needsMapping {
                            if !vm.unmappedAccountNames.isEmpty {
                                Section(header: Text("账户对应"),
                                        footer: Text("账单里的账户名在本账户里找不到同名账户，请选择记到哪个账户。")) {
                                    ForEach(vm.unmappedAccountNames, id: \.self) { name in
                                        Picker(name, selection: vm.accountBinding(name)) {
                                            Text("请选择").tag(String?.none)
                                            ForEach(vm.accounts) { acc in
                                                Text(acc.name).tag(String?.some(acc.id))
                                            }
                                        }
                                    }
                                }
                            }
                            if !vm.unmappedCategories.isEmpty {
                                Section(header: Text("分类对应"),
                                        footer: Text("账单里的分类名在本账户里找不到同名分类，请选择记到哪个分类。")) {
                                    ForEach(vm.unmappedCategories, id: \.key) { item in
                                        Picker("\(Self.typeLabel(item.type)) · \(item.name)",
                                               selection: vm.categoryBinding(item.key)) {
                                            Text("请选择").tag(String?.none)
                                            ForEach(vm.categories(forType: item.type), id: \.id) { cat in
                                                Text(cat.name).tag(String?.some(cat.id))
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                default:
                    EmptyView()
                }

                if let error = vm.error, vm.phase != .parseFailed {
                    Section { Text(error).foregroundColor(.red).font(.footnote) }
                }
            }
            .navigationTitle("导入账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if vm.busy { ProgressView() }
                }
            }
            .fileImporter(
                isPresented: $vm.showFilePicker,
                allowedContentTypes: [Self.csvType, Self.tsvType, .plainText],
                allowsMultipleSelection: false
            ) { result in
                vm.handlePickedFile(result)
            }
            .interactiveDismissDisabled(vm.busy)
        }
        .navigationViewStyle(.stack)
    }

    // 某些 SDK 无 UTType.commaDelimitedText 静态成员，用 UTI 字符串构造更稳
    static let csvType = UTType("public.comma-separated-values-text") ?? .plainText
    static let tsvType = UTType("public.tab-separated-values-text") ?? .plainText

    // MARK: - 展示辅助

    static func typeLabel(_ type: Int) -> String {
        switch TransactionType(rawValue: type) {
        case .income: return "收入"
        case .expense: return "支出"
        case .transfer: return "转账"
        case .modifyBalance: return "余额调整"
        default: return "未知"
        }
    }

    static func typeColor(_ type: Int) -> Color {
        switch TransactionType(rawValue: type) {
        case .income: return Theme.income
        case .expense: return Theme.expense
        case .transfer: return .gray
        case .modifyBalance: return Theme.brand
        default: return .primary
        }
    }

    static func amountText(_ tx: ImportParsedTransaction) -> String {
        let prefix = tx.type == TransactionType.income.rawValue ? "+" : (tx.type == TransactionType.expense.rawValue ? "-" : "")
        return prefix + AmountFormat.format(tx.sourceAmount, currency: nil)
    }

    static func timeText(_ tx: ImportParsedTransaction) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(tx.time) / 1000)
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}

// MARK: - ViewModel

@MainActor
final class ImportWizardViewModel: ObservableObject {
    @Published var format: ImportWizardView.ImportFormat = .csv
    @Published var showFilePicker = false
    @Published var fileName = ""
    @Published var parsed: [ImportParsedTransaction] = []
    @Published var importedCount = 0
    @Published var error: String?
    @Published var phase: Phase = .idle
    @Published var busy = false

    enum Phase { case idle, parsing, parseFailed, parsed, importing, imported }

    private var pendingFileData: Data?

    // MARK: 第三方账单的账户 / 分类对应

    /// 本账户已有的账户 / 分类（用于把账单里的原始名称对应过来）
    @Published private(set) var accounts: [Account] = []
    private var allCategories: [TransactionCategory] = []
    /// 账单里的原始账户名 → 选定的账户 id
    @Published private(set) var accountMapping: [String: String] = [:]
    /// "类型|原始分类名" → 选定的分类 id
    @Published private(set) var categoryMapping: [String: String] = [:]

    /// 解析结果里还没对应到本账户的原始账户名（去重，保持出现顺序）
    var unmappedAccountNames: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for tx in parsed {
            for (id, name) in [(tx.sourceAccountId, tx.originalSourceAccountName),
                              (tx.destinationAccountId, tx.originalDestinationAccountName)] {
                guard let name = name, !name.isEmpty, !validAccountIds.contains(id ?? "") else { continue }
                if seen.insert(name).inserted { out.append(name) }
            }
        }
        return out
    }

    /// 还没对应到本分类的「交易类型 + 原始分类名」（仅支出 / 收入需要分类）
    var unmappedCategories: [(key: String, type: Int, name: String)] {
        var seen = Set<String>()
        var out: [(key: String, type: Int, name: String)] = []
        for tx in parsed {
            let type = tx.type
            guard type == TransactionType.expense.rawValue || type == TransactionType.income.rawValue,
                  let name = tx.originalCategoryName, !name.isEmpty,
                  !validCategoryIds.contains(tx.categoryId ?? "") else { continue }
            let key = "\(type)|\(name)"
            if seen.insert(key).inserted { out.append((key, type, name)) }
        }
        return out
    }

    /// 账户 / 分类是否全部对应完（非第三方账单恒为 true）
    var mappingComplete: Bool {
        guard format.needsMapping else { return true }
        for name in unmappedAccountNames {
            guard let id = accountMapping[name], validAccountIds.contains(id) else { return false }
        }
        for item in unmappedCategories {
            guard let id = categoryMapping[item.key], validCategoryIds.contains(id) else { return false }
        }
        return true
    }

    private var validAccountIds: Set<String> { Set(accounts.map(\.id)) }
    private var validCategoryIds: Set<String> { Set(allCategories.flatMap { [$0.id] + ($0.subCategories ?? []).map(\.id) }) }

    func accountBinding(_ name: String) -> Binding<String?> {
        Binding(
            get: { self.accountMapping[name] },
            set: { self.accountMapping[name] = $0 }
        )
    }

    func categoryBinding(_ key: String) -> Binding<String?> {
        Binding(
            get: { self.categoryMapping[key] },
            set: { self.categoryMapping[key] = $0 }
        )
    }

    /// 某交易类型下可选的分类（含小类，显示为「大类/小类」；过滤隐藏）
    func categories(forType type: Int) -> [(id: String, name: String)] {
        let wantType = type == TransactionType.income.rawValue
            ? TransactionCategoryType.income.rawValue
            : TransactionCategoryType.expense.rawValue
        var out: [(id: String, name: String)] = []
        for cat in allCategories where cat.type == wantType && cat.hidden != true {
            let subs = (cat.subCategories ?? []).filter { $0.hidden != true }
            if subs.isEmpty {
                out.append((cat.id, cat.name))
            } else {
                for sub in subs { out.append((sub.id, "\(cat.name)/\(sub.name)")) }
            }
        }
        return out
    }

    /// 换文件 / 换格式后清空对应关系
    private func resetMapping() {
        accountMapping = [:]
        categoryMapping = [:]
    }

    /// 把对应关系写回解析结果（字段是只读的，逐条重建）
    private func mappedTransactions() -> [ImportParsedTransaction] {
        parsed.map { tx in
            var sourceId = tx.sourceAccountId ?? ""
            if !validAccountIds.contains(sourceId), let name = tx.originalSourceAccountName, !name.isEmpty {
                sourceId = accountMapping[name] ?? sourceId
            }
            var destId = tx.destinationAccountId ?? ""
            if !validAccountIds.contains(destId),
               let name = tx.originalDestinationAccountName, !name.isEmpty {
                destId = accountMapping[name] ?? destId
            }
            var categoryId = tx.categoryId
            if !validCategoryIds.contains(categoryId ?? ""),
               let name = tx.originalCategoryName, !name.isEmpty {
                categoryId = categoryMapping["\(tx.type)|\(name)"] ?? categoryId
            }
            return ImportParsedTransaction(
                type: tx.type,
                categoryId: categoryId,
                originalCategoryName: tx.originalCategoryName,
                time: tx.time,
                utcOffset: tx.utcOffset,
                sourceAccountId: sourceId.isEmpty ? nil : sourceId,
                originalSourceAccountName: tx.originalSourceAccountName,
                sourceAmount: tx.sourceAmount,
                destinationAccountId: destId.isEmpty ? nil : destId,
                originalDestinationAccountName: tx.originalDestinationAccountName,
                destinationAmount: tx.destinationAmount,
                tagIds: tx.tagIds,
                comment: tx.comment
            )
        }
    }

    /// 文件选择回调：读取内容并请求后端解析
    func handlePickedFile(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            error = "无法读取所选文件"
            phase = .parseFailed
            return
        }
        fileName = url.lastPathComponent
        // 按扩展名自动纠正巢记格式（csv → ezbookkeeping_csv，tsv → ezbookkeeping_tsv）；
        // 第三方账单不按扩展名改写，否则支付宝/微信格式会被误改回巢记格式
        let ext = url.pathExtension.lowercased()
        if !format.needsMapping {
            if ext == "tsv" { format = .tsv } else if ext == "csv" { format = .csv }
        }
        resetMapping()
        pendingFileData = data
        Task { await parse(fileData: data) }
    }

    /// multipart 上传解析：fileType + file 两个表单字段
    func parse(fileData: Data) async {
        busy = true
        phase = .parsing
        error = nil
        parsed = []
        do {
            let boundary = "----NestKeepBoundary\(UUID().uuidString)"
            guard var components = URLComponents(
                url: AppSettings.shared.serverURL.appendingPathComponent("/api/v1/transactions/parse_import.json"),
                resolvingAgainstBaseURL: false), let url = components.url else {
                throw APIError.invalidURL
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let token = AuthManager.shared.token {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let tz = TimeZone.current
            req.setValue("\(tz.secondsFromGMT() / 60)", forHTTPHeaderField: "X-Timezone-Offset")
            req.setValue(tz.identifier, forHTTPHeaderField: "X-Timezone-Name")

            var body = Data()
            func addField(_ name: String, _ value: String) {
                body.append("--\(boundary)\r\n".data(using: .utf8)!)
                body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
                body.append(value.data(using: .utf8)!)
                body.append("\r\n".data(using: .utf8)!)
            }
            addField("fileType", format.rawValue)
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"file\"; filename=\"import.\(format.fileExtension)\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
            body.append(fileData)
            body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
            req.httpBody = body

            let (data, _) = try await URLSession.shared.data(for: req)
            let decoder = JSONDecoder()
            guard let envelope = try? decoder.decode(APIEnvelope<ImportParsedPage>.self, from: data) else {
                throw APIError.invalidResponse
            }
            guard envelope.success, let result = envelope.result else {
                throw APIError.server(code: envelope.errorCode ?? -1,
                                      message: envelope.errorMessage ?? "解析失败")
            }
            parsed = result.items
            phase = .parsed
            // 第三方账单：拉本账户的账户 / 分类，用于对应账单里的原始名称
            if format.needsMapping {
                accounts = (try? await AppDataStore.shared.getAccounts()) ?? []
                allCategories = (try? await AppDataStore.shared.getCategories()) ?? []
            }
        } catch {
            self.error = (error as? APIError)?.errorDescription ?? error.localizedDescription
            phase = .parseFailed
        }
        busy = false
    }

    /// 确认导入：parse 结果（第三方账单先写回账户 / 分类对应）原样提交（字段与 TransactionCreateRequest 对齐）
    func submitImport(onImported: @escaping () -> Void) async {
        guard !parsed.isEmpty else { return }
        busy = true
        phase = .importing
        error = nil
        do {
            let body = ImportSubmitRequest(
                transactions: format.needsMapping ? mappedTransactions() : parsed,
                clientSessionId: UUID().uuidString
            )
            let count: Int = try await APIClient.shared.request(
                "/api/v1/transactions/import.json", method: .POST, body: body
            )
            importedCount = count
            phase = .imported
            onImported()
        } catch {
            self.error = (error as? APIError)?.errorDescription ?? error.localizedDescription
            phase = .parsed
        }
        busy = false
    }
}

// MARK: - 模型（与后端 JSON 对齐）

/// parse_import 响应的单条解析结果（int64 id 均为字符串化传输）
struct ImportParsedTransaction: Codable {
    let type: Int
    let categoryId: String?
    let originalCategoryName: String?
    let time: Int64
    let utcOffset: Int?
    let sourceAccountId: String?
    let originalSourceAccountName: String?
    let sourceAmount: Int64
    let destinationAccountId: String?
    /// 账单里的原始转入账户名（第三方账单对应账户时用）
    let originalDestinationAccountName: String?
    let destinationAmount: Int64?
    let tagIds: [String]?
    let comment: String?
}

struct ImportParsedPage: Codable {
    let items: [ImportParsedTransaction]
    let totalCount: Int64?
}

/// import.json 请求体：解析结果原样回传 + 客户端会话 id（后端防重复提交）
struct ImportSubmitRequest: Encodable {
    let transactions: [ImportParsedTransaction]
    let clientSessionId: String
}
