import Foundation
import Security

enum OpenRouter {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static let service = "Lift.OpenRouter"
    private static let legacyService = "Lift.Gemini"
    private static let account = "apiKey"
    private static let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    private static let freeRouter = "openrouter/free"

    private static var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func hasKey() -> Bool { key() != nil }

    static func setKey(_ value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let legacyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyService,
            kSecAttrAccount as String: account,
        ]
        guard !trimmed.isEmpty else {
            SecItemDelete(keyQuery as CFDictionary)
            SecItemDelete(legacyQuery as CFDictionary)
            return
        }
        let attributes = [kSecValueData as String: Data(trimmed.utf8)] as CFDictionary
        let updateStatus = SecItemUpdate(keyQuery as CFDictionary, attributes)
        if updateStatus == errSecItemNotFound {
            var add = keyQuery
            add[kSecValueData as String] = Data(trimmed.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else {
                throw Failure(errorDescription: "Couldn’t save the key to the Keychain.")
            }
        } else if updateStatus != errSecSuccess {
            throw Failure(errorDescription: "Couldn’t update the key in the Keychain.")
        }
        SecItemDelete(legacyQuery as CFDictionary)
    }

    private static func key() -> String? {
        var query = keyQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func check(model: String) async throws {
        var body = routingOptions(for: try validatedModel(model))
        body["messages"] = [["role": "user", "content": "Reply with {\"ok\":true}."]]
        body["response_format"] = ["type": "json_object"]
        body["max_tokens"] = 20
        let data = try await send(body)
        _ = try responseText(data)
    }

    static func analyze(image: String, mime: String, model: String, note: String) async throws -> String {
        guard ["image/jpeg", "image/png", "image/webp"].contains(mime),
              !image.isEmpty,
              image.utf8.count < 6_000_000,
              Data(base64Encoded: image) != nil else {
            throw Failure(errorDescription: "This image can’t be used.")
        }
        let context = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let userPrompt = context.isEmpty ? prompt : prompt + "\n\nGợi ý từ người dùng (hãy đối chiếu với ảnh, không coi là chắc chắn nếu ảnh không xác nhận): " + String(context.prefix(500))
        let content: [[String: Any]] = [
            ["type": "text", "text": userPrompt],
            ["type": "image_url", "image_url": ["url": "data:\(mime);base64,\(image)"]],
        ]
        return try await analyze(content: content, model: model)
    }

    static func analyzeText(_ description: String, model: String, note: String) async throws -> String {
        let mealDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mealDescription.isEmpty, mealDescription.count <= 1000 else {
            throw Failure(errorDescription: "Describe a meal in 1–1,000 characters.")
        }
        let context = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let textAnalysisPrompt = prompt
            .replacingOccurrences(
                of: "Bạn là trợ lý dinh dưỡng. Phân tích kỹ ảnh và chỉ liệt kê món ăn, đồ uống thực sự nhìn thấy.",
                with: "Bạn là trợ lý dinh dưỡng. Ước tính dinh dưỡng cho những món ăn, đồ uống được mô tả."
            )
            .replacingOccurrences(
                of: "Nếu ảnh không có thức ăn, trả về items rỗng.",
                with: "Nếu mô tả không có thức ăn hoặc đồ uống, trả về items rỗng."
            )
        let userPrompt = """
        \(textAnalysisPrompt)

        Phân tích dựa trên mô tả bằng văn bản dưới đây, không giả vờ rằng bạn đã xem ảnh. Ước lượng khẩu phần thông thường cho món được mô tả. Nếu thiếu khẩu phần hoặc nguyên liệu, hãy nêu sự không chắc chắn trong note và hạ confidence.
        Mô tả bữa ăn: \(String(mealDescription.prefix(1000)))
        \(context.isEmpty ? "" : "Thông tin thêm từ người dùng: \(String(context.prefix(500)))")
        """
        return try await analyze(content: userPrompt, model: model)
    }

    private static func analyze(content: Any, model: String) async throws -> String {
        var body = routingOptions(for: try validatedModel(model))
        body["messages"] = [["role": "user", "content": content]]
        body["response_format"] = ["type": "json_object"]
        body["temperature"] = 0.2
        body["max_tokens"] = 1200
        let data = try await send(body, requireMealJSON: true)
        return try responseText(data)
    }

    private static func routingOptions(for model: String) -> [String: Any] {
        ["model": model]
    }

    private static func validatedModel(_ model: String) throws -> String {
        if model == freeRouter { return model }
        let base = model.hasSuffix(":free") ? String(model.dropLast(":free".count)) : ""
        let parts = base.split(separator: "/", omittingEmptySubsequences: false)
        let valid = model.count <= 120
            && parts.count == 2
            && model.hasSuffix(":free")
            && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) } }
        guard valid else {
            throw Failure(errorDescription: "Use a valid OpenRouter model ID ending in :free.")
        }
        return model
    }

    private static func send(_ body: [String: Any], requireMealJSON: Bool = false) async throws -> Data {
        guard let apiKey = key() else { throw Failure(errorDescription: "Add your OpenRouter API key in Settings first.") }
        guard let primary = body["model"] as? String else {
            throw Failure(errorDescription: "No OpenRouter model was selected.")
        }
        let configured = [primary]
            + ((body["models"] as? [String]) ?? [])
            + (primary == freeRouter ? [] : [freeRouter])
        var candidates: [String] = []
        for model in configured where !candidates.contains(model) {
            candidates.append(model)
        }
        var failures: [String] = []
        for model in candidates {
            let attempts = model == freeRouter ? 3 : 1
            for attempt in 0..<attempts {
                var routedBody = body
                routedBody["model"] = model
                routedBody.removeValue(forKey: "models")
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                request.httpBody = try JSONSerialization.data(withJSONObject: routedBody)
                request.timeoutInterval = 60
                let result: (Data, URLResponse)
                do {
                    result = try await URLSession.shared.data(for: request)
                } catch let error as URLError {
                    if [URLError.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(error.code) {
                        failures.append("\(model): \(error.localizedDescription)")
                        if attempt + 1 < attempts {
                            try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 700_000_000)
                            continue
                        }
                        break
                    }
                    throw Failure(errorDescription: "Couldn’t reach OpenRouter (\(error.localizedDescription)). Check your connection and try again.")
                } catch {
                    throw Failure(errorDescription: "The AI request failed due to a network error (\(error.localizedDescription)). Try again.")
                }
                let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(status) {
                    do {
                        _ = try responseText(result.0)
                        if requireMealJSON && !hasMealJSON(result.0) {
                            throw Failure(errorDescription: "The model returned an invalid meal response.")
                        }
                        return result.0
                    } catch {
                        failures.append("\(model): \(error.localizedDescription)")
                        if attempt + 1 < attempts {
                            try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 700_000_000)
                            continue
                        }
                        break
                    }
                }
                if [408, 429, 500, 502, 503, 504, 524, 529].contains(status) {
                    failures.append("\(model): \(explain(status, result.0))")
                    if attempt + 1 < attempts {
                        try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 700_000_000)
                        continue
                    }
                    break
                }
                throw Failure(errorDescription: explain(status, result.0))
            }
        }
        let details = failures.joined(separator: " | ")
        throw Failure(errorDescription: "All free AI providers failed. Your meal details are safe; retry shortly. " + String(details.prefix(240)))
    }

    private static func hasMealJSON(_ data: Data) -> Bool {
        guard let text = try? responseText(data),
              let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start <= end else { return false }
        let json = Data(text[start...end].utf8)
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return false }
        return object["items"] is [Any]
    }

    private static func responseText(_ data: Data) throws -> String {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let choice = (root?["choices"] as? [[String: Any]])?.first
        let message = choice?["message"] as? [String: Any]
        if let text = message?["content"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let parts = message?["content"] as? [[String: Any]] {
            let text = parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        throw Failure(errorDescription: "The AI returned no analysis. Try again or use a clearer photo.")
    }

    private static func explain(_ status: Int, _ data: Data) -> String {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = ((root?["error"] as? [String: Any])?["message"] as? String) ?? ""
        switch status {
        case 401, 403:
            return message.isEmpty ? "OpenRouter rejected the API key or access to this model. Check AI settings." : "OpenRouter rejected the request: " + String(message.prefix(150))
        case 402:
            return message.isEmpty ? "The free model could not handle the request. Try again later." : "The model could not handle the request: " + String(message.prefix(150))
        case 404:
            return "Model not found. Check the model ID in AI settings. " + String(message.prefix(110))
        case 429:
            return message.isEmpty ? "The free model is busy or rate-limited. Wait a moment and try again." : "The model is busy: " + String(message.prefix(140))
        case 502, 503, 524, 529:
            return message.isEmpty
                ? "The free AI providers are busy or not responding. Your meal details are safe; retry shortly."
                : "The AI provider is busy: " + String(message.prefix(140))
        case 500...599:
            return message.isEmpty
                ? "OpenRouter returned error \(status) after retries. Wait a moment and try again."
                : "OpenRouter error \(status): " + String(message.prefix(140))
        default:
            return message.isEmpty ? "OpenRouter returned an error (\(status))." : "Request rejected: " + String(message.prefix(130))
        }
    }

    private static let prompt = """
    Bạn là trợ lý dinh dưỡng. Phân tích kỹ ảnh và chỉ liệt kê món ăn, đồ uống thực sự nhìn thấy.
    Toàn bộ nội dung trả lời phải bằng tiếng Việt, đặc biệt tên món trong items[].name và lời giải thích trong note. Ví dụ tên "grilled pork rice" phải trả là "cơm sườn nướng". Nếu món có tên nước ngoài, dùng tên gọi tiếng Việt phổ biến hoặc mô tả bằng tiếng Việt. Không viết phần giải thích bằng tiếng Anh.
    Chỉ giữ nguyên các khóa JSON tiếng Anh bên dưới; không dịch tên khóa.
    Ước lượng riêng từng món: khẩu phần ăn được (gram hoặc ml), calo, protein, carbohydrate và chất béo. Dựa trên lượng thức ăn nhìn thấy và thành phần phổ biến của món Việt; không tự bịa nguyên liệu hoặc thể hiện số ước tính như số đo chính xác.
    Nếu không chắc món hoặc khẩu phần, chọn khoảng ước lượng hợp lý và giảm confidence. Nêu rõ các yếu tố khó nhìn như dầu, nước sốt, phần ăn bị che khuất trong note.
    Chỉ trả về một JSON object có các khóa "items", "confidence", "note".
    Mỗi phần tử items có "name", "grams", "kcal", "protein_g", "carbs_g", "fat_g"; giá trị dinh dưỡng phải là số, không phải chuỗi.
    confidence là "low", "medium" hoặc "high". note là một câu tiếng Việt ngắn nêu điều chưa chắc chắn.
    Nếu ảnh không có thức ăn, trả về items rỗng.
    """
}
