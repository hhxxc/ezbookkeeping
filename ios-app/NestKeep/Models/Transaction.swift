import Foundation

/// 交易类型（对应 Go TransactionType）
enum TransactionType: Int, Codable, Hashable {
    case modifyBalance = 1
    case income = 2
    case expense = 3
    case transfer = 4
}

/// 交易内嵌的账号摘要（对应 Go AccountInfoResponse 的常用字段）
struct TransactionAccountBrief: Codable, Hashable, Sendable {
    let id: String?
    let name: String?
    let currency: String?
}

/// 交易内嵌的分类摘要（对应 Go TransactionCategoryInfoResponse 的常用字段）
struct TransactionCategoryBrief: Codable, Hashable, Sendable {
    let id: String?
    let name: String?
}

/// 单条交易（对应 Go TransactionInfoResponse）。金额 sourceAmount/destinationAmount 为 Int64 分，time 为 Unix 秒
struct Transaction: Codable, Identifiable, Sendable {
    let id: String
    let type: Int
    let categoryId: String?
    let category: TransactionCategoryBrief?
    let time: Int64
    let utcOffset: Int?
    let sourceAccountId: String?
    let sourceAccount: TransactionAccountBrief?
    let destinationAccountId: String?
    let destinationAccount: TransactionAccountBrief?
    let sourceAmount: Int64
    let destinationAmount: Int64?
    let hideAmount: Bool?
    let tagIds: [String]?
    let comment: String?
    /// 所属分期计划 id（非分期交易为空）
    let installmentPlanId: String?
    /// 分期期次（0-based）
    let installmentIndex: Int?
    /// 分期总期数
    let installmentCount: Int?
    let editable: Bool?
    /// 地理位置（对应 Go TransactionGeoLocationResponse）
    let geoLocation: TransactionGeoLocation?

    var transactionType: TransactionType { TransactionType(rawValue: type) ?? .expense }
    var date: Date { Date(timeIntervalSince1970: TimeInterval(time)) }
    /// 分类名（无分类时回退）
    var categoryName: String? { category?.name }
    /// 分期展示文案（如「第3期/共12期」）；非分期交易返回 nil
    var installmentLabel: String? {
        guard installmentPlanId != nil, let count = installmentCount, count > 0 else { return nil }
        let index = installmentIndex ?? 0
        return "第\(index + 1)期/共\(count)期"
    }
    /// 币种（优先取源账户币种）
    var currency: String? { sourceAccount?.currency }
    /// 分 -> 元
    var decimalSourceAmount: Decimal { Decimal(sourceAmount) / 100 }
    var decimalDestinationAmount: Decimal? {
        guard let v = destinationAmount else { return nil }
        return Decimal(v) / 100
    }
}

/// 交易列表分页包装（对应 Go TransactionInfoPageWrapperResponse）
struct TransactionPage: Codable {
    let items: [Transaction]
    let nextTimeSequenceId: String?
    let totalCount: Int?
}

// MARK: - 删除 / 修改请求体

/// POST /transactions/delete.json 的请求体（后端 `Id` 为 `json:"id,string"`）
struct TransactionDeleteRequest: Codable {
    let id: String
}

/// POST /transactions/modify.json 的请求体。
/// 后端要求 `id` / `categoryId` / `sourceAccountId` / `destinationAccountId` 都是字符串，
/// `destinationAccountId` 允许 "0"（非转账），`tagIds` 是字符串数组。
struct TransactionModifyRequest: Codable {
    let id: String
    /// 目标交易类型（支出↔收入互改时由服务端据此更新类型；转账/余额调整不可改类型）
    let type: Int
    let categoryId: String
    let time: Int64
    let utcOffset: Int
    let sourceAccountId: String
    let destinationAccountId: String
    let sourceAmount: Int64
    let destinationAmount: Int64
    let hideAmount: Bool
    let tagIds: [String]
    let pictureIds: [String]
    let comment: String
    let geoLocation: TransactionGeoLocation?
}
