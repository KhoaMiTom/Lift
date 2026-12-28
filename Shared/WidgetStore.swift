import Foundation

struct WidgetSnapshot: Codable {
    struct Item: Codable {
        var name: String
        var done: Bool
    }

    struct Session: Codable {
        var name: String
        var items: [String]
    }

    struct Last: Codable {
        var date: String
        var session: String
    }

    var date: String
    var checked: [String]
    var session: String
    var items: [Item]
    var sessions: [Session]?
    var last: Last?

    struct Day {
        var checkedIn: Bool
        var session: String
        var items: [Item]
        var done: Int { items.filter(\.done).count }
        var progress: Double { checkedIn ? 1 : items.isEmpty ? 0 : Double(done) / Double(items.count) }
    }

    func day(_ key: String) -> Day {
        let checkedIn = checked.contains(key)
        if key <= date { return Day(checkedIn: checkedIn, session: session, items: items) }
        let order = sessions ?? []
        guard !order.isEmpty else { return Day(checkedIn: false, session: "", items: []) }
        let after = (order.firstIndex { $0.name == last?.session } ?? -1) + 1
        let next = order[after % order.count]
        return Day(checkedIn: false, session: next.name, items: next.items.map { Item(name: $0, done: false) })
    }

    static let sample = WidgetSnapshot(
        date: "", checked: [], session: "Push",
        items: [
            Item(name: "Bench Press", done: true),
            Item(name: "Overhead Press", done: true),
            Item(name: "Incline Dumbbell Press", done: false),
            Item(name: "Triceps Pushdown", done: false),
        ],
        sessions: nil, last: nil
    )
}

enum WidgetStore {
    static let baseGroup = "group.Lift.Lift"
    private static let fileName = "widget.json"

    private static func profileGroups(_ bundle: Bundle) -> [String] {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)),
              start.lowerBound < end.upperBound else { return [] }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else { return [] }
        return groups
    }

    static var groupIDs: [String] {
        var ids: [String] = []
        func collect(_ bundle: Bundle) {
            ids += profileGroups(bundle)
            if let list = bundle.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
                ids += list
            }
        }
        collect(Bundle.main)
        if Bundle.main.bundleURL.pathExtension == "appex" {
            let host = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            if let hostBundle = Bundle(url: host) {
                collect(hostBundle)
            }
        }
        ids.append(baseGroup)
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    static func containerURL() -> URL? {
        for id in groupIDs {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
                return url
            }
        }
        return nil
    }

    static func write(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              (try? JSONDecoder().decode(WidgetSnapshot.self, from: data)) != nil else {
            return "The widget data was not valid."
        }
        guard let dir = containerURL() else {
            return "No App Group is available in this install. Tried: " + groupIDs.joined(separator: ", ")
        }
        do {
            try data.write(to: dir.appendingPathComponent(fileName), options: .atomic)
            return "ok"
        } catch {
            return "Could not write the widget data: " + error.localizedDescription
        }
    }

    static func status() -> String {
        guard let dir = containerURL() else {
            return "No App Group. Tried: " + groupIDs.joined(separator: ", ")
        }
        let file = dir.appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: file.path)
            ? "Data found but it could not be read."
            : "App Group works. Waiting for data from the app."
    }

    static func read() -> WidgetSnapshot? {
        guard let dir = containerURL(),
              let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
}
