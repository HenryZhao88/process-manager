/*
 * pmhelper — tiny setuid-root helper for ProcessManager.
 *
 * The GUI app runs as the normal user (macOS forbids setuid GUI apps). This
 * plain CLI binary IS allowed to be setuid-root, so the GUI shells out to it for
 * operations that need root. Installed via: chown root:wheel + chmod 4755.
 *
 * Kept in C (no Swift runtime) so it is safe under the dynamic linker's
 * setuid "secure mode".
 *
 * Personal-tool scope: this performs no caller authentication. Because it is
 * setuid-root and will act on any PID, any local user who can execute it can
 * kill any process. Acceptable for a single-user machine; do NOT ship this
 * pattern in a multi-user or distributed context.
 *
 * Commands (extensible — memory read/write will be added for the editor slice):
 *   pmhelper kill <pid> <signal>
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include "pmsession.h"

static int do_kill(int argc, char **argv) {
    if (argc != 4) {
        fprintf(stderr, "usage: pmhelper kill <pid> <signal>\n");
        return 2;
    }
    long pid = strtol(argv[2], NULL, 10);
    long sig = strtol(argv[3], NULL, 10);
    if (pid <= 0 || sig <= 0 || sig >= 32) {
        fprintf(stderr, "pmhelper: invalid pid or signal\n");
        return 2;
    }
    /* Become fully root so kill() applies to any process. */
    if (setuid(0) != 0) {
        fprintf(stderr, "pmhelper: not running as root (setuid bit not set?)\n");
        return 3;
    }
    if (kill((pid_t)pid, (int)sig) != 0) {
        perror("pmhelper: kill");
        return 1;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && strcmp(argv[1], "kill") == 0) {
        return do_kill(argc, argv);
    }
    if(argc==3 && strcmp(argv[1],"mem")==0){
        if(setuid(0)!=0){ fprintf(stderr,"ERR notroot\n"); return 3; }
        pid_t pid=(pid_t)strtol(argv[2],0,10);
        mach_port_t task;
        if(pm_attach(pid,&task)!=0){ printf("ERR attach\n"); fflush(stdout); return 4; }
        printf("OK attached\n"); fflush(stdout);
        pm_session s; pm_session_init(&s, task);
        char *line=NULL; size_t cap=0;
        while(getline(&line,&cap,stdin)>0){
            line[strcspn(line,"\n")]=0;
            if(pm_handle_line(&s, line, stdout)) break;
            fflush(stdout);
        }
        free(line); return 0;
    }
    fprintf(stderr, "usage: pmhelper kill <pid> <signal>\n");
    return 2;
}
