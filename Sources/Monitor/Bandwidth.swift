import Foundation
import WidgetCore

// Rates use decimal bytes per second. Zero means unlimited, never a paused task.
enum Bandwidth {
    static func share(total: Int, ceilings: [UUID:Int]) -> [UUID:Int] {
        guard total > 0 else { return ceilings }
        var shares = [UUID:Int]()
        var remaining = total
        var count = ceilings.count
        for (id,cap) in ceilings.sorted(by: { ($0.value == 0 ? Int.max : $0.value) < ($1.value == 0 ? Int.max : $1.value) }) {
            let fair = remaining/count
            let value = cap == 0 ? fair : min(cap,fair)
            shares[id] = value
            remaining -= value
            count -= 1
        }
        return shares
    }

    static func allocate(total: Int, ceilings: [UUID:Int], previous: [UUID:Int], usage: [UUID:Double], priority: UUID? = nil) -> [UUID:Int] {
        func split(_ caps: [UUID:Int]) -> [UUID:Int] {
            guard total > caps.count, let id = priority, let cap = caps[id] else {
                return share(total:total,ceilings:caps)
            }
            let maximum = cap == 0 ? total : min(total,cap)
            let reserved = min(maximum,total * 7 / 10, total - caps.count + 1)
            var other = caps
            other[id] = nil
            var result = share(total:total-reserved,ceilings:other)
            result[id] = min(maximum,total-result.values.reduce(0,+))
            return result
        }
        let fair = split(ceilings)
        guard total > 0, ceilings.count > 1 else { return fair }
        var demand = ceilings
        for (id,used) in usage {
            guard let assigned = previous[id], assigned > 0, let normal = fair[id], used >= 0 else { continue }
            // Keep a probe allowance so a slow or idle task can regain its share.
            if used < Double(assigned)*0.75 || assigned < normal {
                let probe = max(normal/20,Int(min(Double(normal),used*1.30)))
                demand[id] = max(1,probe)
            }
        }
        return split(demand)
    }
}

// The initial request precedes every live rate change, including over SSH.
final class RateChannel {
    let pipe = Pipe()
    private let queue = DispatchQueue(label:"bench.transfer.control")
    private var last: Int?
    func begin(_ data: Data) {
        let writer = pipe.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
        if !data.isEmpty { queue.async { try? writer.write(contentsOf:data) } }
    }
    func send(_ bytes: Int) {
        guard last != bytes else { return }
        last = bytes
        let writer = pipe.fileHandleForWriting
        queue.async { try? writer.write(contentsOf:Data("\(bytes)\n".utf8)) }
    }
    func close() {
        let writer = pipe.fileHandleForWriting
        queue.async { try? writer.close() }
    }
    static func bootstrap(_ process:Process, source:String) -> Data {
        var args = Array((process.arguments ?? []).dropLast())
        args.append("python3 -I -c 'import sys,base64;exec(base64.b64decode(sys.stdin.buffer.raw.readline()))'")
        process.arguments = args
        return Data((Data(source.utf8).base64EncodedString()+"\n").utf8)
    }
}

extension Transfer {
    var managed: Bool { origin != nil || source == .huggingFace }
}
