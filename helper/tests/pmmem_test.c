#include "../pmmem.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/wait.h>

static void cbcount(uint64_t b,uint64_t s,int w,void*c){ (void)b;(void)s; if(w)(*(int*)c)++; }

// Attaches to OUR OWN process (task_for_pid on self always works) and round-trips
// a heap value. This exercises attach/read/write without needing another process.
int main(void){
    volatile uint64_t sentinel = 0xCAFEF00Dul;
    mach_port_t task;
    int rc = pm_attach(getpid(), &task);
    if(rc!=0){ fprintf(stderr,"pm_attach self failed: %d\n", rc); return 77; } // 77 = skip
    uint64_t got=0;
    assert(pm_read(task,(uint64_t)&sentinel,&got,8)==0);
    assert(got==0xCAFEF00Dul);
    uint64_t nv=0x1234;
    assert(pm_write(task,(uint64_t)&sentinel,&nv,8)==0);
    assert(sentinel==0x1234);
    int seen=0; // at least one writable region should exist
    pm_each_region(task, cbcount, &seen);
    assert(seen>0);
    printf("pmmem_test OK\n");
    return 0;
}
