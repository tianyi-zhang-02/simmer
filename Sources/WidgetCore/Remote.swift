import Foundation

public struct RemoteSnapshot: Codable {
    public struct GPU: Codable {
        public let name: String
        public let utilization: Int?
        public let used: Int?
        public let total: Int?
        public let temperature: Int?
    }
    public struct Job: Codable, Identifiable {
        public let identity: String
        public let pid: Int
        public let name: String
        public let memory: Int64
        public let gpuMiB: Int?
        public let elapsed: Int
        public var cpu: Double?
        public var gpuPercent: Double?
        public var engine: String?
        public var dedicated: Int64?
        public var localBytes: Int64?
        public var windows: Bool { identity.hasPrefix("windows:") }
        public var trackable: Bool { !windows || Int64(identity.dropFirst(8)).map { $0 > 0 } == true }
        public var usesGPU: Bool { (dedicated ?? 0) > 0 || (localBytes ?? 0) > 0 || (gpuPercent ?? 0) > 0 }
        public var id: Int { pid }
    }
    public struct Hardware: Codable {
        public let system: String
        public let kernel: String
        public let processor: String?
        public let threads: Int?
        public let modules: [Int64]?
        public let driver: String?
        public var adapters: [String]?
        public var installed: Int64? {
            guard let modules, !modules.isEmpty, modules.count <= 256,
                  modules.allSatisfy({ $0 > 0 && $0 < 1 << 52 }) else { return nil }
            return modules.reduce(0,+)
        }
    }
    public struct Windows: Codable {
        public let host, drive: String
        public let gpuName: String?
        public let cpu: Double?
        public let ram, ramUsed, disk, diskFree: Int64
        public let threads: Int
        public let jobs: [Job]
    }
    public var absentPIDs: [Int]?
    public var windows: Windows?
    public var windowsSnapshot: RemoteSnapshot? {
        guard let w = windows else { return nil }
        let hw = hardware.map { Hardware(system:"Windows",kernel:"Windows",processor:$0.processor,
            threads:w.threads,modules:$0.modules,driver:$0.driver,adapters:$0.adapters) }
        return RemoteSnapshot(hardware:hw,host:w.host,cpu:w.cpu,ram:w.ram,ramUsed:w.ramUsed,
                              disk:w.disk,diskFree:w.diskFree,gpus:gpus,jobs:w.jobs,timestamp:timestamp)
    }
    public var hardware: Hardware?
    public let host: String
    public let cpu: Double?
    public let ram: Int64
    public let ramUsed: Int64
    public let disk: Int64
    public let diskFree: Int64
    public let gpus: [GPU]
    public let jobs: [Job]
    public let timestamp: Double
}

public enum Remote {
    public static func valid(_ alias: String) -> Bool {
        alias.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,126}$", options: .regularExpression) != nil
    }
    // Seconds until a machine that is read in the background is read again, after so many failed
    // reads in a row: a minute, then twice as long each time, and never more than ten minutes.
    public static func pause(afterFailures misses: Int) -> Double {
        min(600, 60 * pow(2, Double(min(max(0, misses), 4))))
    }
    public static func aliases() -> [String] {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        var hosts = Set<String>()
        for line in text.split(separator: "\n") {
            let fields = line.prefix { $0 != "#" }.split { $0.isWhitespace || $0 == "=" }.map(String.init)
            if fields.first?.lowercased() == "host" { hosts.formUnion(fields.dropFirst().filter(valid)) }
        }
        return hosts.sorted()
    }

    public static func read(_ alias: String, cached: RemoteSnapshot.Hardware? = nil, tracked:[Int] = []) throws -> RemoteSnapshot {
        let adapters = String(decoding:try JSONEncoder().encode(cached?.adapters ?? []),as:UTF8.self)
        let header = "tracked=set(\(tracked.filter { $0 > 1 }))\nprobe=\(cached == nil ? "True" : "False")\ncached_adapters=\(adapters)\n"
        let data = try execute(alias,script:header + script)
        guard var result = try? JSONDecoder().decode(RemoteSnapshot.self, from: data) else {
            throw ResourceError("Expected Linux with Python 3 and an SSH shell without startup output")
        }
        if result.hardware == nil { result.hardware = cached }
        return result
    }
    public static func process(_ alias: String) throws -> Process {
        guard valid(alias), aliases().contains(alias) else { throw ResourceError("Choose a Host alias in ~/.ssh/config") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-T","-oBatchMode=yes","-oConnectTimeout=5","-oStrictHostKeyChecking=yes",
                             "-oServerAliveInterval=10","-oServerAliveCountMax=3","-oForwardAgent=no","-oClearAllForwardings=yes","-oForwardX11=no",
                             "-oPermitLocalCommand=no","-oUpdateHostKeys=no",alias,"python3 -I -"]
        return process
    }
    static func execute(_ alias: String, script: String) throws -> Data {
        let process = try process(alias)
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        defer { timeout.cancel() }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile().prefix(240), as: UTF8.self)
            throw ResourceError(detail.isEmpty ? "SSH timed out or disconnected" : detail)
        }
        return data
    }

    // Fixed read-only collector. No paths, shell fragments or arguments from the UI.
    static let script = #"""
import os, csv, json, subprocess, shutil, time, socket
def ticks():
    v = list(map(int,open('/proc/stat').readline().split()[1:9]))
    return sum(v), v[3]+v[4]
def number(v):
    return int(v) if v.strip().isdigit() else None
def nvidia(query):
    try:
        out=subprocess.check_output(['nvidia-smi',query,'--format=csv,noheader,nounits'],timeout=3,stderr=subprocess.DEVNULL)
        return list(csv.reader(out.decode(errors='replace').splitlines(),skipinitialspace=True))
    except (OSError,subprocess.SubprocessError):
        return []
a,b=ticks()
ram={k.rstrip(':'):int(v)*1024 for k,v,*_ in (line.split() for line in open('/proc/meminfo'))}
disk=shutil.disk_usage(os.path.expanduser('~'))
gpus=[dict(name=n,utilization=number(u),used=number(m),total=number(t),temperature=number(c))
      for n,u,m,t,c in nvidia('--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu') if n]
gpu={}
for p,v in nvidia('--query-compute-apps=pid,used_gpu_memory'):
    if number(p) and number(v)!=None:
        gpu[int(p)]=gpu.get(int(p),0)+int(v)
jobs=[]
starts={}
absent=[]
boot=open("/proc/sys/kernel/random/boot_id").read().strip()
uptime=float(open('/proc/uptime').read().split()[0])
hz=os.sysconf('SC_CLK_TCK')
for p in os.listdir('/proc'):
    if not p.isdigit() or int(p)==os.getpid(): continue
    try:
        path='/proc/'+p
        if os.stat(path).st_uid!=os.getuid(): continue
        stat=open(path+'/stat',errors='replace').read().rsplit(')',1)[1].split()
        if int(p) in tracked:
            starts[int(p)]=(time.monotonic(),int(stat[11])+int(stat[12]))
        jobs.append(dict(identity=boot+'-'+stat[19],pid=int(p),name=open(path+'/comm',errors='replace').read().strip(),
          memory=int(stat[21])*os.sysconf('SC_PAGE_SIZE'),gpuMiB=gpu.get(int(p)),elapsed=max(0,int(uptime-int(stat[19])/hz))))
    except (OSError,IndexError,ValueError): pass
jobs.sort(key=lambda job:(job['gpuMiB'] or 0,job['memory']),reverse=True)
time.sleep(.15)
c,d=ticks()
for job in jobs:
    pid=job['pid']
    if pid not in starts: continue
    try:
        stat=open('/proc/%d/stat'%pid,errors='replace').read().rsplit(')',1)[1].split()
        t0,ticks0=starts[pid]
        if boot+'-'+stat[19]==job['identity']:
            job['cpu']=round(100*(int(stat[11])+int(stat[12])-ticks0)/hz/(time.monotonic()-t0),2)
    except (OSError,IndexError,ValueError): pass
for pid in tracked:
    try: os.stat('/proc/%d'%pid)
    except FileNotFoundError: absent.append(pid)
    except OSError: pass
if starts and gpus:
    try:
        out=subprocess.check_output(['nvidia-smi','pmon','-s','u','-c','1'],timeout=2,stderr=subprocess.DEVNULL)
        sm={}
        for line in out.decode(errors='replace').splitlines():
            fields=line.split()
            if len(fields)>=4 and number(fields[1]) and number(fields[3]) is not None:
                pid=int(fields[1])
                sm[pid]=max(sm.get(pid,0),int(fields[3]))
        for job in jobs:
            if job['pid'] in tracked: job['gpuPercent']=sm.get(job['pid'])
    except (OSError,subprocess.SubprocessError): pass
hardware=None
if probe:
    kernel=os.uname().release
    wsl='microsoft' in kernel.lower()
    system='WSL2' if 'wsl2' in kernel.lower() else 'WSL' if wsl else 'Linux'
    processor=None
    modules=None
    try:
        with open('/proc/cpuinfo',errors='replace') as f:
            processor=next((l.partition(':')[2].strip() for l in f if l.startswith('model name')),None)
    except OSError: pass
    driver=nvidia('--query-gpu=driver_version') if gpus else []
    hardware=dict(system=system,kernel=kernel,processor=processor,threads=os.cpu_count(),
                  modules=modules,driver=driver[0][0] if driver and driver[0] else None)
windows=None
if 'microsoft' in os.uname().release.lower():
    ps='/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe'
    command=r"""
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$os=Get-CimInstance Win32_OperatingSystem
$disk=[System.IO.DriveInfo]::new($os.SystemDrive)
$cpu=(Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
$starts=@{}
try {
    Get-CimInstance Win32_Process -Property ProcessId,CreationDate,Name | ForEach-Object {
        if ($_.CreationDate) { $starts[[int]$_.ProcessId]=$_.CreationDate.ToUniversalTime().Ticks.ToString() }
    }
} catch {}
$jobs=@(Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -Property Name,IDProcess,WorkingSet,PercentProcessorTime,ElapsedTime | ForEach-Object {
    if ($_.IDProcess -gt 0 -and $_.Name -ne '_Total') {
        ,@($_.IDProcess,$_.Name,$_.WorkingSet,$_.PercentProcessorTime,$_.ElapsedTime,$starts[[int]$_.IDProcess])
    }
})
$adapters=@()
$mem=@()
$engines=@()
try {
if (PROBE_MODULES) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class BenchAdapters {
    [DllImport("dxgi.dll")]
    static extern int CreateDXGIFactory(ref Guid id, out IntPtr factory);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int EnumAdapters(IntPtr factory,uint index,out IntPtr adapter);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetDesc(IntPtr adapter,out Desc desc);
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    struct Desc {
        [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string name;
        public uint vendor,device,subsystem,revision;
        public UIntPtr dedicated,system,shared;
        public uint low,high;
    }
    static Delegate Method(IntPtr obj,int index,Type t) {
        return Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(Marshal.ReadIntPtr(obj),index*IntPtr.Size),t);
    }
    public static string[] List() {
        var rows=new System.Collections.Generic.List<string>();
        var id=new Guid("7b7166ec-21c7-44ae-b21a-c9ae321ae369");
        IntPtr factory,adapter;
        if(CreateDXGIFactory(ref id,out factory)!=0) return rows.ToArray();
        try {
            var next=(EnumAdapters)Method(factory,7,typeof(EnumAdapters));
            for(uint i=0;next(factory,i,out adapter)==0;i++) {
                try {
                    Desc d;
                    if(((GetDesc)Method(adapter,8,typeof(GetDesc)))(adapter,out d)==0)
                        rows.Add(String.Format("luid_0x{0:X8}_0x{1:X8}|{2}",d.high,d.low,d.name));
                } finally { Marshal.Release(adapter); }
            }
        } finally { Marshal.Release(factory); }
        return rows.ToArray();
    }
}
'@
$adapters=@([BenchAdapters]::List())
}
} catch {}
try {
    $first=@{}
    try {
        Get-CimInstance Win32_PerfRawData_GPUPerformanceCounters_GPUEngine |
            ForEach-Object { $first[$_.Name]=$_ }
    } catch { $first=@{} }
    $mem=@(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory |
        ForEach-Object { ,@($_.Name,$_.DedicatedUsage,$_.LocalUsage) })
    if (!$first.Count) { throw 'No GPU engine counters' }
    Start-Sleep -Milliseconds 450
    $engines=@(Get-CimInstance Win32_PerfRawData_GPUPerformanceCounters_GPUEngine |
        ForEach-Object {
            $prev=$first[$_.Name]
            if ($prev -and $_.Timestamp_Sys100NS -gt $prev.Timestamp_Sys100NS -and $_.RunningTime -gt $prev.RunningTime) {
                ,@($_.Name,(100.0*($_.RunningTime-$prev.RunningTime)/($_.Timestamp_Sys100NS-$prev.Timestamp_Sys100NS)))
            }
        })
} catch { $engines=$null }
$modules=$null
if (PROBE_MODULES) { try { $modules=@((Get-CimInstance Win32_PhysicalMemory).Capacity) } catch {} }
@{host=$env:COMPUTERNAME;drive=$os.SystemDrive;cpu=$cpu;threads=[Environment]::ProcessorCount;
  ram=$os.TotalVisibleMemorySize;free=$os.FreePhysicalMemory;disk=$disk.TotalSize;diskFree=$disk.AvailableFreeSpace;
  jobs=$jobs;modules=$modules;adapters=$adapters;mem=$mem;engines=$engines} | ConvertTo-Json -Depth 4 -Compress
""".replace('PROBE_MODULES','$true' if probe else '$false')
    try:
        data=subprocess.check_output([ps,'-NoProfile','-NonInteractive','-Command',command],
            timeout=6,stdin=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        w=json.loads(data.decode('utf-8-sig'))
        if probe and w['modules']: hardware['modules']=[int(v) for v in w['modules']]
        n=max(1,int(w['threads']))
        tasks={}
        for pid,name,size,percent,elapsed,start in w['jobs']:
            tasks[pid]=dict(identity='windows:'+str(start or 0),pid=int(pid),name=name,memory=int(size),
                elapsed=int(elapsed or 0),cpu=min(100,round(float(percent)/n,2)) if percent!=None else None)
        adapters=w['adapters'] if probe else cached_adapters
        if probe: hardware['adapters']=adapters
        label=None
        if gpus and sum(g['name']==gpus[0]['name'] for g in gpus)==1:
            import re
            # An adapter can have multiple DXGI entries. Require one active counter LUID.
            candidates={v.split('|')[0].lower() for v in adapters if v.partition('|')[2]==gpus[0]['name']}
            active={name.lower().split('_',2)[-1].partition('_phys_')[0] for name,_,_ in w['mem']}
            links=candidates & active
            if len(links)==1:
                label=gpus[0]['name']
                counter=re.compile(r'pid_(\d+)_'+links.pop()+r'_phys_\d+(?:_eng_\d+_engtype_(.+))?$',re.I)
                for name,dedicated,local in w['mem']:
                    match=counter.fullmatch(name)
                    task=tasks.get(int(match[1])) if match else None
                    if task is None: continue
                    if dedicated is not None:
                        task['dedicated']=task.get('dedicated',0)+int(dedicated)
                        task['gpuMiB']=round(task['dedicated']/1048576)
                    if local is not None: task['localBytes']=task.get('localBytes',0)+int(local)
                    if w['engines'] is not None: task['gpuPercent']=0
                for name,value in w['engines'] or []:
                    match=counter.fullmatch(name)
                    task=tasks.get(int(match[1])) if match else None
                    if task and value>task.get('gpuPercent',0):
                        task.update(gpuPercent=min(float(value),100),engine=match[2])
        total=int(w['ram'])*1024
        windows=dict(gpuName=label,host=w['host'],drive=w['drive'],threads=n,cpu=w['cpu'],ram=total,
            ramUsed=total-int(w['free'])*1024,disk=int(w['disk']),diskFree=int(w['diskFree']),
            jobs=sorted(tasks.values(),key=lambda j:j['memory'],reverse=True))
    except (OSError,ValueError,KeyError,TypeError,subprocess.SubprocessError): pass
print(json.dumps(dict(windows=windows,hardware=hardware,host=socket.gethostname(),cpu=round(100*(1-(d-b)/(c-a)),1) if c>a else None,
  ram=ram['MemTotal'],ramUsed=ram['MemTotal']-ram['MemAvailable'],disk=disk.total,diskFree=disk.free,
  gpus=gpus,jobs=jobs[:100]+[j for j in jobs[100:] if j['pid'] in tracked],absentPIDs=absent,timestamp=time.time())))
"""#
}
