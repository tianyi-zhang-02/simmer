import Foundation

private final class LocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct ModelService: Codable, Identifiable {
    public var id: Int { port }
    public let port: Int
    public let kind: String
    public let models: [String]
    public let state: String

    public static func discover(_ ports: [Int]) async -> [ModelService] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.timeoutIntervalForResource = 3
        configuration.connectionProxyDictionary = [:]
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: LocalOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return await withTaskGroup(of: ModelService?.self) { group in
            for port in Set(ports.filter { (1...65535).contains($0) }.prefix(16)) {
                group.addTask {
                    let ollama = port == 11434
                    let route = ollama ? "api/ps" : "v1/models"
                    let url = URL(string: "http://127.0.0.1:\(port)/\(route)")!
                    do {
                        let (bytes, response) = try await session.bytes(from: url)
                        guard let http = response as? HTTPURLResponse else { return nil }
                        if [401,403].contains(http.statusCode) {
                            return ModelService(port: port, kind: "HTTP", models: [], state: "Authentication required")
                        }
                        guard http.statusCode == 200 else { return nil }
                        var data = Data()
                        for try await byte in bytes {
                            if data.count >= 1_048_576 { return nil }
                            data.append(byte)
                        }
                        return decode(data, port: port)
                    } catch { return nil }
                }
            }
            var list = [ModelService]()
            for await result in group { if let result { list.append(result) } }
            return list.sorted { $0.port < $1.port }
        }
    }

    static func decode(_ data: Data, port: Int) -> ModelService? {
        let ollama = port == 11434
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = json[ollama ? "models" : "data"] as? [[String: Any]] else { return nil }
        let names = entries.compactMap { $0[ollama ? "name" : "id"] as? String }
        guard names.count == entries.count else { return nil }
        return ModelService(port: port, kind: ollama ? "Ollama" : "OpenAI compatible", models: names,
                            state: ollama ? "Loaded" : "Advertised")
    }
}

public struct CachedModel: Codable, Identifiable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let source: String
    public let layerBytes: Int64?

    public static func list(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [CachedModel] {
        let fm = FileManager.default
        var result = [CachedModel]()
        let hub = home.appendingPathComponent(".cache/huggingface/hub")
        for url in (try? fm.contentsOfDirectory(at: hub, includingPropertiesForKeys: nil)) ?? [] {
            let file = url.lastPathComponent
            guard file.hasPrefix("models--") else { continue }
            result.append(CachedModel(path: url.path, name: String(file.dropFirst(8)).replacingOccurrences(of: "--", with: "/"),
                                      source: "Hugging Face cache", layerBytes: nil))
        }
        let base = home.appendingPathComponent(".ollama/models/manifests")
        if let files = fm.enumerator(at: base, includingPropertiesForKeys: [.fileSizeKey,.isRegularFileKey]) {
            for case let file as URL in files {
                guard let meta = try? file.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
                      meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? Int.max) < 262144,
                      let data = try? Data(contentsOf: file),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let layers = json["layers"] as? [[String: Any]] else { continue }
                let bytes = layers.compactMap { $0["size"] as? Int64 }.filter { $0 > 0 && $0 < 1_000_000_000_000_000 }.reduce(0,+)
                let tag = file.deletingLastPathComponent().lastPathComponent + ":" + file.lastPathComponent
                result.append(CachedModel(path: file.path, name: tag, source: "Ollama manifest", layerBytes: bytes))
            }
        }
        return result.sorted { $0.name < $1.name }
    }
}
