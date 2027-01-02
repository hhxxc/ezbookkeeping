import Foundation

enum HTTPMethod: String {
    case GET, POST, PUT, DELETE
}

/// 后端统一响应信封：{ success, result, errorCode, errorMessage, path }
struct APIEnvelope<T: Decodable>: Decodable {
    let success: Bool
    let result: T?
    let errorCode: Int?
    let errorMessage: String?
    let path: String?
}

/// 让任意 Encodable 可作为请求体
struct AnyEncodable: Encodable {
    private let encodeFunc: (Encoder) throws -> Void
    init(_ wrapped: Encodable) { self.encodeFunc = wrapped.encode }
    func encode(to encoder: Encoder) throws { try encodeFunc(encoder) }
}

/// 统一网络层：自动注入 JWT、时区头，解析统一信封
struct APIClient {
    static let shared = APIClient()
    /// 专用会话（不用 .shared 默认配置）：请求 20s 超时，防止中转隧道抖动时页面永远转圈
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 60
        return URLSession(configuration: cfg)
    }()

    private var baseURL: URL { AppSettings.shared.serverURL }

    /// HTTP 状态码守卫：非 2xx 时优先解析响应信封保留业务错误码（2FA 登录流依赖），
    /// 解不出信封（隧道/反代的 HTML 错误页、纯文本 500 等）则抛 http(status)。
    /// token 失效类 401（202001~202003）广播会话过期，由 AuthManager 统一登出。
    private func handleHTTPStatus(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard !(200..<300).contains(http.statusCode) else { return }

        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let errorCode = (root?["errorCode"] as? NSNumber)?.intValue

        if http.statusCode == 401 {
            switch errorCode {
            case 202001, 202002, 202003: // unauthorized access / invalid token / expired token
                NotificationCenter.default.post(name: .sessionExpired, object: nil)
                throw APIError.http(status: 401)
            case .some(let code): // 其他 401（如 2FA 验证失败），保留业务错误码交给调用方
                throw APIError.server(
                    code: code,
                    message: root?["errorMessage"] as? String ?? "请求失败"
                )
            case nil:
                throw APIError.http(status: 401)
            }
        }
        throw APIError.http(status: http.statusCode)
    }

    func request<T: Decodable>(
        _ path: String,
        method: HTTPMethod = .GET,
        query: [URLQueryItem] = [],
        body: Encodable? = nil,
        overrideToken: String? = nil
    ) async throws -> T {
        guard var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw APIError.invalidURL
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw APIError.invalidURL }

        var req = URLRequest(url: url)
        req.httpMethod = method.rawValue
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let token = overrideToken ?? AuthManager.shared.token
        if let token = token {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        // 每个请求都带客户端时区（后端绝大多数接口依赖它解释交易时间/统计区间）
        let tz = TimeZone.current
        req.setValue("\(tz.secondsFromGMT() / 60)", forHTTPHeaderField: "X-Timezone-Offset")
        req.setValue(tz.identifier, forHTTPHeaderField: "X-Timezone-Name")

        if let body = body {
            req.httpBody = try JSONEncoder().encode(AnyEncodable(body))
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: req)
        // 任意 API 响应头都可能携带局域网直连地址：自动发现后在家自动切局域网
        if let http = response as? HTTPURLResponse,
           let lan = http.value(forHTTPHeaderField: "X-Ezbookkeeping-Lan-Url"), !lan.isEmpty {
            AppSettings.shared.setDiscoveredLanServerURL(lan)
        }
        try handleHTTPStatus(response, data: data)

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .useDefaultKeys

        guard let envelope = try? decoder.decode(APIEnvelope<T>.self, from: data) else {
            throw APIError.invalidResponse
        }
        if envelope.success, let result = envelope.result {
            return result
        }
        throw APIError.server(
            code: envelope.errorCode ?? -1,
            message: envelope.errorMessage ?? "请求失败"
        )
    }

    /// 请求并返回原始 `result`（可能是数组、false、字符串等），用于 result 类型不固定的接口
    /// （如 `users/settings/cloud/get.json` 可能返回 `false` 或数组）。
    func requestRaw(
        _ path: String,
        method: HTTPMethod = .GET,
        query: [URLQueryItem] = [],
        body: Encodable? = nil
    ) async throws -> Any? {
        guard var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw APIError.invalidURL
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw APIError.invalidURL }

        var req = URLRequest(url: url)
        req.httpMethod = method.rawValue
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = AuthManager.shared.token {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let tz = TimeZone.current
        req.setValue("\(tz.secondsFromGMT() / 60)", forHTTPHeaderField: "X-Timezone-Offset")
        req.setValue(tz.identifier, forHTTPHeaderField: "X-Timezone-Name")

        if let body = body {
            req.httpBody = try JSONEncoder().encode(AnyEncodable(body))
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: req)
        // 任意 API 响应头都可能携带局域网直连地址：自动发现后在家自动切局域网
        if let http = response as? HTTPURLResponse,
           let lan = http.value(forHTTPHeaderField: "X-Ezbookkeeping-Lan-Url"), !lan.isEmpty {
            AppSettings.shared.setDiscoveredLanServerURL(lan)
        }
        try handleHTTPStatus(response, data: data)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIError.invalidResponse
        }
        let success = root["success"] as? Bool ?? false
        if !success {
            throw APIError.server(
                code: root["errorCode"] as? Int ?? -1,
                message: root["errorMessage"] as? String ?? "请求失败"
            )
        }
        // result 可能是 false / null
        return root["result"] ?? false
    }
}

// MARK: - 分类列表（后端返回按类型分组的字典，见 TransactionCategoryList）

extension APIClient {
    /// 拉取分类列表并统一拍平成数组。
    /// 后端 `/api/v1/transaction/categories/list.json` 的 result 是
    /// `{"1":[...],"2":[...]}` 形状的字典（带可选 `type` 过滤参数），
    /// 不能按 `[TransactionCategory]` 直接解码。
    func requestCategoryList(query: [URLQueryItem] = []) async throws -> [TransactionCategory] {
        let resp: TransactionCategoryList = try await request(
            "/api/v1/transaction/categories/list.json", query: query
        )
        return resp.categories
    }
}
