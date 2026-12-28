import AppKit
import Vision
import WidgetCore

// Stand-ins for everything on this machine. `--check --check-demo` shows these in place of the
// owner's runs, processes, models, folders, drives and load, so that a capture can be shared.
// Nothing here is read from disk and every name and path is made up. `Demo.leak` then reads the
// finished picture back from its pixels and looks for what belongs to this machine.
enum Demo {
    // The same switch as `Connections.demo`, for code that does not run on the main actor.
    static let on = CommandLine.arguments.contains("--check") && CommandLine.arguments.contains("--check-demo")
    static let home = "/Users/demo"
    static let cores = 12
    static let memory: UInt64 = 32 * 1_073_741_824

    private static func decode<T: Decodable>(_ json: String) -> T {
        try! JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    // Dates are written the way the registry stores them, in seconds since 2001.
    static var runs: [Experiment] {
        let now = Int(Date().timeIntervalSinceReferenceDate), unix = Int(Date().timeIntervalSince1970), day = 86400
        return decode("""
        [{"id":"demo-vit","name":"ViT-B/16 fine-tune","state":"running","updated":\(now - 40),"startedAt":\(now - 7800),"progress":64,
          "note":"Epoch 13 of 20. Validation accuracy 81.4%.","remoteHost":"gpu-box","remotePID":28114,"remoteIdentity":"demo-1"},
         {"id":"demo-ablation","name":"Ablation · no augmentation","state":"queued","updated":\(now - 1500),
          "plan":{"host":"gpu-box","gpus":1,"vramMiB":20480,"seconds":10800,"priority":0,"owner":"agent-a","registered":\(now - 1500)}},
         {"id":"demo-eval-12","name":"Evaluation · checkpoint 12","state":"queued","updated":\(now - 600),
          "plan":{"gpus":1,"vramMiB":4096,"seconds":1500,"priority":0,"owner":"agent-b","registered":\(now - 600)}},
         {"id":"demo-lora-16","name":"LoRA rank sweep · r=16","state":"completed","updated":\(now - day - 900),"startedAt":\(now - day - 9000),
          "finishedAt":\(now - day - 900),"cloud":{"path":"demo-lab/adapters/k3x9p2aq","name":"lora-r16","state":"finished","created":\(unix - day - 9000)}},
         {"id":"demo-lora-8","name":"LoRA rank sweep · r=8","state":"completed","updated":\(now - day - 11000),"startedAt":\(now - day - 19000),
          "finishedAt":\(now - day - 11000),"cloud":{"path":"demo-lab/adapters/w7m2c5ht","name":"lora-r8","state":"finished","created":\(unix - day - 19000)}},
         {"id":"demo-ppo","name":"PPO baseline · seed 2","state":"failed","updated":\(now - 3 * day),"startedAt":\(now - 3 * day - 2400),
          "finishedAt":\(now - 3 * day),"note":"CUDA out of memory at step 4,120."},
         {"id":"demo-distill","name":"Distillation · student-small","state":"cancelled","updated":\(now - 5 * day),"startedAt":\(now - 5 * day - 5200),
          "finishedAt":\(now - 5 * day),"progress":37},
         {"id":"demo-eval","name":"Nightly evaluation","state":"completed","updated":\(now - 6 * day),"startedAt":\(now - 6 * day - 1300),
          "finishedAt":\(now - 6 * day)}]
        """)
    }

    // The made-up machines: one card that is mostly taken, and a pair of cards of which one is free.
    static let hosts = ["gpu-box", "lab-a6000"]
    static func readings(now: Date = Date()) -> [String: RemoteSnapshot] {
        let at = Int(now.timeIntervalSince1970)
        let box: RemoteSnapshot = decode("""
        {"host":"gpu-box","cpu":41,"ram":34359738368,"ramUsed":11811160064,"disk":2000000000000,"diskFree":812000000000,
         "hardware":{"system":"WSL2","kernel":"6.6.87-microsoft-standard-WSL2","processor":"AMD Ryzen 9 7950X","threads":32},
         "windows":{"host":"GPU-BOX","drive":"C:","gpuName":"NVIDIA GeForce RTX 4090","cpu":17,"ram":68719476736,"ramUsed":39728447488,
                    "disk":2000000000000,"diskFree":812000000000,"threads":32,"jobs":[
            {"identity":"windows:133800000000000001","pid":4812,"name":"vmwp","memory":21474836480,"elapsed":86400,"cpu":9.5,"gpuMiB":17240,"dedicated":18077450240,"localBytes":0,"gpuPercent":92,"engine":"3D"},
            {"identity":"windows:133800000000000002","pid":1320,"name":"dwm","memory":188743680,"elapsed":86400,"cpu":0.6,"gpuMiB":412,"dedicated":432013312,"localBytes":0,"gpuPercent":0},
            {"identity":"windows:133800000000000003","pid":9044,"name":"explorer","memory":241172480,"elapsed":86000,"cpu":0.2},
            {"identity":"windows:133800000000000004","pid":7716,"name":"WindowsTerminal","memory":152043520,"elapsed":40000,"cpu":0.1,"gpuMiB":96,"dedicated":100663296,"localBytes":0,"gpuPercent":0}]},
         "gpus":[{"name":"NVIDIA GeForce RTX 4090","utilization":93,"used":17920,"total":24564,"temperature":71}],
         "jobs":[{"identity":"demo-1","pid":28114,"name":"python3.12","memory":9420000000,"elapsed":7800},
                 {"identity":"demo-2","pid":28190,"name":"tensorboard","memory":742000000,"elapsed":7700}],
         "timestamp":\(at)}
        """)
        let lab: RemoteSnapshot = decode("""
        {"host":"lab-a6000","cpu":22,"ram":137438953472,"ramUsed":44023414784,"disk":4000000000000,"diskFree":1730000000000,
         "hardware":{"system":"Linux","kernel":"6.5.0","processor":"Intel Xeon w7-3465X","threads":56},
         "gpus":[{"name":"RTX A6000","utilization":88,"used":38200,"total":49140,"temperature":74},
                 {"name":"RTX A6000","utilization":0,"used":310,"total":49140,"temperature":41}],
         "jobs":[{"identity":"demo-9","pid":51377,"name":"python3.11","memory":21300000000,"gpuMiB":37800,"elapsed":51000}],
         "timestamp":\(at)}
        """)
        return ["gpu-box": box, "lab-a6000": lab]
    }
    // An hour of a made-up machine's load, for its card and for the chart on its own page.
    static func remoteHistory(_ host: String = "gpu-box", now: Date = Date()) -> [DeviceReading] {
        let end = now.timeIntervalSince1970
        return (0...240).map { step in
            let t = Double(step), wave = sin(t / 9) * 3 + sin(t / 31) * 4
            // The pair of cards holds steady. Nobody here knows what is on them.
            if host != "gpu-box" {
                return DeviceReading(time: end - (240 - t) * 15, memory: 32 + sin(t / 44), cpu: 22 + wave * 0.5,
                                     gpu: 86 + sin(t / 6) * 2.5 + sin(t / 23) * 2, vram: 78 + sin(t / 60))
            }
            let dip = (96...118).contains(step) ? -52.0 : 0     // an evaluation pass between epochs
            return DeviceReading(time: end - (240 - t) * 15, memory: 56 + sin(t / 40) * 2.5, cpu: 17 + wave * 0.9 + (dip < 0 ? 22 : 0),
                                 gpu: min(100, max(0, 91 + wave + dip)), vram: 73 + (dip < 0 ? -9 : 0) + sin(t / 50))
        }
    }
    // The run that is going has a pace, so the page says when it ends and a run that waits for it can be told.
    static func forecast(_ run: Experiment, now: Date = Date()) -> Forecast? {
        guard run.state == "running", let began = run.startedAt, let progress = run.progress, progress > 0 else { return nil }
        let share = Double(progress) / 100, elapsed = now.timeIntervalSince(began)
        let samples = (0...20).map { Forecast.Sample(Double($0) * elapsed / 20, Double($0) * share / 20) }
        return Forecast.estimate(samples, observed: now.addingTimeInterval(-40), basis: "epochs")
    }
    // Where the waiting runs stand on those machines.
    static func board(_ runs: [Experiment], _ readings: [String: RemoteSnapshot], now: Date = Date()) -> Capacity {
        var forecasts = [String: Forecast]()
        for run in runs { forecasts[run.id] = forecast(run, now: now) }
        return Capacity.board(hosts.map { Capacity.Reading(host: $0, snapshot: readings[$0]) }, runs: runs, forecasts: forecasts, now: now)
    }

    static var processes: [ProcessUsage] {
        let gb: UInt64 = 1_000_000_000, mb: UInt64 = 1_000_000
        let rows: [(String, Int32, UInt64, Double, String?)] = [
            ("python3.12", 4321, 9 * gb + 420 * mb, 412.0, nil), ("Terminal", 612, 2 * gb + 310 * mb, 1.8, "/System/Applications/Utilities/Terminal.app"),
            ("Preview", 987, gb + 480 * mb, 0.2, "/System/Applications/Preview.app"), ("tensorboard", 4410, 742 * mb, 3.1, nil),
            ("Notes", 1203, 620 * mb, 0.1, "/System/Applications/Notes.app"), ("WindowServer", 148, 512 * mb, 6.4, nil),
            ("python3.12", 4388, 468 * mb, 96.5, nil), ("node", 3977, 301 * mb, 0.9, nil), ("mds_stores", 322, 214 * mb, 0.4, nil),
            ("ssh", 4102, 18 * mb, 0.0, nil), ("rsync", 4530, 41 * mb, 12.7, nil), ("Finder", 541, 187 * mb, 0.1, nil),
            ("nvtop", 4188, 22 * mb, 0.6, nil), ("zsh", 613, 9 * mb, 0.0, nil)]
        return rows.map { ProcessUsage(name: $0.0, pid: $0.1, start: 1, bytes: $0.2, cpu: $0.3, app: $0.4) }
    }

    static var library: ModelLibrary {
        let hub = home + "/.cache/huggingface/hub/models--", tags = home + "/.ollama/models/manifests/registry.ollama.ai/library/"
        func entry(_ path: String, _ name: String, _ family: String, _ source: String, _ megabytes: Int, shared: Int = 0, missing: String = "") -> String {
            """
            {"path":"\(path)","name":"\(name)","family":"\(family)","source":"\(source)","bytes":\(megabytes * 1_000_000),
             "shared":\(shared * 1_000_000),"missing":[\(missing.isEmpty ? "" : "\"" + missing + "\"")],"hasWeights":true,"drive":"\(home)"}
            """
        }
        let entries = [
            entry(hub + "mlx-community--Qwen3-8B-4bit", "mlx-community/Qwen3-8B-4bit", "Qwen", "Hugging Face", 4620, shared: 310),
            entry(hub + "mlx-community--Qwen3-14B-4bit", "mlx-community/Qwen3-14B-4bit", "Qwen", "Hugging Face", 627,
                  missing: "8f3c1d2/model-00002-of-00002.safetensors"),
            entry(tags + "qwen3/8b", "qwen3:8b", "Qwen", "Ollama", 5230),
            entry(tags + "gemma3/12b", "gemma3:12b", "Gemma", "Ollama", 8160),
            entry(tags + "llama3.2/3b", "llama3.2:3b", "Llama", "Ollama", 2020),
            entry(hub + "EleutherAI--pythia-1.4b", "EleutherAI/pythia-1.4b", "Pythia", "Hugging Face", 2930),
            entry(hub + "EleutherAI--pythia-160m", "EleutherAI/pythia-160m", "Pythia", "Hugging Face", 375)]
        return decode("{\"entries\":[\(entries.joined(separator: ","))],\"sharedBytes\":310000000,\"partial\":false}")
    }

    static var services: [ModelService] {
        decode("""
        [{"port":11434,"kind":"Ollama","models":["qwen3:8b"],"state":"Loaded"},
         {"port":1234,"kind":"OpenAI compatible","models":["qwen3-8b-4bit","pythia-1.4b"],"state":"Advertised"}]
        """)
    }

    static var drives: [Drive] {
        [Drive(name: "Macintosh HD", url: URL(fileURLWithPath: home), total: 1_000_204_886_016, free: 412_300_000_000)]
    }

    static var inventory: Inventory {
        let now = Int(Date().timeIntervalSinceReferenceDate), day = 86400
        func item(_ path: String, _ megabytes: Int, _ files: Int, _ age: Int, protected: Bool = false, reason: String? = nil, runs: [String] = [],
                  weights: Int = 0, logs: Int = 0) -> String {
            """
            {"path":"\(home)/\(path)","bytes":\(megabytes * 1_000_000),"files":\(files),"latest":\(now - age * day),\(reason.map { "\"reason\":\"\($0)\"," } ?? "")
             "protected":\(protected),"runs":[\(runs.map { "\"\($0)\"" }.joined(separator: ","))],"checkpointBytes":\(weights * 1_000_000),
             "logBytes":\(logs * 1_000_000),"archiveBytes":0}
            """
        }
        let items = [
            item(".ollama/models/blobs", 15410, 20, 23, protected: true),
            item(".cache/huggingface/hub/blobs", 5240, 21, 23, protected: true),
            item("Projects/vit-finetune/outputs", 3120, 46, 0, protected: true, runs: ["ViT-B/16 fine-tune"], weights: 2980, logs: 42),
            item(".cache/huggingface/hub/models--EleutherAI--pythia-1.4b", 2930, 9, 28),
            item("Projects/lora-sweep/outputs", 1840, 31, 41, reason: "≥1 GB · unchanged for 30+ days", runs: ["LoRA rank sweep · r=16", "LoRA rank sweep · r=8"],
                 weights: 1710, logs: 18),
            item("Projects/ppo-baseline/runs", 246, 12, 3, runs: ["PPO baseline · seed 2"], weights: 231, logs: 7),
            item(".cache/huggingface/hub/models--EleutherAI--pythia-160m", 375, 8, 28)]
        let roots = [".cache/huggingface/hub", ".ollama/models", "Projects"].map { "\"\(home)/\($0)\"" }.joined(separator: ",")
        return decode("{\"items\":[\(items.joined(separator: ","))],\"incomplete\":false,\"total\":1000204886016,\"free\":412300000000,\"roots\":[\(roots)]}")
    }

    // An hour of this Mac's load ending at the given reading: a slow swell with a job starting
    // two thirds of the way through. It is the same curve every time.
    static func history(to snapshot: Snapshot, now: Date = Date()) -> [Point] {
        (0..<60).map { step in
            let t = Double(step), busy = step > 38 ? 1.0 : 0.0
            var past = snapshot
            past.values[.cpu] = min(0.95, 0.06 + 0.05 * (1 + sin(t / 4.3)) + 0.03 * (1 + sin(t / 1.7 + 2)) + busy * (0.11 + 0.04 * sin(t / 2.1)))
            past.values[.memory] = 0.49 + 0.02 * sin(t / 9) + busy * 0.08
            past.values[.gpu] = max(0, 0.04 + 0.03 * sin(t / 3.1) + busy * (0.25 + 0.05 * sin(t / 1.3)))
            past.values[.swap] = 0
            return Point(step == 59 ? snapshot : past, date: now.addingTimeInterval(Double(step - 59) * 60))
        }
    }

    // MARK: - Reading a capture back

    // Every line of text in a picture, recognized from its pixels on this machine. SwiftUI builds
    // its accessibility tree only for an outside client, so the window cannot be asked what it
    // says; the picture is what gets shared, and it is what is read.
    static func read(_ image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    // What belongs to this machine and must not be on a shared picture. Each is read once and
    // only compared: the account's names, the home folder, the SSH hosts, the tracked runs.
    private static let owned: [(kind: String, text: String, whole: Bool)] = {
        var list = [(String, String, Bool)]()
        func add(_ kind: String, _ text: String?, whole: Bool = false) {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), text.count >= 4 else { return }
            list.append((kind, text, whole))
        }
        add("user name", NSUserName())
        add("full name", NSFullUserName(), whole: true)
        add("home folder", NSHomeDirectory())
        for alias in Set(Remote.aliases() + (UserDefaults.standard.stringArray(forKey: "savedSSH") ?? [])) where alias != "gpu-box" {
            add("SSH host", alias, whole: true)
        }
        add("W&B account", UserDefaults.standard.string(forKey: "wandbAccount"), whole: true)
        for project in UserDefaults.standard.stringArray(forKey: "wandbProjects") ?? [] { add("W&B project", project) }
        for run in (try? Registry.shared.combinedExperiments()) ?? [] {
            add("run", run.name, whole: true)
            add("run", run.id, whole: true)
            add("W&B run", run.cloud?.path)
            add("W&B account", run.cloud?.path.split(separator: "/").first.map(String.init))
            add("run folder", run.folder)
        }
        return list
    }()

    // Recognition may split or join words, so a long private string is looked for with the
    // spaces taken out. A name that could be an ordinary word has to stand as a word of a line.
    private static func squash(_ text: String) -> String { text.lowercased().filter { !$0.isWhitespace } }
    private static func stands(_ name: String, in line: String) -> Bool {
        var from = line.startIndex
        while let found = line.range(of: name, options: .caseInsensitive, range: from..<line.endIndex) {
            let before = found.lowerBound == line.startIndex || !line[line.index(before: found.lowerBound)].isLetter && !line[line.index(before: found.lowerBound)].isNumber
            let after = found.upperBound == line.endIndex || !line[found.upperBound].isLetter && !line[found.upperBound].isNumber
            if before && after { return true }
            from = found.upperBound
        }
        return false
    }

    // The first thing on the picture that belongs to this machine, named by its kind and never by
    // its value. Nil when the capture can be shared.
    static func leak(in image: CGImage) -> String? {
        let lines = read(image)
        let page = squash(lines.joined())
        for item in owned {
            if item.whole ? lines.contains(where: { stands(item.text, in: $0) }) : page.contains(squash(item.text)) {
                return "this machine's " + item.kind
            }
        }
        return nil
    }
}

extension Drive {
    // The drives a page shows: the real ones, or the stand-in when a capture is meant to be shared.
    static func shown() -> [Drive] { Demo.on ? Demo.drives : list() }
}
