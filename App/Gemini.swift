import Foundation
import Security

/// Meal photo analysis with Google AI Studio (Gemini).
/// The key lives in the Keychain and never reaches the page. The photo goes from here straight to Google.
enum Gemini {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static let service = "Lift.Gemini"
    private static let account = "apiKey"
    private static let host = "https://generativelanguage.googleapis.com/v1beta"

    // MARK: Key

    private static var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func hasKey() -> Bool { key() != nil }

    /// An empty value removes the key.
    static func setKey(_ value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        SecItemDelete(keyQuery as CFDictionary)
        guard !trimmed.isEmpty else { return }
        var add = keyQuery
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else {
            throw Failure(errorDescription: "Couldn’t save the key to the Keychain.")
        }
    }

    private static func key() -> String? {
        var query = keyQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Requests

    /// Checks the key and the model name together with a tiny request.
    static func check(model: String) async throws {
        _ = try await send(URLRequest(url: try url(model, nil)))
    }

    static func analyze(image: String, mime: String, model: String) async throws -> String {
        guard ["image/jpeg", "image/png", "image/webp"].contains(mime), !image.isEmpty, image.utf8.count < 6_000_000 else {
            throw Failure(errorDescription: "This image can’t be used.")
        }
        var request = URLRequest(url: try url(model, "generateContent"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body(image: image, mime: mime))
        let data = try await send(request)
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let candidate = (root?["candidates"] as? [[String: Any]])?.first
        let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
        guard let text = parts?.compactMap({ $0["text"] as? String }).first else {
            let reason = (root?["promptFeedback"] as? [String: Any])?["blockReason"] as? String
            let finish = candidate?["finishReason"] as? String
            let detail = reason ?? finish
            throw Failure(errorDescription: detail.map { "Google returned no nutrition result (\($0)). Try another photo." }
                ?? "Google returned an empty analysis. Try another photo.")
        }
        return text
    }

    private static func url(_ model: String, _ action: String?) throws -> URL {
        let valid = !model.isEmpty && model.count <= 80 && model.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }
        guard valid, let url = URL(string: "\(host)/models/\(model)" + (action.map { ":\($0)" } ?? "")) else {
            throw Failure(errorDescription: "The model name is not valid.")
        }
        return url
    }

    private static func send(_ original: URLRequest) async throws -> Data {
        guard let apiKey = key() else { throw Failure(errorDescription: "Add your Google AI Studio key in Settings first.") }
        var request = original
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = 60
        for attempt in 0...2 {
            let result: (Data, URLResponse)
            do {
                result = try await URLSession.shared.data(for: request)
            } catch let error as URLError {
                throw Failure(errorDescription: "Couldn’t reach Google (\(error.localizedDescription)). Check your connection and try again.")
            } catch {
                throw Failure(errorDescription: "Couldn’t reach Google (\(error.localizedDescription)). Try again.")
            }
            let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            if [500, 502, 503, 504].contains(status), attempt < 2 {
                try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
                continue
            }
            guard (200..<300).contains(status) else { throw Failure(errorDescription: explain(status, result.0)) }
            return result.0
        }
        throw Failure(errorDescription: "Google did not return a response. Try again.")
    }

    private static func explain(_ status: Int, _ data: Data) -> String {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = ((root?["error"] as? [String: Any])?["message"] as? String) ?? ""
        switch status {
        case 400 where message.localizedCaseInsensitiveContains("api key"):
            return "Google rejected the key. Check it in AI settings."
        case 401, 403:
            return message.isEmpty ? "Google refused the API key or this model. Check AI settings and API access." : String(message.prefix(180))
        case 404:
            return "Model not found. Update the model name in AI settings. " + String(message.prefix(140))
        case 429:
            return message.isEmpty ? "Google rate limit reached. Check the API quota, then try again." : String(message.prefix(180))
        case 500...599:
            return message.isEmpty
                ? "Google’s service returned error \(status). The request was retried; try again shortly."
                : "Google service error \(status): " + String(message.prefix(150))
        default:
            return message.isEmpty ? "Google returned an error (\(status))." : String(message.prefix(140))
        }
    }

    // MARK: Prompt and answer format

    private static let prompt = """
    You are a nutrition assistant. Look at this photo of a meal and list every food or drink you can see.
    For each item estimate the portion in grams (or ml) and the nutrition of that portion.
    Use realistic values for the dish as it is usually prepared. Keep Vietnamese dish names in Vietnamese (for example Phở bò or Cơm tấm), and use English for everything else.
    If the photo has no food, return an empty items list.
    Set confidence to low, medium or high. Use note for one short sentence about what is hard to judge, such as sauces, hidden oil or the real portion size.
    """

    private static func body(image: String, mime: String) -> [String: Any] {
        let number: [String: Any] = ["type": "NUMBER"]
        let item: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "name": ["type": "STRING"] as [String: Any],
                "grams": number,
                "kcal": number,
                "protein_g": number,
                "carbs_g": number,
                "fat_g": number,
            ] as [String: Any],
            "required": ["name", "kcal"],
        ]
        let confidence: [String: Any] = ["type": "STRING", "enum": ["low", "medium", "high"]]
        let schema: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "items": ["type": "ARRAY", "items": item] as [String: Any],
                "confidence": confidence,
                "note": ["type": "STRING"] as [String: Any],
            ] as [String: Any],
            "required": ["items"],
        ]
        let parts: [[String: Any]] = [
            ["text": prompt],
            ["inline_data": ["mime_type": mime, "data": image]],
        ]
        return [
            "contents": [["parts": parts]],
            "generationConfig": ["responseMimeType": "application/json", "responseSchema": schema, "temperature": 0.2] as [String: Any],
        ]
    }
}
