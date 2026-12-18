import Foundation

@objc protocol MatrixCacheProtocol {
    func load(_ reply: @escaping (Data?) -> Void)
    func save(_ data: Data, reply: @escaping (Bool, Bool) -> Void)
}

enum MatrixCache {
    static let name = "com.pyynb.edu.recordmytime.MatrixCache"

    static func request(_ data: Data? = nil, completion: @escaping (Data?, Bool) -> Void) {
        let connection = NSXPCConnection(serviceName: name)
        connection.remoteObjectInterface = NSXPCInterface(with: MatrixCacheProtocol.self)
        var finished = false
        func finish(_ result: Data?, _ changed: Bool = false) {
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                connection.invalidate()
                completion(result, changed)
            }
        }
        connection.resume()
        let remote = connection.remoteObjectProxyWithErrorHandler { error in
            NSLog("MatrixCache: %@", error.localizedDescription)
            finish(nil)
        } as? MatrixCacheProtocol
        if let data {
            remote?.save(data) { ok, changed in finish(ok ? data : nil, changed) }
        } else {
            remote?.load { finish($0) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { finish(nil) }
    }
}
