import Foundation

enum MatrixStore {
    static let kind = "RecordMyTimeMatrix"
    struct Task: Decodable, Identifiable {
        let id: Int64
        let title: String
    }

    struct Group: Decodable {
        let count: Int
        let tasks: [Task]
    }

    static func read(_ completion: @escaping ([Group]?) -> Void) {
        MatrixCache.request { data, _ in
            guard let data, let groups = try? JSONDecoder().decode([Group].self, from: data),
                  groups.count == 4 else { completion(nil); return }
            completion(groups)
        }
    }

    static func action(_ url: URL) -> String? {
        guard url.scheme == "recordmytime", url.host == "matrix" else { return nil }
        let parts = url.pathComponents
        if parts.count == 2 && ["add", "open"].contains(parts[1]) { return parts[1] }
        guard parts.count == 3, let n = Int64(parts[2]) else { return nil }
        if parts[1] == "quad" && (0...3).contains(n) { return "quad:\(n)" }
        if parts[1] == "task" && n > 0 { return "task:\(n)" }
        return nil
    }
}
