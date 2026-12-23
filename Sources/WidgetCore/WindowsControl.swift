import Foundation

public enum WindowsAction:String {
    case verify, lower, normal, close, endRun
}

extension Remote {
    // No display names or other shell text are accepted from a process row.
    // The pinned process handle is held through identity checks and the action.
    public static func controlWindows(_ host:String, job:RemoteSnapshot.Job, action:WindowsAction,
                                      runID:String? = nil) throws {
        guard valid(host), job.windows, job.trackable, job.pid > 4, job.pid <= Int(Int32.max),
              let ticks = Int64(job.identity.dropFirst(8)), ticks > 0 else {
            throw ResourceError("Missing Windows process identity.")
        }
        if action == .endRun {
            guard let runID, try Registry.shared.experiments().contains(where:{
                $0.id == runID && $0.state == "running" && $0.remoteHost == host &&
                $0.remotePID == job.pid && $0.remoteIdentity == job.identity
            }) else { throw ResourceError("The tracked run changed. Refresh before trying again.") }
        }
        let script = #"""
import subprocess
command=r"""
$ErrorActionPreference='Stop'
try {
    $p=[Diagnostics.Process]::GetProcessById(\#(job.pid))
    $handle=$p.Handle
    $row=Get-CimInstance Win32_Process -Filter "ProcessId=\#(job.pid)"
    if (!$row -or $row.CreationDate.ToUniversalTime().Ticks -ne \#(ticks) -or $p.HasExited) { 'changed'; exit }
    $me=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $owner=Invoke-CimMethod -InputObject $row -MethodName GetOwnerSid
    if ($owner.Sid -ne $me -or $p.SessionId -eq 0 -or $p.SessionId -ne (Get-Process -Id $PID).SessionId) { 'owner'; exit }
    if ($p.ProcessName -in @('winlogon','csrss','lsass','explorer','dwm','services','svchost','vmwp','vmmemWSL','wsl','wslhost','conhost','sshd','sihost','wininit','smss')) { 'protected'; exit }
    if ($p.HasExited) { 'changed'; exit }
    switch ('\#(action.rawValue)') {
        'verify' {}
        'lower'  { $p.PriorityClass='BelowNormal' }
        'normal' { $p.PriorityClass='Normal' }
        'close'  { if (!$p.CloseMainWindow()) { 'no-window'; exit } }
        'endRun' {
            if ($p.ProcessName -notin @('python','python3','pythonw','torchrun','julia','Rscript')) { 'protected'; exit }
            $p.Kill()
            if (!$p.WaitForExit(2000)) { 'unknown'; exit }
        }
        default { 'protected'; exit }
    }
    'ok'
} catch { 'denied' }
"""
ps='/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe'
out=subprocess.check_output([ps,'-NoProfile','-NonInteractive','-Command',command],
    stdin=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=8)
print(out.decode('ascii',errors='replace').strip())
"""#
        let result = try execute(host,script:script)
        switch String(decoding:result,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines) {
        case "ok": return
        case "changed": throw ResourceError("Process exited or PID changed. Refresh the list.")
        case "owner": throw ResourceError("Only processes in your own Windows user session can be managed.")
        case "no-window": throw ResourceError("This process has no window that accepts a close request.")
        case "protected": throw ResourceError("This action is unavailable for that process.")
        default: throw ResourceError("Windows could not confirm the action. Refresh to check the process.")
        }
    }
}
