#include "CProcBridge.h"
#include <libproc.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <sys/proc_info.h>
#include <string.h>
#include <errno.h>

/* csops and its flags live in the private <sys/codesign.h>; declare what we use. */
extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);
#define PM_CS_OPS_STATUS      0
#define PM_CS_PLATFORM_BINARY 0x04000000u  /* Apple platform binary */
#define PM_CS_RUNTIME         0x00010000u  /* hardened runtime */
#define PM_CS_GET_TASK_ALLOW  0x00000004u  /* debuggable (get-task-allow) */

static mach_timebase_info_data_t pm_timebase;
static pthread_once_t pm_timebase_once = PTHREAD_ONCE_INIT;

static void pm_init_timebase(void) {
    mach_timebase_info(&pm_timebase);
}

/* proc_taskinfo CPU totals use Mach absolute-time ticks. Convert at the bridge
   boundary so the exported cpu_ns field honors its nanosecond contract. */
static uint64_t pm_ticks_to_nanos(uint64_t ticks) {
    pthread_once(&pm_timebase_once, pm_init_timebase);
    if (pm_timebase.denom == 0) return ticks;

    /* Split the calculation so long-lived processes do not overflow during
       ticks * numer before the division. */
    uint64_t whole = ticks / pm_timebase.denom;
    uint64_t remainder = ticks % pm_timebase.denom;
    return whole * pm_timebase.numer
         + (remainder * pm_timebase.numer) / pm_timebase.denom;
}

/* With SIP on + the root helper, task_for_pid succeeds unless the target is a
   platform binary or uses the hardened runtime — unless it carries
   get-task-allow (e.g. a debug build). csops(CS_OPS_STATUS) works for any pid
   without privileges, so we can determine this cheaply for every process. */
/* Reads the code-signing status flags for a pid (0 if unreadable) and computes
   whether task_for_pid can attach. */
static uint32_t pm_cs_flags(pid_t pid) {
    uint32_t f = 0;
    if (csops(pid, PM_CS_OPS_STATUS, &f, sizeof(f)) != 0) return 0;
    return f;
}
static uint32_t pm_attachable_from_flags(uint32_t f) {
    if (f == 0) return 0; /* couldn't read -> treat as not attachable */
    if (f & PM_CS_GET_TASK_ALLOW) return 1;
    return ((f & PM_CS_PLATFORM_BINARY) == 0 && (f & PM_CS_RUNTIME) == 0) ? 1 : 0;
}

int pm_list_pids(pid_t *buf, int cap) {
    int bytes = proc_listpids(PROC_ALL_PIDS, 0, buf, cap * (int)sizeof(pid_t));
    if (bytes <= 0) return -1;
    return bytes / (int)sizeof(pid_t);
}

int pm_proc_info(pid_t pid, pm_proc_t *out) {
    struct proc_bsdinfo bsd;
    int r = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, PROC_PIDTBSDINFO_SIZE);
    if (r != PROC_PIDTBSDINFO_SIZE) return -1;

    memset(out, 0, sizeof(*out));
    out->pid = pid;
    out->ppid = bsd.pbi_ppid;
    out->uid = bsd.pbi_uid;
    out->status = bsd.pbi_status;
    out->start_sec = bsd.pbi_start_tvsec;
    out->start_usec = bsd.pbi_start_tvusec;
    strncpy(out->name, bsd.pbi_name[0] ? bsd.pbi_name : bsd.pbi_comm, sizeof(out->name) - 1);

    struct proc_taskinfo task;
    if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, PROC_PIDTASKINFO_SIZE) == PROC_PIDTASKINFO_SIZE) {
        out->cpu_ns = pm_ticks_to_nanos(task.pti_total_user + task.pti_total_system);
        out->resident_bytes = task.pti_resident_size;
        out->thread_count = task.pti_threadnum;
        out->task_info_ok = 1;
    } else {
        out->task_info_ok = 0; /* another user's process, or it exited: stats unavailable */
    }

    out->cs_flags = pm_cs_flags(pid);
    out->attachable = pm_attachable_from_flags(out->cs_flags);

    char pathbuf[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, pathbuf, sizeof(pathbuf)) > 0) {
        strncpy(out->path, pathbuf, sizeof(out->path) - 1);
    }
    return 0;
}
