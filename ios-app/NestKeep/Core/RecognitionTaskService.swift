import Foundation

/// 异步识图任务（后端 recognition_tasks 接口）
struct RecognitionTask: Codable, Identifiable, Equatable {
    let taskId: String
    let status: Int
    let progress: Int
    let progressText: String?
    let source: String?
    let createdAt: Int64
    let startedAt: Int64?
    let completedAt: Int64?
    let transactionCount: Int?
    let transactions: [ReceiptRecognizer.Recognized]?
    let imported: Bool?
    let importedCount: Int?
    /// 人工审阅批注（识别有问题时记录的问题描述）
    var reviewNote: String?
    /// 是否已批注
    var reviewed: Bool?
    /// 是否已被用户撤销自动入账（撤销后不再自动入账，需手动确认）
    var importUndone: Bool?
    let errorMessage: String?

    var id: String { taskId }

    var isPending: Bool { status == 0 }
    var isProcessing: Bool { status == 1 }
    var isCompleted: Bool { status == 2 }
    var isFailed: Bool { status == 3 }
    var isActive: Bool { status == 0 || status == 1 }

    static func == (lhs: RecognitionTask, rhs: RecognitionTask) -> Bool {
        lhs.taskId == rhs.taskId && lhs.status == rhs.status && lhs.progress == rhs.progress
            && lhs.updatedStamp == rhs.updatedStamp
    }

    /// 列表刷新时判断是否变化（transactions 不参与 Equatable 简写，用完成时间戳代替）
    private var updatedStamp: String {
        "\(status)-\(progress)-\(completedAt ?? 0)-\(transactionCount ?? 0)-\(importedCount ?? 0)-\(reviewed ?? false)-\(importUndone ?? false)-\(reviewNote ?? "")-\(errorMessage ?? "")"
    }
}

/// 识图任务接口封装：上传建任务 / 列表 / 删除
enum RecognitionTaskService {
    /// 识图任务原图地址（查询参数 token 鉴权，供 CachedAsyncImage 直接加载）
    static func imageURL(taskId: String) -> URL? {
        guard let token = AuthManager.shared.token,
              var comp = URLComponents(
                url: AppSettings.shared.serverURL.appendingPathComponent("/api/v1/llm/transactions/recognition_tasks/image/\(taskId)"),
                resolvingAgainstBaseURL: false
              ) else {
            return nil
        }
        comp.queryItems = [URLQueryItem(name: "token", value: token)]
        return comp.url
    }

    /// 上传图片创建任务（multipart 字段固定为 image，可多张）
    static func create(images: [Data], source: String) async throws -> [RecognitionTask] {
        let boundary = "----NestKeepTaskBoundary\(UUID().uuidString)"
        let url = AppSettings.shared.serverURL.appendingPathComponent("/api/v1/llm/transactions/recognition_tasks.json")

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

        // source 字段
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"source\"\r\n\r\n".data(using: .utf8)!)
        body.append(source.data(using: .utf8)!)
        body.append("\r\n".data(using: .utf8)!)

        for (index, imageData) in images.enumerated() {
            let fileName = "receipt_\(index).jpg"
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"image\"; filename=\"\(fileName)\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
            body.append(imageData)
            body.append("\r\n".data(using: .utf8)!)
        }

        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: req)

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if let envelope = try? JSONDecoder().decode(APIEnvelope<[RecognitionTask]>.self, from: data),
               let message = envelope.errorMessage {
                throw APIError.server(code: envelope.errorCode ?? -1, message: message)
            }
            throw APIError.http(status: http.statusCode)
        }

        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(APIEnvelope<[RecognitionTask]>.self, from: data) {
            if envelope.success, let tasks = envelope.result {
                return tasks
            }
            throw APIError.server(code: envelope.errorCode ?? -1,
                                  message: envelope.errorMessage ?? "创建识图任务失败")
        }

        throw APIError.invalidResponse
    }

    static func list(limit: Int = 50) async throws -> [RecognitionTask] {
        try await APIClient.shared.request("/api/v1/llm/transactions/recognition_tasks/list.json",
                                           method: .GET,
                                           query: [URLQueryItem(name: "limit", value: "\(limit)")])
    }

    static func delete(taskId: String) async throws -> Bool {
        struct DeleteReq: Encodable { let taskId: String }
        return try await APIClient.shared.request("/api/v1/llm/transactions/recognition_tasks/delete.json",
                                                  method: .POST,
                                                  body: DeleteReq(taskId: taskId))
    }

    /// 撤销该任务自动入账创建的交易（删除交易并重置任务入账状态），返回更新后的任务
    static func undoImport(taskId: String) async throws -> RecognitionTask {
        struct UndoReq: Encodable {
            let taskId: String
        }
        return try await APIClient.shared.request("/api/v1/llm/transactions/recognition_tasks/undo_import.json",
                                                  method: .POST,
                                                  body: UndoReq(taskId: taskId))
    }

    /// 保存人工审阅批注（空文本即清除批注），返回更新后的任务
    static func review(taskId: String, reviewNote: String) async throws -> RecognitionTask {
        struct ReviewReq: Encodable {
            let taskId: String
            let reviewNote: String
        }
        return try await APIClient.shared.request("/api/v1/llm/transactions/recognition_tasks/review.json",
                                                  method: .POST,
                                                  body: ReviewReq(taskId: taskId, reviewNote: reviewNote))
    }

    /// 入账后回写人工确认的最终识别结果与实际创建的交易 ID（作为训练标签）
    static func markImported(taskId: String,
                             transactions: [ReceiptRecognizer.Recognized],
                             transactionIds: [String]) async throws -> Bool {
        struct MarkReq: Encodable {
            let taskId: String
            let transactions: [ReceiptRecognizer.Recognized]
            let transactionIds: [String]
        }
        return try await APIClient.shared.request("/api/v1/llm/transactions/recognition_tasks/mark_imported.json",
                                                  method: .POST,
                                                  body: MarkReq(taskId: taskId,
                                                                transactions: transactions,
                                                                transactionIds: transactionIds))
    }
}
