#ifndef CCOVE_H
#define CCOVE_H

/*
 * CCove
 *
 * Minimal, allocation-free atomic primitives for the Cove lock-free
 * SPSC ring buffer. Implemented with clang/GCC __atomic builtins so they
 * operate on plain, naturally aligned int64_t storage that Swift allocates
 * (UnsafeMutablePointer<Int64>). All functions are static inline: no call
 * overhead, no locks, no heap, safe on a real-time audio thread.
 *
 * Also exposes a few Mach macros that the Swift Clang importer cannot import
 * (function-like macros / sizeof-based constants), and mach_task_self()
 * without touching the global `mach_task_self_` variable, which Swift 6
 * strict concurrency flags as shared mutable state.
 */

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

static inline int64_t cove_atomic_load_acquire(const int64_t *ptr) {
    return __atomic_load_n(ptr, __ATOMIC_ACQUIRE);
}

static inline int64_t cove_atomic_load_relaxed(const int64_t *ptr) {
    return __atomic_load_n(ptr, __ATOMIC_RELAXED);
}

static inline void cove_atomic_store_release(int64_t *ptr, int64_t value) {
    __atomic_store_n(ptr, value, __ATOMIC_RELEASE);
}

static inline void cove_atomic_store_relaxed(int64_t *ptr, int64_t value) {
    __atomic_store_n(ptr, value, __ATOMIC_RELAXED);
}

static inline int64_t cove_atomic_fetch_add_relaxed(int64_t *ptr, int64_t delta) {
    return __atomic_fetch_add(ptr, delta, __ATOMIC_RELAXED);
}

static inline int64_t cove_atomic_exchange_acq_rel(int64_t *ptr, int64_t value) {
    return __atomic_exchange_n(ptr, value, __ATOMIC_ACQ_REL);
}

/* Returns 1; used by tests to prove the C module links. */
int32_t cove_atomics_abi_version(void);

#ifdef __APPLE__
#include <mach/mach.h>

static inline mach_port_t cove_mach_task_self(void) {
    return mach_task_self();
}

static inline mach_msg_type_number_t cove_host_vm_info64_count(void) {
    return HOST_VM_INFO64_COUNT;
}

static inline mach_msg_type_number_t cove_task_vm_info_count(void) {
    return TASK_VM_INFO_COUNT;
}

static inline uint64_t cove_vm_kernel_page_size(void) {
    return (uint64_t)vm_kernel_page_size;
}
#endif /* __APPLE__ */


/* ---------------------------------------------------------------------------
 * Process statistics (allocation-free, caller-provided buffers).
 * ------------------------------------------------------------------------ */

/* CPU time (user + system) consumed by the calling process, in nanoseconds.
 * Portable (getrusage). Returns 0 on success, -1 on failure. */
int cove_self_cpu_time_ns(uint64_t *out_nanoseconds);

/* Monotonic wall clock in nanoseconds (CLOCK_MONOTONIC / mach continuous). */
uint64_t cove_monotonic_ns(void);

#ifdef __APPLE__
/* Fills `buffer` with up to `capacity` pids of all running processes.
 * Returns the number written (0 on failure). */
int32_t cove_proc_list_pids(int32_t *buffer, int32_t capacity);

/* CPU time (user + system, converted from Mach absolute units to ns) and
 * physical footprint (bytes, same metric as Activity Monitor's "Memory")
 * of `pid`. Returns 0 on success or an errno value (EPERM for processes
 * owned by other users, ESRCH if the process exited). */
int32_t cove_proc_usage(int32_t pid, uint64_t *out_cpu_ns, uint64_t *out_footprint);

/* Executable path of `pid` (NUL-terminated, truncated to `size`).
 * Returns the path length, or 0 on failure. */
int32_t cove_proc_path(int32_t pid, char *buffer, int32_t size);

/* Short process name (fallback when the path is unavailable). */
int32_t cove_proc_name(int32_t pid, char *buffer, int32_t size);
#endif /* __APPLE__ */

#ifdef __cplusplus
}
#endif

#endif /* CCOVE_H */
