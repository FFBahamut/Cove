/* clock_gettime/CLOCK_MONOTONIC need POSIX visibility under strict C modes on
 * non-Apple libcs. Never defined on Darwin: it would hide Mach/libproc APIs. */
#if !defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif

#include "CCove.h"

#include <errno.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/time.h>
#include <time.h>

#ifdef __APPLE__
#include <libproc.h>
#include <mach/mach_time.h>
#include <sys/proc_info.h>
#endif

int32_t cove_atomics_abi_version(void) {
    return 1;
}

int cove_self_cpu_time_ns(uint64_t *out_nanoseconds) {
    if (out_nanoseconds == NULL) {
        return -1;
    }
    struct rusage usage;
    if (getrusage(RUSAGE_SELF, &usage) != 0) {
        return -1;
    }
    uint64_t user = (uint64_t)usage.ru_utime.tv_sec * 1000000000ULL + (uint64_t)usage.ru_utime.tv_usec * 1000ULL;
    uint64_t system = (uint64_t)usage.ru_stime.tv_sec * 1000000000ULL + (uint64_t)usage.ru_stime.tv_usec * 1000ULL;
    *out_nanoseconds = user + system;
    return 0;
}

uint64_t cove_monotonic_ns(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0;
    }
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

#ifdef __APPLE__

/* Mach absolute time -> ns. Intel: 1/1. Apple Silicon: 125/3. The timebase
 * is constant for the life of the process; computing it on every call is a
 * trivial commpage read, so no shared mutable cache is needed. */
static uint64_t cove_mach_to_ns(uint64_t ticks) {
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || timebase.denom == 0) {
        return ticks;
    }
    if (timebase.numer == timebase.denom) {
        return ticks;
    }
    /* Split to avoid 64-bit overflow for very large tick counts. */
    uint64_t whole = ticks / timebase.denom;
    uint64_t remainder = ticks % timebase.denom;
    return whole * timebase.numer + (remainder * timebase.numer) / timebase.denom;
}

int32_t cove_proc_list_pids(int32_t *buffer, int32_t capacity) {
    if (buffer == NULL || capacity <= 0) {
        return 0;
    }
    int count = proc_listallpids(buffer, capacity * (int)sizeof(int32_t));
    if (count <= 0) {
        return 0;
    }
    return count > capacity ? capacity : (int32_t)count;
}

int32_t cove_proc_usage(int32_t pid, uint64_t *out_cpu_ns, uint64_t *out_footprint) {
    if (out_cpu_ns == NULL || out_footprint == NULL || pid <= 0) {
        return EINVAL;
    }
    struct rusage_info_v2 info;
    memset(&info, 0, sizeof(info));
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&info) != 0) {
        return errno != 0 ? errno : EPERM;
    }
    *out_cpu_ns = cove_mach_to_ns(info.ri_user_time + info.ri_system_time);
    *out_footprint = info.ri_phys_footprint;
    return 0;
}

int32_t cove_proc_path(int32_t pid, char *buffer, int32_t size) {
    if (buffer == NULL || size <= 1) {
        return 0;
    }
    buffer[0] = '\0';
    int length = proc_pidpath(pid, buffer, (uint32_t)size);
    if (length <= 0) {
        buffer[0] = '\0';
        return 0;
    }
    if (length >= size) {
        length = size - 1;
    }
    buffer[length] = '\0';
    return (int32_t)length;
}

int32_t cove_proc_name(int32_t pid, char *buffer, int32_t size) {
    if (buffer == NULL || size <= 1) {
        return 0;
    }
    buffer[0] = '\0';
    int length = proc_name(pid, buffer, (uint32_t)size);
    if (length <= 0) {
        buffer[0] = '\0';
        return 0;
    }
    if (length >= size) {
        length = size - 1;
    }
    buffer[length] = '\0';
    return (int32_t)length;
}

#endif /* __APPLE__ */
