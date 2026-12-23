import Foundation

public enum ModelSource: String, CaseIterable, Codable {
    case ollama = "Ollama", huggingFace = "Hugging Face", folder = "Folder"

    public var tool: String { self == .ollama ? "ollama" : "hf" }
    public var executable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/anaconda3/bin", home + "/.local/bin",
                    "/Applications/Ollama.app/Contents/Resources"]
        return dirs.map { URL(fileURLWithPath: $0 + "/" + tool) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    public func arguments(_ name: String, file: String? = nil, revision: String? = nil) throws -> [String] {
        guard self != .folder else { throw ResourceError("Select a model repository") }
        let part = "[A-Za-z0-9][A-Za-z0-9_.-]{0,95}"
        let pattern = self == .ollama ? "^(\(part)/)?\(part)(:\(part))?$" : "^\(part)/\(part)$"
        guard name.range(of: pattern, options: .regularExpression) != nil, !name.contains(".."),
              name.trimmingCharacters(in: .whitespacesAndNewlines) == name else { throw ResourceError("Invalid model identifier") }
        if self == .ollama { return ["pull", name] }
        var args = ["download", name]
        if let file {
            guard file.range(of: "^\(part)(/\(part))*$", options: .regularExpression) != nil,
                  !file.contains(".."), !file.contains("\n") else { throw ResourceError("Invalid file name") }
            args.append(file)
        }
        if let revision {
            guard revision.range(of: "^[a-f0-9]{40}$", options: .regularExpression) != nil else { throw ResourceError("Invalid revision") }
            args += ["--revision", revision]
        }
        return args + ["--cache-dir", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub").path]
    }
}

public struct LibraryEntry: Codable, Identifiable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let family: String
    public let source: ModelSource
    public var bytes: Int64 = 0
    public var shared: Int64 = 0
    public var missing: [String] = []
    public var hasWeights = false
    public var drive: String?
    public var status: String {
        if !missing.isEmpty { return missing.contains { $0.contains("-of-") } ? "Missing shard" : "Incomplete" }
        return hasWeights ? "Cached" : "Metadata only"
    }
    public static func family(_ name: String) -> String {
        let base = String(name.split(separator: "/").last ?? "").lowercased()
        for family in ["Qwen","Gemma","Llama","Pythia","DeepSeek","Mixtral","Mistral","Phi","Falcon","Granite","BERT","Whisper","SmolLM","Yi","GLM","GPT","Stable-Diffusion","StarCoder","CodeGemma","OLMo","Voxtral"] {
            if base.range(of: "(^|[-_.])" + family.lowercased() + "([0-9:._-]|$)", options: .regularExpression) != nil { return family }
        }
        return "Other"
    }
}

public struct ModelLibrary: Codable {
    public var entries: [LibraryEntry] = []
    public var sharedBytes: Int64 = 0
    public var partial = false
    public var total: Int64 { entries.reduce(sharedBytes) { $0 + $1.bytes } }
    public init() {}

    public static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser, extra: [URL] = []) -> ModelLibrary {
        var result = scanHome(home)
        for volume in extra {
            let other = scanHome(volume)
            result.entries += other.entries
            result.sharedBytes += other.sharedBytes
            result.partial = result.partial || other.partial
        }
        return result
    }
    private static func scanHome(_ home: URL) -> ModelLibrary {
        var result = ModelLibrary()
        let fm = FileManager.default
        let hub = home.appendingPathComponent(".cache/huggingface/hub").resolvingSymlinksInPath()
        let ollama = home.appendingPathComponent(".ollama/models").resolvingSymlinksInPath()
        var owners = [String: Set<Int>]()
        var sizes = [String: Int64]()
        for item in CachedModel.list(home: home) {
            let source: ModelSource = item.source.contains("Ollama") ? .ollama : .huggingFace
            let index = result.entries.count
            var entry = LibraryEntry(path: item.path, name: item.name, family: LibraryEntry.family(item.name), source: source)
            entry.drive = home.path
            func account(_ file: URL, label: String, weight: Bool, expected: Int64? = nil) {
                let resolved = file.resolvingSymlinksInPath()
                let root = source == .ollama ? ollama : hub
                guard resolved.path.hasPrefix(root.path + "/"),
                      let meta = try? resolved.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey,.fileAllocatedSizeKey]),
                      meta.isRegularFile == true, let size = meta.fileSize, size > 0 || !weight else {
                    entry.missing.append(label)
                    return
                }
                if let expected, expected != size { entry.missing.append(label) }
                if weight { entry.hasWeights = true }
                owners[resolved.path, default: []].insert(index)
                sizes[resolved.path] = Int64(meta.fileAllocatedSize ?? size)
            }
            let url = URL(fileURLWithPath: item.path)
            if source == .ollama {
                if let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
                   var layers = json["layers"] as? [[String:Any]] {
                    if let config = json["config"] as? [String:Any] { layers.append(config) }
                    for layer in layers {
                        guard let digest = layer["digest"] as? String,
                              digest.range(of: "^sha256:[a-f0-9]{64}$", options: .regularExpression) != nil else {
                            result.partial = true; continue
                        }
                        let blob = ollama.appendingPathComponent("blobs/" + digest.replacingOccurrences(of: ":", with: "-"))
                        account(blob, label: digest, weight: (layer["mediaType"] as? String)?.hasSuffix(".model") == true,
                                expected: layer["size"] as? Int64)
                    }
                } else { result.partial = true }
            } else {
                let snapshots = url.appendingPathComponent("snapshots")
                if let files = fm.enumerator(at: snapshots, includingPropertiesForKeys: [.isDirectoryKey],
                                             errorHandler: { _,_ in result.partial = true; return true }) {
                    for case let file as URL in files {
                        guard (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { continue }
                        let relative = String(file.path.dropFirst(snapshots.path.count + 1))
                        let weight = ["bin","safetensors","pt","pth","gguf","onnx","ckpt"].contains(file.pathExtension.lowercased())
                        account(file, label: relative, weight: weight)
                        if file.lastPathComponent.hasSuffix(".index.json") {
                            let resolved = file.resolvingSymlinksInPath()
                            guard resolved.path.hasPrefix(hub.path + "/"), (sizes[resolved.path] ?? .max) < 4_000_000,
                                  let data = try? Data(contentsOf: resolved),
                                  let json = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
                                  let map = json["weight_map"] as? [String:String] else { continue }
                            for part in Set(map.values) where !part.contains("/") && !part.hasPrefix(".") {
                                let shard = file.deletingLastPathComponent().appendingPathComponent(part)
                                if !fm.fileExists(atPath: shard.path) {
                                    entry.missing.append(String(shard.path.dropFirst(snapshots.path.count + 1)))
                                }
                            }
                        }
                    }
                }
            }
            entry.missing = Set(entry.missing).sorted()
            result.entries.append(entry)
        }
        let portable = home.lastPathComponent == "Bench" ? home.appendingPathComponent("Models") : home.appendingPathComponent("Bench/Models")
        for dir in (try? fm.contentsOfDirectory(at:portable,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? [] {
            guard dir.resolvingSymlinksInPath().path == dir.path,
                  let files = fm.enumerator(at:dir,includingPropertiesForKeys:nil) else { continue }
            var row = LibraryEntry(path:dir.path,name:dir.lastPathComponent,family:LibraryEntry.family(dir.lastPathComponent),source:.folder)
            row.drive = home.path
            for case let file as URL in files {
                guard let attrs = try? file.resourceValues(forKeys:[.isRegularFileKey,.fileAllocatedSizeKey,.isSymbolicLinkKey]),
                      attrs.isRegularFile == true, attrs.isSymbolicLink != true else { continue }
                row.bytes += Int64(attrs.fileAllocatedSize ?? 0)
                if ["bin","safetensors","pt","pth","gguf","onnx","ckpt"].contains(file.pathExtension.lowercased()) { row.hasWeights = true }
            }
            if row.hasWeights { result.entries.append(row) }
        }
        for (path, indices) in owners {
            let size = sizes[path] ?? 0
            if indices.count > 1 {
                result.sharedBytes += size
                for index in indices { result.entries[index].shared += size }
            } else if let index = indices.first { result.entries[index].bytes += size }
        }
        return result
    }
}
