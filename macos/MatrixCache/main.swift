import Foundation

// The service owns only a replaceable task summary, not the planner database.
final class CacheService: NSObject, NSXPCListenerDelegate, MatrixCacheProtocol {
    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(MatrixCache.name).appendingPathComponent("matrix.json")

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: MatrixCacheProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func load(_ reply: @escaping (Data?) -> Void) {
        reply(try? Data(contentsOf: file))
    }

    func save(_ data: Data, reply: @escaping (Bool, Bool) -> Void) {
        do {
            if (try? Data(contentsOf: file)) == data { reply(true, false); return }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            reply(true, true)
        } catch {
            NSLog("MatrixCache: %@", error.localizedDescription)
            reply(false, false)
        }
    }
}
let delegate = CacheService()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
