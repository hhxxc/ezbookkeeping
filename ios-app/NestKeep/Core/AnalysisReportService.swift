import Foundation

/// AI 年度分析报告（后端每日闲时用本地模型生成并缓存）
struct AnalysisReport: Codable, Equatable, Sendable {
    let reportId: String?
    let year: Int
    let reportDate: String?
    let summary: String
    let highlights: [String]
    let tips: [String]
    let model: String?
    let generatedAt: Int64?
}

private struct AnalysisReportEnvelope: Codable {
    let report: AnalysisReport?
}

enum AnalysisReportService {
    /// 获取指定年份最新的每日 AI 解读（未生成时返回 nil）
    static func latest(year: Int) async throws -> AnalysisReport? {
        let resp: AnalysisReportEnvelope = try await APIClient.shared.request(
            "/api/v1/llm/analysis/latest.json",
            method: .GET,
            query: [URLQueryItem(name: "year", value: "\(year)")]
        )
        return resp.report
    }
}
