#include <CoreFoundation/CoreFoundation.h>
#include "Metrics.h"
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <sys/sysctl.h>
#include <libproc.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static bool stats(int flavor, void *buffer, mach_msg_type_number_t count) {
    mach_port_t host = mach_host_self();
    int result = host_statistics64(host, flavor, buffer, &count);
    mach_port_deallocate(mach_task_self(), host);
    return result == KERN_SUCCESS;
}

bool read_ticks(Ticks *out) {
    host_cpu_load_info_data_t cpu;
    if (!stats(HOST_CPU_LOAD_INFO, &cpu, HOST_CPU_LOAD_INFO_COUNT)) return false;
    *out = (Ticks){cpu.cpu_ticks[CPU_STATE_USER], cpu.cpu_ticks[CPU_STATE_SYSTEM],
                   cpu.cpu_ticks[CPU_STATE_NICE], cpu.cpu_ticks[CPU_STATE_IDLE]};
    return true;
}

double read_memory(void) {
    vm_statistics64_data_t vm;
    uint64_t total;
    size_t size = sizeof(total);
    if (!stats(HOST_VM_INFO64, &vm, HOST_VM_INFO64_COUNT) ||
        sysctlbyname("hw.memsize", &total, &size, NULL, 0) || !total) return -1;
    double pages = (double)vm.internal_page_count - vm.purgeable_count +
                   vm.wire_count + vm.compressor_page_count;
    return pages * vm_kernel_page_size / total;
}

double read_swap(void) {
    struct xsw_usage swap;
    size_t size = sizeof(swap);
    return sysctlbyname("vm.swapusage", &swap, &size, NULL, 0) ? -1 : (double)swap.xsu_used;
}

double read_gpu(void) {
    io_iterator_t devices;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"),
                                     &devices) != KERN_SUCCESS) return -1;
    double peak = -1;
    io_service_t device;
    while ((device = IOIteratorNext(devices))) {
        CFTypeRef data = IORegistryEntryCreateCFProperty(device, CFSTR("PerformanceStatistics"), NULL, 0);
        if (data && CFGetTypeID(data) == CFDictionaryGetTypeID()) {
            CFNumberRef value = CFDictionaryGetValue(data, CFSTR("Device Utilization %"));
            double percent;
            if (value && CFGetTypeID(value) == CFNumberGetTypeID() &&
                CFNumberGetValue(value, kCFNumberDoubleType, &percent) &&
                percent >= 0 && percent <= 100 && percent / 100 > peak)
                peak = percent / 100;
        }
        if (data) CFRelease(data);
        IOObjectRelease(device);
    }
    IOObjectRelease(devices);
    return peak;
}

void read_tasks(bool detailed, task_callback callback, void *context) {
    int capacity = proc_listallpids(NULL, 0) + 128;
    pid_t *ids = calloc(capacity, sizeof(pid_t));
    if (!ids) return;
    int count = proc_listallpids(ids, capacity * sizeof(pid_t));
    for (int i = 0; i < count && i < capacity; i++) {
        char path[PROC_PIDPATHINFO_MAXSIZE];
        struct rusage_info_v2 usage;
        if (ids[i] <= 0) continue;
        if (proc_pidpath(ids[i], path, sizeof(path)) <= 0) {
            if (!detailed || proc_name(ids[i], path, sizeof(path)) <= 0) continue;
        }
        if (!detailed && !strstr(path, ".app/")) continue;
        if (proc_pid_rusage(ids[i], RUSAGE_INFO_V2, (rusage_info_t *)&usage)) {
            if (detailed) callback(path, ids[i], 0, UINT64_MAX, 0, context);
            continue;
        }
        callback(path, ids[i], usage.ri_proc_start_abstime, usage.ri_phys_footprint,
                 usage.ri_user_time + usage.ri_system_time, context);
    }
    free(ids);
}

bool task_identity(int pid, uint64_t *start) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) ||
        info.pbi_uid != geteuid() || info.pbi_ruid != getuid()) return false;
    struct rusage_info_v2 usage;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&usage)) return false;
    *start = usage.ri_proc_start_abstime;
    return true;
}

double task_started_at(int pid, uint64_t expected) {
    struct proc_bsdinfo info;
    uint64_t current;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) ||
        !task_identity(pid, &current) || expected != current) return 0;
    return info.pbi_start_tvsec + info.pbi_start_tvusec / 1000000.0;
}
