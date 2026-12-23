import Foundation
import WidgetCore

let args = CommandLine.arguments
if args.count == 1 {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let navigation = Downloads()
    navigation.page = 1
    navigation.selectMachine("workstation")
    precondition(navigation.page == 1 && navigation.machine == "workstation")
    navigation.selectMachine("")
    precondition(navigation.page == 1 && navigation.machine.isEmpty)
    navigation.page = 2
    navigation.selectMachine("")
    precondition(navigation.page == 2)
    navigation.selectMachine("workstation")
    precondition(navigation.page == 0 && navigation.machine == "workstation")
    print("Local and remote model navigation passed")
    let a = UUID(), b = UUID(), c = UUID()
    precondition(Bandwidth.share(total:20,ceilings:[a:4,b:0]) == [a:4,b:16])
    precondition(Bandwidth.share(total:20,ceilings:[a:1,b:3,c:0]) == [a:1,b:3,c:16])
    precondition(Bandwidth.share(total:0,ceilings:[a:0,b:3]) == [a:0,b:3])
    let slow = Bandwidth.allocate(total:20000000,ceilings:[a:0,b:0],previous:[a:10000000,b:10000000],usage:[a:2000000,b:9800000])
    precondition(slow[a]==2600000 && slow[b]==17400000)
    let fast = Bandwidth.allocate(total:20000000,ceilings:[a:0,b:0],previous:slow,usage:[a:2600000,b:17000000])
    precondition(fast[a]! > slow[a]! && fast.values.reduce(0,+)==20000000)
    func split(_ caps:[UUID:Int]) -> [UUID:Int] {
        Bandwidth.allocate(total:20,ceilings:caps,previous:[:],usage:[:],priority:a)
    }
    precondition(split([a:0,b:0,c:0]) == [a:14,b:3,c:3])
    precondition(split([a:4,b:0,c:0]) == [a:4,b:8,c:8])
    precondition(split([a:0,b:1,c:1]) == [a:18,b:1,c:1])
    precondition(Bandwidth.allocate(total:20000,ceilings:[a:0,b:0],previous:[a:14000,b:6000],usage:[a:1000,b:6000],priority:a) == [a:1300,b:18700])
    var meter = TransferRate()
    meter.record(ByteProgress("BENCH_BYTES 400 1200 model")!,at:2)
    meter.record(ByteProgress("BENCH_BYTES 600 1200 model")!,at:4)
    precondition(meter.speed(at:4)==100 && meter.speed(at:10)==nil)
    meter.record(ByteProgress("BENCH_BYTES 10 1200 layer-abc")!,at:11)
    precondition(meter.speed(at:11)==nil && ByteProgress("BENCH_BYTES 400 100 model")==nil)
    for phase in ["save","reload","empty","crash","reload","empty","pause","continue","empty","urgent","parallel","sorted","empty"] {
        let child = Process()
        child.executableURL = Bundle.main.executableURL!
        child.arguments = [phase,root.path]
        try child.run()
        child.waitUntilExit()
        precondition(child.terminationStatus == 0,phase)
    }
    print("Separate-process queue restart, abrupt exit, cancellation, lock and move protection passed")
} else {
    let root = URL(fileURLWithPath:args[2],isDirectory:true)
    let pausing = args[1] == "pause"
    let saving = args[1] == "save" || args[1] == "crash"
    var started = [String]()
    let queue = Downloads { job in
        started.append(job.name)
        if ["parallel","urgent"].contains(args[1]) { return (URL(fileURLWithPath:"/bin/sleep"),["5"]) }
        if pausing && job.name == "fixture" {
            return (URL(fileURLWithPath:"/bin/sh"),["-c","echo BENCH_BYTES 10 100 model; sleep 0.4; echo BENCH_BYTES 40 100 model; exec /bin/sleep 5"])
        }
        return saving ? (URL(fileURLWithPath:"/bin/sleep"),["1"]) : (URL(fileURLWithPath:"/usr/bin/true"),[])
    }
    queue.restore(from:root)
    precondition(queue.saveError.isEmpty,queue.saveError)
    precondition((try? TransferJournal(directory:root)) == nil)
    func waitFor(_ check:()->Bool) {
        let end = Date().addingTimeInterval(4)
        while !check() && Date()<end { RunLoop.current.run(until:Date().addingTimeInterval(0.02)) }
        precondition(check())
    }
    if args[1]=="urgent" {
        queue.enqueue(Transfer(source:.huggingFace,name:"team/base"))
        queue.enqueue(Transfer(source:.huggingFace,name:"team/urgent"))
        queue.reorder(queue.jobs.map(\.id),from:IndexSet(integer:1),to:0)
        waitFor { started.count == 2 }
        precondition(queue.jobs.map(\.state) == ["Downloading","Queued"])
        queue.cancel(queue.jobs[0].id)
        waitFor { started.count == 3 }
        precondition(started == ["team/base","team/urgent","team/base"])
        queue.cancel(queue.jobs[1].id)
        waitFor { queue.running == 0 }
        print("Single-slot preemption and automatic resumption passed")
    } else if args[1]=="parallel" {
        queue.configure(QueueLimits(parallel:3,downloads:2,copies:1,downloadMB:7,copyMB:12))
        for name in ["one","two","three","four"] {
            queue.enqueue(Transfer(source:.huggingFace,name:"team/"+name))
        }
        precondition(queue.running==2 && started==["team/one","team/two"])
        let first = queue.jobs[0].id, second = queue.jobs[1].id
        precondition(queue.allocations[first]==7000000)
        var limits = queue.limits
        limits.totalMB = 10
        queue.configure(limits)
        precondition(queue.allocations[first]==5000000 && queue.allocations[second]==5000000)
        queue.reorder(queue.jobs.map(\.id),from:IndexSet(integer:1),to:0)
        precondition(queue.allocations[second]==7000000 && queue.allocations[first]==3000000)
        queue.prioritize(first)
        precondition(queue.allocations[first]==7000000 && queue.allocations[second]==3000000)
        queue.prioritize(nil)
        precondition(queue.allocations[first]==5000000 && started.count==2)
        queue.configure(QueueLimits(parallel:3,downloads:2,copies:1))
        queue.prioritize(first)
        let tick = ProcessInfo.processInfo.systemUptime + 6
        for i in 0...1 {
            queue.updateMeter(ByteProgress("BENCH_BYTES 0 20000000 model")!,index:i,now:tick-1)
            queue.updateMeter(ByteProgress("BENCH_BYTES 10000000 20000000 model")!,index:i,now:tick)
        }
        queue.rebalance(adaptive:true,now:tick)
        // 10 MB/s measured demand plus 30% probe leaves 7 MB/s available.
        precondition(queue.allocations[first] == 0 && queue.allocations[second] == 7000000)
        for i in 0...1 {
            queue.updateMeter(ByteProgress("BENCH_BYTES 0 20000000 model")!,index:i,now:tick)
            let done = i == 0 ? 14000000 : 6000000
            queue.updateMeter(ByteProgress("BENCH_BYTES \(done) 20000000 model")!,index:i,now:tick+1)
        }
        queue.rebalance(adaptive:true,now:tick+1)
        precondition(queue.allocations[first] == 0 && queue.allocations[second] == 6000000)
        queue.prioritize(nil)
        precondition(queue.allocations[second] == 0)
        queue.configure(limits)
        print("Automatic pool estimation and release passed")
        queue.setLimit(second,mb:3)
        precondition(queue.allocations[first]==7000000 && queue.allocations[second]==3000000)
        precondition(started.count==2)
        print("Live total cap and task cap reallocation passed")
        queue.updateMeter(ByteProgress("BENCH_BYTES 1 100 model")!,index:0,now:1)
        queue.updateMeter(ByteProgress("BENCH_BYTES 10 100 model")!,index:1,now:1)
        queue.updateMeter(ByteProgress("BENCH_BYTES 6 100 model")!,index:0,now:2)
        queue.updateMeter(ByteProgress("BENCH_BYTES 25 100 model")!,index:1,now:2)
        precondition(queue.rate(for:queue.jobs[0].id).speed(at:2)==5 && queue.rate(for:queue.jobs[1].id).speed(at:2)==15)
        queue.reorder(queue.jobs.map(\.id),from:IndexSet(integer:3),to:2)
        queue.cancel(queue.jobs[0].id)
        waitFor { started.count==3 }
        precondition(started.last=="team/four")
        queue.pauseAll()
        waitFor { queue.running==0 }
        precondition(queue.jobs.filter { $0.state=="Paused" }.count==3)
        let order = queue.jobs.filter(\.reorderable).map(\.id)
        queue.reorder(order,from:IndexSet(integer:2),to:0)
        precondition(queue.suspendForExit())
    } else if args[1]=="sorted" {
        precondition(started.isEmpty && queue.limits.parallel==3 && queue.limits.downloadMB==7)
        precondition(queue.limits.aggregate==10 && queue.jobs.first(where:{$0.name=="team/two"})?.customMB==3)
        precondition(queue.priorityID == queue.jobs.first?.id)
        queue.resumeAll()
        waitFor { !queue.jobs.contains(where: { $0.active }) }
        precondition(started==["team/three","team/two","team/four"])
        print("Concurrent limits, independent rates, drag priority, pause/resume all and settings restoration passed")
    } else if pausing {
        queue.enqueue(Transfer(source:.ollama,name:"fixture"))
        queue.enqueue(Transfer(source:.ollama,name:"queued"))
        queue.enqueue(Transfer(source:.ollama,name:"another"))
        queue.pause(queue.jobs[1].id)
        waitFor { queue.jobs[0].bytes?.done == 40 }
        precondition(queue.rate(for:queue.jobs[0].id).speed() != nil)
        queue.pause(queue.jobs[0].id)
        waitFor { queue.jobs[0].state=="Paused" && queue.jobs[2].state=="Finished" }
        precondition(queue.jobs[1].state=="Paused" && started==["fixture","another"])
        precondition(queue.suspendForExit())
    } else if args[1]=="continue" {
        precondition(queue.jobs.map(\.state)==["Paused","Paused"] && started.isEmpty)
        precondition(queue.jobs[0].bytes?.done==40)
        queue.cancel(queue.jobs[1].id)
        queue.resume(queue.jobs[0].id)
        waitFor { queue.jobs[0].state=="Finished" }
        precondition(started==["fixture"])
        print("Active and queued pause, restart, resume, bytes and rate checks passed")
    } else if saving {
        let target = ModelDisk(name:"fixture",root:"/mock",cache:"/mock/cache",total:100,free:50,writable:true,device:"disk")
        let first = Transfer(source:.huggingFace,name:"team/example",file:"weights.bin",host:"remote",disk:target)
        try first.id.uuidString.write(to:root.appendingPathComponent("id"),atomically:true,encoding:.utf8)
        queue.enqueue(first)
        queue.enqueue(Transfer(source:.ollama,name:"next"))
        queue.enqueue(Transfer(source:.ollama,name:"cancel"))
        queue.cancel(queue.jobs[2].id)
        queue.enqueue(Transfer(source:.ollama,name:"review",move:true))
        precondition(started == ["team/example"])
        if args[1] == "crash" { _exit(0) }
        precondition(queue.suspendForExit())
    } else if args[1] == "reload" {
        let id = try String(contentsOf:root.appendingPathComponent("id"),encoding:.utf8)
        precondition(queue.jobs.count==3 && queue.jobs[0].id.uuidString==id)
        precondition(queue.jobs[0].disk?.cache=="/mock/cache" && queue.jobs[0].file=="weights.bin")
        precondition(queue.jobs[2].state=="Review move")
        queue.dismiss(queue.jobs[2].id)
        let end = Date().addingTimeInterval(5)
        while queue.jobs.contains(where: { $0.active }) && Date()<end {
            RunLoop.current.run(until:Date().addingTimeInterval(0.02))
        }
        precondition(started == ["team/example","next"])
        precondition(queue.jobs.map(\.state)==["Finished","Finished","Cancelled"])
    } else {
        precondition(queue.jobs.isEmpty && started.isEmpty)
    }
}
