/*
 * Read-only, out-of-process counters of one process: no task port, no memory
 * reads, no suspension. Adapted from Recall's scripts/process_probe.c
 * (https://github.com/AsherJN/recall, commit 9ded771), Copyright 2026 Joshua
 * Asher Nelson, under the Apache License, Version 2.0; see NOTICE and
 * LICENSE-Apache-2.0 beside this file.
 */
#include <errno.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>

/* A flat array of uint64 keeps SDK structure layouts out of Python. */
#define FIELDS(X) \
  X(unix_us) X(monotonic_ns) X(query_duration_ns) X(start_abstime) \
  X(user_ns) X(system_ns) X(resident_bytes) X(footprint_bytes) \
  X(pageins) X(disk_read_bytes) X(disk_write_bytes) X(runnable_ns) \
  X(faults) X(cow_faults) X(context_switches) X(threads) X(running_threads) \
  X(vm_error) X(vm_page_bytes) X(vm_compressions) X(vm_decompressions) \
  X(vm_swapins) X(vm_swapouts) X(cpu_error) X(cpu_user_ticks) \
  X(cpu_system_ticks) X(cpu_idle_ticks) X(cpu_nice_ticks)
#define ENUM(name) name,
enum { FIELDS(ENUM) FIELD_COUNT };
#undef ENUM
#define NAME(name) #name ","
const char *probe_fields(void) { return FIELDS(NAME); }
#undef NAME

int probe_sample(int pid, uint64_t *out, uint32_t count) {
  if (!out || count != FIELD_COUNT || pid <= 0) return EINVAL;
  memset(out, 0, count * sizeof(*out));
  uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  struct timespec utc;
  clock_gettime(CLOCK_REALTIME, &utc);
  out[unix_us] = (uint64_t)utc.tv_sec * 1000000 + utc.tv_nsec / 1000;
  out[monotonic_ns] = began;
  struct rusage_info_v4 usage;
  struct proc_taskinfo task;
  if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&usage)) return errno ? errno : EIO;
  if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, sizeof(task)) != sizeof(task)) return errno ? errno : EIO;
  out[start_abstime] = usage.ri_proc_start_abstime;
  /* The kernel reports these times in Mach ticks, not nanoseconds, on Apple silicon. */
  mach_timebase_info_data_t tb;
  if (mach_timebase_info(&tb) != KERN_SUCCESS || !tb.denom) return EIO;
  out[user_ns] = (__uint128_t)usage.ri_user_time * tb.numer / tb.denom;
  out[system_ns] = (__uint128_t)usage.ri_system_time * tb.numer / tb.denom;
  out[resident_bytes] = usage.ri_resident_size;
  out[footprint_bytes] = usage.ri_phys_footprint;
  out[pageins] = usage.ri_pageins;
  out[disk_read_bytes] = usage.ri_diskio_bytesread;
  out[disk_write_bytes] = usage.ri_diskio_byteswritten;
  /* Time runnable, running included, summed over all threads. */
  out[runnable_ns] = (__uint128_t)usage.ri_runnable_time * tb.numer / tb.denom;
  out[faults] = (uint32_t)task.pti_faults;
  out[cow_faults] = (uint32_t)task.pti_cow_faults;
  out[context_switches] = (uint32_t)task.pti_csw;
  out[threads] = task.pti_threadnum;
  out[running_threads] = task.pti_numrunning;

  mach_port_t host = mach_host_self();
  vm_statistics64_data_t vm;
  mach_msg_type_number_t n = HOST_VM_INFO64_COUNT;
  out[vm_error] = host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &n);
  if (!out[vm_error]) {
    out[vm_page_bytes] = vm_kernel_page_size;
    out[vm_compressions] = vm.compressions;
    out[vm_decompressions] = vm.decompressions;
    out[vm_swapins] = vm.swapins;
    out[vm_swapouts] = vm.swapouts;
  }
  host_cpu_load_info_data_t cpu;
  n = HOST_CPU_LOAD_INFO_COUNT;
  out[cpu_error] = host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&cpu, &n);
  if (!out[cpu_error]) {
    out[cpu_user_ticks] = cpu.cpu_ticks[CPU_STATE_USER];
    out[cpu_system_ticks] = cpu.cpu_ticks[CPU_STATE_SYSTEM];
    out[cpu_idle_ticks] = cpu.cpu_ticks[CPU_STATE_IDLE];
    out[cpu_nice_ticks] = cpu.cpu_ticks[CPU_STATE_NICE];
  }
  mach_port_deallocate(mach_task_self(), host);
  out[query_duration_ns] = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began;
  return 0;
}

/*
 * CPU time of every process (added for cs2metal): fills pids[] and cpu_ns[] for
 * up to max processes and returns how many, or -1. With two readings a caller
 * names the processes that used the host's processors meanwhile.
 */
int probe_all_cpu(int32_t *pids, uint64_t *cpu_ns, int max) {
  if (!pids || !cpu_ns || max <= 0) return -1;
  int n = proc_listallpids(pids, max * (int)sizeof(int32_t));
  if (n <= 0) return -1;
  if (n > max) n = max;
  mach_timebase_info_data_t tb;
  if (mach_timebase_info(&tb) != KERN_SUCCESS || !tb.denom) return -1;
  for (int i = 0; i < n; i++) {
    struct rusage_info_v4 usage;
    cpu_ns[i] = 0;
    if (!proc_pid_rusage(pids[i], RUSAGE_INFO_V4, (rusage_info_t *)&usage))
      cpu_ns[i] = (uint64_t)((__uint128_t)(usage.ri_user_time + usage.ri_system_time) * tb.numer / tb.denom);
  }
  return n;
}

/* The short name of a process, or an empty string. */
int probe_name(int pid, char *out, uint32_t size) {
  if (!out || !size) return -1;
  out[0] = 0;
  return proc_name(pid, out, size) > 0 ? 0 : -1;
}
