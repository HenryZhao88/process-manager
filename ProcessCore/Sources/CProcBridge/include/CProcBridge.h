#ifndef CPROCBRIDGE_H
#define CPROCBRIDGE_H
#include <sys/types.h>
#include <stdint.h>

typedef struct {
    pid_t   pid;
    pid_t   ppid;
    uint32_t uid;
    uint32_t status;
    uint64_t start_sec;
    uint64_t start_usec;
    uint64_t cpu_ns;
    uint64_t resident_bytes;
    uint32_t thread_count;
    uint32_t task_info_ok;   /* 1 if cpu/memory/threads are valid; 0 if PROC_PIDTASKINFO was denied (e.g. EPERM on another user's process) */
    uint32_t attachable;     /* 1 if task_for_pid can attach with SIP on + root helper (not platform/hardened, or get-task-allow); 0 otherwise */
    uint32_t cs_flags;       /* raw code-signing status flags (csops CS_OPS_STATUS); 0 if unreadable */
    char    name[256];
    char    path[1024];
} pm_proc_t;

int pm_list_pids(pid_t *buf, int cap);
int pm_proc_info(pid_t pid, pm_proc_t *out);

#endif
