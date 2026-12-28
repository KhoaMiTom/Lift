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
        let body: [String: Any] = [
            "model": try validatedModel(model),
            "messages": [["role": "user", "content": "Reply with {\"ok\":true}."]],
            "response_format": ["type": "json_object"],
            "max_tokens": 20,
        ]
        let data = try await send(body)
        _ = try responseText(data)
    }

    static func analyze(image: String, mime: String, model: String) async throws -> String {
        guard ["image/jpeg", "image/png", "image/webp"].contains(mime),
              !image.isEmpty,
              image.utf8.count < 6_000_000,
              Data(base64Encoded: image) != nil else {
            throw Failure(errorDescription: "This image can’t be used.")
        }
        let content: [[String: Any]] = [
            ["type": "text", "text": prompt],
            ["type": "image_url", "image_url": ["url": "data:\(mime);base64,\(image)"]],
        ]
        let body: [String: Any] = [
            "model": try validatedModel(model),
            "messages": [["role": "user", "content": content]],
            "response_format": ["type": "json_schema", "json_schema": ["name": "meal_analysis", "strict": true, "schema": schema]],
            "temperature": 0.2,
            "max_tokens": 1200,
        ]
        let data = try await send(body)
        return try responseText(data)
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
                throw Failure(errorDescription: "Couldn’t reach OpenRouter (\(error.localizedDescription)). Check your connection and try again.")
            } catch {
                throw Failure(errorDescription: "Couldn’t reach OpenRouter (\(error.localizedDescription)). Try again.")
            }
            let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            if [500, 502, 503, 504].contains(status), attempt < 2 {
                try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
                continue
            }
            guard (200..<300).contains(status) else { throw Failure(errorDescription: explain(status, result.0)) }
            return result.0
        }
        throw Failure(errorDescription: "OpenRouter did not return a response. Try again.")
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
        throw Failure(errorDescription: "OpenRouter returned an empty analysis. Try again with another photo.")
    }

    private static func explain(_ status: Int, _ data: Data) -> String {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = ((root?["error"] as? [String: Any])?["message"] as? String) ?? ""
        switch status {
        case 401, 403:
            return message.isEmpty ? "OpenRouter rejected the API key or access to this model. Check AI settings." : String(message.prefix(180))
        case 402:
            return message.isEmpty ? "OpenRouter could not serve this free model right now. Try again later." : String(message.prefix(180))
        case 404:
            return "Model not found. Check the OpenRouter model ID in AI settings. " + String(message.prefix(140))
        case 429:
            return message.isEmpty ? "OpenRouter rate limit reached. Try again later." : String(message.prefix(180))
        case 500...599:
            return message.isEmpty
                ? "OpenRouter returned error \(status). The request was retried; try again shortly."
                : "OpenRouter error \(status): " + String(message.prefix(150))
        default:
            return message.isEmpty ? "OpenRouter returned an error (\(status))." : String(message.prefix(140))
        }
    }

    private static let prompt = """
    You are a nutrition assistant. Look at this photo of a meal and list every food or drink you can see.
    For each item estimate the portion in grams (or ml) and the nutrition of that portion.
    Use realistic values for the dish as it is usually prepared. Keep Vietnamese dish names in Vietnamese (for example Phở bò or Cơm tấm), and use English for everything else.
    If the photo has no food, return an empty items list.
    Set confidence to low, medium or high. Use note for one short sentence about what is hard to judge, such as sauces, hidden oil or the real portion size.
    """

    private static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "items": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "name": ["type": "string"],
                        "grams": ["type": "number"],
                        "kcal": ["type": "number"],
                        "protein_g": ["type": "number"],
                        "carbs_g": ["type": "number"],
                        "fat_g": ["type": "number"],
                    ],
                    "required": ["name", "grams", "kcal", "protein_g", "carbs_g", "fat_g"],
                    "additionalProperties": false,
                ],
            ],
            "confidence": ["type": "string", "enum": ["low", "medium", "high"]],
            "note": ["type": "string"],
        ],
        "required": ["items", "confidence", "note"],
        "additionalProperties": false,
    ]
}
