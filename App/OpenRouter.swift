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
    private static let freeVisionModels = [
        "nvidia/nemotron-3.5-super-vl:free",
        "google/gemma-4-26b-a4b-it:free",
        "particle-ai/particle-1:free",
    ]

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
        var body = routingOptions(for: try validatedModel(model))
        body["messages"] = [["role": "user", "content": content]]
        body["response_format"] = ["type": "json_object"]
        body["temperature"] = 0.2
        body["max_tokens"] = 1200
        let data = try await send(body)
        return try responseText(data)
    }

    private static func routingOptions(for model: String) -> [String: Any] {
        let fallbacks = freeVisionModels.filter { $0 != model }
        var options: [String: Any] = [
            "model": model,
            "provider": ["require_parameters": true],
        ]
        if !fallbacks.isEmpty {
            options["models"] = fallbacks
        }
        return options
    }

    private static func validatedModel(_ model: String) throws -> String {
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

    private static func send(_ body: [String: Any]) async throws -> Data {
        guard let apiKey = key() else { throw Failure(errorDescription: "Add your OpenRouter API key in Settings first.") }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 60
        for attempt in 0...2 {
            let result: (Data, URLResponse)
            do {
                result = try await URLSession.shared.data(for: request)
            } catch let error as URLError {
                if [URLError.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(error.code), attempt < 2 {
                    try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
                    continue
                }
                throw Failure(errorDescription: "Không kết nối được tới OpenRouter (\(error.localizedDescription)). Kiểm tra mạng rồi thử lại.")
            } catch {
                throw Failure(errorDescription: "Yêu cầu AI gặp lỗi mạng (\(error.localizedDescription)). Vui lòng thử lại.")
            }
            let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            if [500, 502, 503, 504, 524, 529].contains(status), attempt < 2 {
                try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
                continue
            }
            guard (200..<300).contains(status) else { throw Failure(errorDescription: explain(status, result.0)) }
            return result.0
        }
        throw Failure(errorDescription: "OpenRouter không phản hồi sau các lần thử lại. Hãy đợi một chút rồi thử lại.")
    }

    private static func responseText(_ data: Data) throws -> String {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let choice = (root?["choices"] as? [[String: Any]])?.first
        let message = choice?["message"] as? [String: Any]
        if let text = message?["content"] as? String, !text.isEmpty {
            return text
        }
        if let parts = message?["content"] as? [[String: Any]] {
            let text = parts.compactMap { $0["text"] as? String }.joined()
            if !text.isEmpty { return text }
        }
        throw Failure(errorDescription: "AI không trả nội dung phân tích. Hãy thử lại hoặc chụp ảnh rõ hơn.")
    }

    private static func explain(_ status: Int, _ data: Data) -> String {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = ((root?["error"] as? [String: Any])?["message"] as? String) ?? ""
        switch status {
        case 401, 403:
            return message.isEmpty ? "OpenRouter từ chối API key hoặc quyền dùng model này. Hãy kiểm tra cài đặt AI." : "OpenRouter từ chối yêu cầu: " + String(message.prefix(150))
        case 402:
            return message.isEmpty ? "Model miễn phí hiện không xử lý được yêu cầu. Hãy thử lại sau." : "Model hiện không xử lý được yêu cầu: " + String(message.prefix(150))
        case 404:
            return "Không tìm thấy model. Kiểm tra model ID trong cài đặt AI. " + String(message.prefix(110))
        case 429:
            return message.isEmpty ? "Model miễn phí đang quá tải hoặc bị giới hạn lượt gọi. Hãy đợi một chút rồi thử lại." : "Model đang bận: " + String(message.prefix(140))
        case 502, 503, 524, 529:
            return message.isEmpty
                ? "Các model miễn phí đang bận hoặc chưa phản hồi. Ảnh và dữ liệu của bạn vẫn còn; hãy nhấn Thử lại sau."
                : "Nhà cung cấp AI đang bận: " + String(message.prefix(140))
        case 500...599:
            return message.isEmpty
                ? "OpenRouter trả lỗi \(status) sau khi thử lại. Hãy chờ một chút rồi thử lại."
                : "OpenRouter lỗi \(status): " + String(message.prefix(140))
        default:
            return message.isEmpty ? "OpenRouter trả lỗi (\(status))." : "Yêu cầu bị từ chối: " + String(message.prefix(130))
        }
    }

    private static let prompt = """
    Bạn là trợ lý dinh dưỡng. Phân tích kỹ ảnh và chỉ liệt kê món ăn, đồ uống thực sự nhìn thấy.
    Trả lời toàn bộ nội dung bằng tiếng Việt, gồm tên món và ghi chú; giữ nguyên các khóa JSON tiếng Anh bên dưới.
    Ước lượng riêng từng món: khẩu phần ăn được (gram hoặc ml), calo, protein, carbohydrate và chất béo. Dựa trên lượng thức ăn nhìn thấy và thành phần phổ biến của món Việt; không tự bịa nguyên liệu hoặc thể hiện số ước tính như số đo chính xác.
    Nếu không chắc món hoặc khẩu phần, chọn khoảng ước lượng hợp lý và giảm confidence. Nêu rõ các yếu tố khó nhìn như dầu, nước sốt, phần ăn bị che khuất trong note.
    Chỉ trả về một JSON object có các khóa "items", "confidence", "note".
    Mỗi phần tử items có "name", "grams", "kcal", "protein_g", "carbs_g", "fat_g"; giá trị dinh dưỡng phải là số, không phải chuỗi.
    confidence là "low", "medium" hoặc "high". note là một câu tiếng Việt ngắn nêu điều chưa chắc chắn.
    Nếu ảnh không có thức ăn, trả về items rỗng.
    """
}
