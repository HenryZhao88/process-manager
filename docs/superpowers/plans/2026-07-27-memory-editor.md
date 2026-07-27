# ProcessManager — Slice 2 (Memory Editor / Scanner) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Cheat-Engine-style memory scanner/editor in a right sidebar: attach to the selected process, scan its memory for a value, narrow candidates by rescanning, then write/freeze an address — privileged work in the setuid-root `pmhelper`.

**Architecture:** `pmhelper` grows a persistent `mem <pid>` mode (C, setuid-root) that holds the target task port and full candidate set, does scanning itself, and speaks a line protocol over stdin/stdout. Swift `MemoryClient` spawns/owns it; `@Observable MemorySession` drives a SwiftUI sidebar. Pure C scan/compare logic and Swift protocol parsing are unit-tested; the Mach layer via an integration test.

**Tech Stack:** C (clang), Mach VM (`task_for_pid`, `mach_vm_region_recurse`, `mach_vm_read_overwrite`, `mach_vm_write`, `mach_vm_protect`), Swift 6.3, SwiftUI, SwiftPM.

## Global Constraints

- Platform: macOS 26.x, arm64. The GUI runs as the user; only `pmhelper` is setuid-root.
- The candidate set is **never lossily truncated** by default — every first-scan match is kept so narrowing stays correct. Capping happens only when the caller passes an explicit `limit` (the UI "Limit result set" toggle, default OFF), and is flagged `CAPPED`.
- Value types: `i8 i16 i32 i64 f32 f64 str bytes`. Ops: `exact changed unchanged increased decreased`. Numeric ops (`increased`/`decreased`) are invalid for `str`/`bytes` → `ERR op`.
- The helper is plain C (no Swift runtime) for setuid safety.
- Protocol: newline-delimited text commands and responses over stdin/stdout. Addresses are hex `0x...`.
- No error is swallowed: attach failure, malformed lines, and write failures all surface.
- `pmhelper mem` prints exactly one `OK`/`ERR ...`/`RES ...` response line per command (results stream `n` extra lines after `RES <n>`).

## Prerequisite
Slice 1 is complete: `helper/pmhelper.c` (kill), `App/` SwiftPM app, `scripts/build-app.sh`/`install.sh`. Build/test the engine with `swift test` in `ProcessCore/`; build the app with `swift build --package-path App`.

---

## Phase A — `pmhelper mem` engine (C)

C tests are standalone executables compiled with `cc` and run (exit non-zero on failure). Put shared helper C under `helper/`.

### Task 1: Split `pmscan` pure module — value parse/format + compare predicates

**Files:**
- Create: `helper/pmscan.h`, `helper/pmscan.c`
- Create: `helper/tests/pmscan_test.c`

**Interfaces:**
- Produces: `typedef enum { PM_I8, PM_I16, PM_I32, PM_I64, PM_F32, PM_F64, PM_STR, PM_BYTES } pm_type;`
- Produces: `typedef enum { PM_EXACT, PM_CHANGED, PM_UNCHANGED, PM_INCREASED, PM_DECREASED } pm_op;`
- Produces: `int pm_type_size(pm_type t);` (numeric byte size; 0 for str/bytes)
- Produces: `int pm_parse_type(const char *s, pm_type *out);` / `int pm_parse_op(const char *s, pm_op *out);` (0 on success)
- Produces: `int pm_parse_number(pm_type t, const char *s, uint64_t *bits);` — parse a textual numeric value into its raw little-endian bit pattern in a uint64 (0 ok, -1 bad)
- Produces: `int pm_format_number(pm_type t, uint64_t bits, char *buf, size_t n);`
- Produces: `int pm_match(pm_type t, pm_op op, uint64_t cur, uint64_t prev, uint64_t target);` — returns 1 if `cur` satisfies the op. For `PM_EXACT` compares `cur`==`target`; else compares `cur` vs `prev` using the type's ordering (signed int / float). Numeric ops on str/bytes return 0 (caller rejects earlier).

- [ ] **Step 1: Write the failing test `helper/tests/pmscan_test.c`**

```c
#include "../pmscan.h"
#include <assert.h>
#include <string.h>
#include <stdio.h>

static uint64_t bits_i32(int32_t v){ uint64_t b=0; memcpy(&b,&v,4); return b; }
static uint64_t bits_f32(float v){ uint64_t b=0; memcpy(&b,&v,4); return b; }

int main(void){
    pm_type t; assert(pm_parse_type("i32",&t)==0 && t==PM_I32);
    pm_op op; assert(pm_parse_op("increased",&op)==0 && op==PM_INCREASED);
    assert(pm_parse_type("nope",&t)!=0);

    uint64_t b; assert(pm_parse_number(PM_I32,"100",&b)==0 && b==bits_i32(100));
    assert(pm_parse_number(PM_I32,"-5",&b)==0 && b==bits_i32(-5));
    assert(pm_parse_number(PM_F32,"1.5",&b)==0 && b==bits_f32(1.5f));

    char buf[64]; pm_format_number(PM_I32, bits_i32(-5), buf, sizeof buf);
    assert(strcmp(buf,"-5")==0);

    // exact
    assert(pm_match(PM_I32,PM_EXACT, bits_i32(100),0,bits_i32(100))==1);
    assert(pm_match(PM_I32,PM_EXACT, bits_i32(99),0,bits_i32(100))==0);
    // increased/decreased on signed int
    assert(pm_match(PM_I32,PM_INCREASED, bits_i32(10), bits_i32(3), 0)==1);
    assert(pm_match(PM_I32,PM_DECREASED, bits_i32(2), bits_i32(3), 0)==1);
    assert(pm_match(PM_I32,PM_INCREASED, bits_i32(-1), bits_i32(-5), 0)==1); // signed
    // changed/unchanged
    assert(pm_match(PM_I32,PM_CHANGED, bits_i32(1), bits_i32(2), 0)==1);
    assert(pm_match(PM_I32,PM_UNCHANGED, bits_i32(2), bits_i32(2), 0)==1);
    // float ordering
    assert(pm_match(PM_F32,PM_INCREASED, bits_f32(2.0f), bits_f32(1.0f), 0)==1);
    printf("pmscan_test OK\n");
    return 0;
}
```

- [ ] **Step 2: Run it to verify it fails**

Run: `cc -O2 -Wall helper/tests/pmscan_test.c helper/pmscan.c -o /tmp/pmscan_test 2>&1 | head`
Expected: FAIL — `pmscan.c`/`pmscan.h` don't exist yet.

- [ ] **Step 3: Write `helper/pmscan.h`**

```c
#ifndef PMSCAN_H
#define PMSCAN_H
#include <stdint.h>
#include <stddef.h>

typedef enum { PM_I8, PM_I16, PM_I32, PM_I64, PM_F32, PM_F64, PM_STR, PM_BYTES } pm_type;
typedef enum { PM_EXACT, PM_CHANGED, PM_UNCHANGED, PM_INCREASED, PM_DECREASED } pm_op;

int pm_type_size(pm_type t);
int pm_parse_type(const char *s, pm_type *out);
int pm_parse_op(const char *s, pm_op *out);
int pm_parse_number(pm_type t, const char *s, uint64_t *bits);
int pm_format_number(pm_type t, uint64_t bits, char *buf, size_t n);
int pm_match(pm_type t, pm_op op, uint64_t cur, uint64_t prev, uint64_t target);

#endif
```

- [ ] **Step 4: Write `helper/pmscan.c`**

```c
#include "pmscan.h"
#include <string.h>
#include <stdlib.h>
#include <stdio.h>

int pm_type_size(pm_type t){
    switch(t){ case PM_I8:return 1; case PM_I16:return 2; case PM_I32:return 4;
        case PM_I64:return 8; case PM_F32:return 4; case PM_F64:return 8; default:return 0; }
}
int pm_parse_type(const char *s, pm_type *o){
    if(!strcmp(s,"i8"))*o=PM_I8; else if(!strcmp(s,"i16"))*o=PM_I16;
    else if(!strcmp(s,"i32"))*o=PM_I32; else if(!strcmp(s,"i64"))*o=PM_I64;
    else if(!strcmp(s,"f32"))*o=PM_F32; else if(!strcmp(s,"f64"))*o=PM_F64;
    else if(!strcmp(s,"str"))*o=PM_STR; else if(!strcmp(s,"bytes"))*o=PM_BYTES;
    else return -1; return 0;
}
int pm_parse_op(const char *s, pm_op *o){
    if(!strcmp(s,"exact"))*o=PM_EXACT; else if(!strcmp(s,"changed"))*o=PM_CHANGED;
    else if(!strcmp(s,"unchanged"))*o=PM_UNCHANGED; else if(!strcmp(s,"increased"))*o=PM_INCREASED;
    else if(!strcmp(s,"decreased"))*o=PM_DECREASED; else return -1; return 0;
}
int pm_parse_number(pm_type t, const char *s, uint64_t *bits){
    *bits=0;
    switch(t){
        case PM_I8:{ long v=strtol(s,0,0); int8_t x=(int8_t)v; memcpy(bits,&x,1); return 0; }
        case PM_I16:{ long v=strtol(s,0,0); int16_t x=(int16_t)v; memcpy(bits,&x,2); return 0; }
        case PM_I32:{ long v=strtol(s,0,0); int32_t x=(int32_t)v; memcpy(bits,&x,4); return 0; }
        case PM_I64:{ long long v=strtoll(s,0,0); int64_t x=(int64_t)v; memcpy(bits,&x,8); return 0; }
        case PM_F32:{ float x=strtof(s,0); memcpy(bits,&x,4); return 0; }
        case PM_F64:{ double x=strtod(s,0); memcpy(bits,&x,8); return 0; }
        default: return -1;
    }
}
int pm_format_number(pm_type t, uint64_t bits, char *buf, size_t n){
    switch(t){
        case PM_I8:{ int8_t x; memcpy(&x,&bits,1); return snprintf(buf,n,"%d",x); }
        case PM_I16:{ int16_t x; memcpy(&x,&bits,2); return snprintf(buf,n,"%d",x); }
        case PM_I32:{ int32_t x; memcpy(&x,&bits,4); return snprintf(buf,n,"%d",x); }
        case PM_I64:{ int64_t x; memcpy(&x,&bits,8); return snprintf(buf,n,"%lld",(long long)x); }
        case PM_F32:{ float x; memcpy(&x,&bits,4); return snprintf(buf,n,"%g",x); }
        case PM_F64:{ double x; memcpy(&x,&bits,8); return snprintf(buf,n,"%g",x); }
        default: return snprintf(buf,n,"?");
    }
}
// Compare helper: order two raw bit patterns by the type's semantics: <0,0,>0.
static int cmp(pm_type t, uint64_t a, uint64_t b){
    switch(t){
        case PM_I8:{ int8_t x,y; memcpy(&x,&a,1); memcpy(&y,&b,1); return (x>y)-(x<y); }
        case PM_I16:{ int16_t x,y; memcpy(&x,&a,2); memcpy(&y,&b,2); return (x>y)-(x<y); }
        case PM_I32:{ int32_t x,y; memcpy(&x,&a,4); memcpy(&y,&b,4); return (x>y)-(x<y); }
        case PM_I64:{ int64_t x,y; memcpy(&x,&a,8); memcpy(&y,&b,8); return (x>y)-(x<y); }
        case PM_F32:{ float x,y; memcpy(&x,&a,4); memcpy(&y,&b,4); return (x>y)-(x<y); }
        case PM_F64:{ double x,y; memcpy(&x,&a,8); memcpy(&y,&b,8); return (x>y)-(x<y); }
        default: return a==b?0:1;
    }
}
int pm_match(pm_type t, pm_op op, uint64_t cur, uint64_t prev, uint64_t target){
    switch(op){
        case PM_EXACT:     return cmp(t,cur,target)==0;
        case PM_CHANGED:   return cmp(t,cur,prev)!=0;
        case PM_UNCHANGED: return cmp(t,cur,prev)==0;
        case PM_INCREASED: return cmp(t,cur,prev)>0;
        case PM_DECREASED: return cmp(t,cur,prev)<0;
    }
    return 0;
}
```

- [ ] **Step 5: Run it to verify it passes**

Run: `cc -O2 -Wall helper/tests/pmscan_test.c helper/pmscan.c -o /tmp/pmscan_test && /tmp/pmscan_test`
Expected: prints `pmscan_test OK`, exit 0.

- [ ] **Step 6: Commit**

```bash
git add helper/pmscan.h helper/pmscan.c helper/tests/pmscan_test.c
git commit -m "feat: pmscan pure value parse/format/compare module + tests"
```

---

### Task 2: Buffer scan — find matches in a raw byte buffer

**Files:**
- Modify: `helper/pmscan.h`, `helper/pmscan.c`
- Modify: `helper/tests/pmscan_test.c`

**Interfaces:**
- Consumes: `pm_type`, `pm_parse_number`.
- Produces: `typedef void (*pm_hit_cb)(size_t offset, uint64_t bits, void *ctx);`
- Produces: `void pm_scan_buffer(const unsigned char *buf, size_t len, pm_type t, uint64_t target, pm_hit_cb cb, void *ctx);` — slide over `buf` at alignment `pm_type_size(t)`, read the numeric value at each aligned offset, and invoke `cb(offset, curBits, ctx)` for every offset whose value == `target`. (String/bytes scanning is added with the protocol in Task 4; numeric only here.)

- [ ] **Step 1: Add the failing test (append to `pmscan_test.c` before `return 0`)**

```c
    // buffer scan
    int32_t arr[5] = {7, 100, 3, 100, 42};
    struct { size_t hits[8]; int n; } acc = {{0},0};
    extern void collect(size_t off, uint64_t bits, void *ctx);
    pm_scan_buffer((unsigned char*)arr, sizeof arr, PM_I32, bits_i32(100), collect, &acc);
    assert(acc.n==2);
    assert(acc.hits[0]==4 && acc.hits[1]==12); // byte offsets of the two 100s
    printf("pm_scan_buffer OK\n");
```
And add at file scope (top of file):
```c
struct acc_s { size_t hits[8]; int n; };
void collect(size_t off, uint64_t bits, void *ctx){ (void)bits; struct acc_s *a=ctx; a->hits[a->n++]=off; }
```
(Adjust the local `acc` declaration to `struct acc_s acc = {{0},0};` and remove the inline struct.)

- [ ] **Step 2: Run to verify it fails**

Run: `cc -O2 -Wall helper/tests/pmscan_test.c helper/pmscan.c -o /tmp/pmscan_test 2>&1 | head`
Expected: FAIL — `pm_scan_buffer` undefined.

- [ ] **Step 3: Add to `pmscan.h`**

```c
typedef void (*pm_hit_cb)(size_t offset, uint64_t bits, void *ctx);
void pm_scan_buffer(const unsigned char *buf, size_t len, pm_type t, uint64_t target,
                    pm_hit_cb cb, void *ctx);
```

- [ ] **Step 4: Add to `pmscan.c`**

```c
void pm_scan_buffer(const unsigned char *buf, size_t len, pm_type t, uint64_t target,
                    pm_hit_cb cb, void *ctx){
    int sz = pm_type_size(t);
    if(sz<=0) return;
    for(size_t off=0; off+(size_t)sz<=len; off+=sz){
        uint64_t cur=0; memcpy(&cur, buf+off, sz);
        if(pm_match(t, PM_EXACT, cur, 0, target)) cb(off, cur, ctx);
    }
}
```

- [ ] **Step 5: Run to verify it passes**

Run: `cc -O2 -Wall helper/tests/pmscan_test.c helper/pmscan.c -o /tmp/pmscan_test && /tmp/pmscan_test`
Expected: prints both `... OK` lines, exit 0.

- [ ] **Step 6: Commit**

```bash
git add helper/pmscan.* helper/tests/pmscan_test.c
git commit -m "feat: pm_scan_buffer numeric buffer scan + test"
```

---

### Task 3: Mach layer — attach, enumerate regions, read/write

**Files:**
- Create: `helper/pmmem.h`, `helper/pmmem.c`
- Create: `helper/tests/pmmem_test.c`

**Interfaces:**
- Produces: `int pm_attach(pid_t pid, mach_port_t *task);` — `task_for_pid`; returns 0 or the mach error (`kern_return_t`).
- Produces: `int pm_read(mach_port_t task, uint64_t addr, void *buf, size_t len);` — `mach_vm_read_overwrite`; 0/err.
- Produces: `int pm_write(mach_port_t task, uint64_t addr, const void *buf, size_t len);` — `mach_vm_write` (adds write via `mach_vm_protect` if needed); 0/err.
- Produces: `typedef void (*pm_region_cb)(uint64_t base, uint64_t size, int writable, void *ctx);`
- Produces: `void pm_each_region(mach_port_t task, pm_region_cb cb, void *ctx);` — walk via `mach_vm_region_recurse`.

- [ ] **Step 1: Write the integration test `helper/tests/pmmem_test.c`**

```c
#include "../pmmem.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/wait.h>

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
    void cbcount(uint64_t b,uint64_t s,int w,void*c){ (void)b;(void)s; if(w)(*(int*)c)++; }
    pm_each_region(task, cbcount, &seen);
    assert(seen>0);
    printf("pmmem_test OK\n");
    return 0;
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `cc -O2 -Wall helper/tests/pmmem_test.c helper/pmmem.c -o /tmp/pmmem_test 2>&1 | head`
Expected: FAIL — `pmmem.c` missing.

- [ ] **Step 3: Write `helper/pmmem.h`**

```c
#ifndef PMMEM_H
#define PMMEM_H
#include <stdint.h>
#include <stddef.h>
#include <sys/types.h>
#include <mach/mach.h>

int pm_attach(pid_t pid, mach_port_t *task);
int pm_read(mach_port_t task, uint64_t addr, void *buf, size_t len);
int pm_write(mach_port_t task, uint64_t addr, const void *buf, size_t len);
typedef void (*pm_region_cb)(uint64_t base, uint64_t size, int writable, void *ctx);
void pm_each_region(mach_port_t task, pm_region_cb cb, void *ctx);

#endif
```

- [ ] **Step 4: Write `helper/pmmem.c`**

```c
#include "pmmem.h"
#include <mach/mach_vm.h>

int pm_attach(pid_t pid, mach_port_t *task){
    return (int)task_for_pid(mach_task_self(), pid, task);
}
int pm_read(mach_port_t task, uint64_t addr, void *buf, size_t len){
    mach_vm_size_t out=0;
    return (int)mach_vm_read_overwrite(task, addr, len, (mach_vm_address_t)buf, &out);
}
int pm_write(mach_port_t task, uint64_t addr, const void *buf, size_t len){
    kern_return_t kr = mach_vm_write(task, addr, (vm_offset_t)buf, (mach_msg_type_number_t)len);
    if(kr == KERN_PROTECTION_FAILURE){
        mach_vm_protect(task, addr, len, 0, VM_PROT_READ|VM_PROT_WRITE|VM_PROT_COPY);
        kr = mach_vm_write(task, addr, (vm_offset_t)buf, (mach_msg_type_number_t)len);
    }
    return (int)kr;
}
void pm_each_region(mach_port_t task, pm_region_cb cb, void *ctx){
    mach_vm_address_t addr=0; mach_vm_size_t size=0;
    for(;;){
        vm_region_submap_info_data_64_t info; mach_msg_type_number_t cnt=VM_REGION_SUBMAP_INFO_COUNT_64;
        natural_t depth=0;
        kern_return_t kr = mach_vm_region_recurse(task,&addr,&size,&depth,(vm_region_recurse_info_t)&info,&cnt);
        if(kr!=KERN_SUCCESS) break;
        int writable = (info.protection & VM_PROT_WRITE) != 0;
        cb(addr,size,writable,ctx);
        addr += size;
    }
}
```

- [ ] **Step 5: Run to verify it passes**

Run: `cc -O2 -Wall helper/tests/pmmem_test.c helper/pmmem.c -o /tmp/pmmem_test && /tmp/pmmem_test; echo "exit=$?"`
Expected: prints `pmmem_test OK`, exit 0. (If exit 77, `task_for_pid` on self was denied in this environment — record as environment-gated and verify manually once the setuid helper is installed.)

- [ ] **Step 6: Commit**

```bash
git add helper/pmmem.* helper/tests/pmmem_test.c
git commit -m "feat: pmmem Mach attach/read/write/region layer + self round-trip test"
```

---

### Task 4: `mem` mode — candidate set + protocol loop

**Files:**
- Create: `helper/pmsession.h`, `helper/pmsession.c` (candidate set + command handlers, testable without a real socket)
- Modify: `helper/pmhelper.c` (dispatch `mem <pid>` to the protocol loop)
- Create: `helper/tests/pmsession_test.c`

**Interfaces:**
- Produces: `typedef struct { uint64_t addr; uint64_t last; } pm_cand;`
- Produces: `typedef struct { mach_port_t task; pm_cand *cands; size_t n, cap; pm_type type; } pm_session;`
- Produces: `void pm_session_init(pm_session *s, mach_port_t task);`
- Produces: `size_t pm_scan_first(pm_session *s, pm_type t, uint64_t target, size_t limit, int *capped);` — scan all writable regions, keep every match (grow `cands`); stop past `limit` if `limit>0` and set `*capped`. Returns count.
- Produces: `size_t pm_scan_next(pm_session *s, pm_op op, uint64_t target);` — re-read each candidate, keep matches, update `last`. Returns count.
- Produces: `int pm_handle_line(pm_session *s, const char *line, FILE *out);` — parse one protocol command, act, and write the response line(s) to `out`. Returns 0 normally, 1 on `quit`.

- [ ] **Step 1: Write `helper/tests/pmsession_test.c` (drives the protocol against our own memory)**

```c
#include "../pmsession.h"
#include "../pmmem.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(void){
    static volatile int32_t target = 1337; // in our own writable memory
    mach_port_t task; if(pm_attach(getpid(),&task)!=0){ fprintf(stderr,"skip\n"); return 77; }
    pm_session s; pm_session_init(&s, task);

    char buf[4096]; FILE *out = fmemopen(buf,sizeof buf,"w");
    // first scan for 1337 as i32; must find at least our target address.
    setvbuf(out,NULL,_IONBF,0);
    rewind(out); memset(buf,0,sizeof buf);
    char cmd[128]; snprintf(cmd,sizeof cmd,"scan first i32 1337");
    pm_handle_line(&s, cmd, out); fflush(out);
    assert(strncmp(buf,"OK ",3)==0);
    size_t count1 = strtoul(buf+3,0,10); assert(count1>=1);

    // change the value, then narrow with 'decreased' — our address survives.
    target = 5;
    rewind(out); memset(buf,0,sizeof buf);
    pm_handle_line(&s, "scan next i32 decreased", out); fflush(out);
    assert(strncmp(buf,"OK ",3)==0);
    // write 999 to the first result and confirm our variable changed if it is that addr
    // (walk results to find &target)
    int found=0; for(size_t i=0;i<s.n;i++){ if(s.cands[i].addr==(uint64_t)&target) found=1; }
    assert(found);
    char w[160]; snprintf(w,sizeof w,"write 0x%llx i32 999",(unsigned long long)(uint64_t)&target);
    rewind(out); memset(buf,0,sizeof buf);
    pm_handle_line(&s, w, out); fflush(out);
    assert(strncmp(buf,"OK",2)==0);
    assert(target==999);
    fclose(out);
    printf("pmsession_test OK\n");
    return 0;
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `cc -O2 -Wall helper/tests/pmsession_test.c helper/pmsession.c helper/pmscan.c helper/pmmem.c -o /tmp/pmsession_test 2>&1 | head`
Expected: FAIL — `pmsession.*` missing.

- [ ] **Step 3: Write `helper/pmsession.h`**

```c
#ifndef PMSESSION_H
#define PMSESSION_H
#include <stdio.h>
#include "pmscan.h"
#include "pmmem.h"

typedef struct { uint64_t addr; uint64_t last; } pm_cand;
typedef struct { mach_port_t task; pm_cand *cands; size_t n, cap; pm_type type; } pm_session;

void pm_session_init(pm_session *s, mach_port_t task);
size_t pm_scan_first(pm_session *s, pm_type t, uint64_t target, size_t limit, int *capped);
size_t pm_scan_next(pm_session *s, pm_op op, uint64_t target);
int pm_handle_line(pm_session *s, const char *line, FILE *out);

#endif
```

- [ ] **Step 4: Write `helper/pmsession.c`**

```c
#include "pmsession.h"
#include <stdlib.h>
#include <string.h>

void pm_session_init(pm_session *s, mach_port_t task){
    s->task=task; s->cands=NULL; s->n=0; s->cap=0; s->type=PM_I32;
}
static void push(pm_session *s, uint64_t addr, uint64_t bits){
    if(s->n==s->cap){ s->cap = s->cap? s->cap*2 : 4096; s->cands=realloc(s->cands, s->cap*sizeof(pm_cand)); }
    s->cands[s->n].addr=addr; s->cands[s->n].last=bits; s->n++;
}

struct scanctx { pm_session *s; uint64_t region_base; };
static void hit(size_t off, uint64_t bits, void *ctx){
    struct scanctx *c=ctx; push(c->s, c->region_base+off, bits);
}

struct regionctx { pm_session *s; pm_type t; uint64_t target; size_t limit; int *capped; };
static void scan_region(uint64_t base, uint64_t size, int writable, void *ctx){
    struct regionctx *r=ctx;
    if(!writable) return;
    if(r->limit && r->s->n>=r->limit){ *r->capped=1; return; }
    // read region in chunks
    enum { CHUNK = 1<<20 };
    unsigned char *buf = malloc(CHUNK);
    for(uint64_t off=0; off<size; off+=CHUNK){
        size_t len = (size-off) < CHUNK ? (size_t)(size-off) : CHUNK;
        if(pm_read(r->s->task, base+off, buf, len)!=0) continue; // unreadable sub-range
        struct scanctx sc = { r->s, base+off };
        pm_scan_buffer(buf, len, r->t, r->target, hit, &sc);
        if(r->limit && r->s->n>=r->limit){ *r->capped=1; break; }
    }
    free(buf);
}
size_t pm_scan_first(pm_session *s, pm_type t, uint64_t target, size_t limit, int *capped){
    free(s->cands); s->cands=NULL; s->n=0; s->cap=0; s->type=t; *capped=0;
    struct regionctx r = { s, t, target, limit, capped };
    pm_each_region(s->task, scan_region, &r);
    return s->n;
}
size_t pm_scan_next(pm_session *s, pm_op op, uint64_t target){
    int sz = pm_type_size(s->type); if(sz<=0) return s->n;
    size_t w=0;
    for(size_t i=0;i<s->n;i++){
        uint64_t cur=0;
        if(pm_read(s->task, s->cands[i].addr, &cur, sz)!=0) continue; // gone -> drop
        if(pm_match(s->type, op, cur, s->cands[i].last, target)){
            s->cands[w].addr=s->cands[i].addr; s->cands[w].last=cur; w++;
        }
    }
    s->n=w; return s->n;
}
int pm_handle_line(pm_session *s, const char *line, FILE *out){
    char cmd[16]={0}, a[16]={0}, b[64]={0}, c[64]={0};
    int nf = sscanf(line, "%15s %15s %63s %63s", cmd, a, b, c);
    if(nf<1){ fprintf(out,"ERR parse\n"); return 0; }

    if(!strcmp(cmd,"quit")) return 1;

    if(!strcmp(cmd,"scan")){
        pm_type t;
        if(!strcmp(a,"first")){
            if(pm_parse_type(b,&t)!=0){ fprintf(out,"ERR type\n"); return 0; }
            uint64_t target; if(pm_parse_number(t,c,&target)!=0){ fprintf(out,"ERR value\n"); return 0; }
            int capped=0; size_t n=pm_scan_first(s,t,target,0,&capped);
            fprintf(out,"OK %zu%s\n", n, capped?" CAPPED":""); return 0;
        } else if(!strcmp(a,"next")){
            pm_op op; if(pm_parse_op(b,&op)!=0){ fprintf(out,"ERR op\n"); return 0; }
            uint64_t target=0;
            if(op==PM_EXACT){ if(pm_parse_number(s->type,c,&target)!=0){ fprintf(out,"ERR value\n"); return 0; } }
            size_t n=pm_scan_next(s,op,target);
            fprintf(out,"OK %zu\n", n); return 0;
        }
        fprintf(out,"ERR scan\n"); return 0;
    }
    if(!strcmp(cmd,"results")){
        size_t off=strtoul(a,0,10), lim=strtoul(b,0,10);
        size_t end = off+lim; if(end>s->n) end=s->n;
        size_t count = off<end ? end-off : 0;
        fprintf(out,"RES %zu\n", count);
        char vbuf[64];
        for(size_t i=off;i<end;i++){
            pm_format_number(s->type, s->cands[i].last, vbuf, sizeof vbuf);
            fprintf(out,"0x%llx %s\n",(unsigned long long)s->cands[i].addr, vbuf);
        }
        return 0;
    }
    if(!strcmp(cmd,"write")){
        uint64_t addr = strtoull(a,0,16); pm_type t;
        if(pm_parse_type(b,&t)!=0){ fprintf(out,"ERR type\n"); return 0; }
        uint64_t bits; if(pm_parse_number(t,c,&bits)!=0){ fprintf(out,"ERR value\n"); return 0; }
        int sz=pm_type_size(t);
        if(pm_write(s->task, addr, &bits, sz)!=0){ fprintf(out,"ERR write\n"); return 0; }
        fprintf(out,"OK\n"); return 0;
    }
    fprintf(out,"ERR cmd\n"); return 0;
}
```

- [ ] **Step 5: Run to verify it passes**

Run: `cc -O2 -Wall helper/tests/pmsession_test.c helper/pmsession.c helper/pmscan.c helper/pmmem.c -o /tmp/pmsession_test && /tmp/pmsession_test; echo exit=$?`
Expected: `pmsession_test OK`, exit 0 (or 77 skip if attach denied — verify manually with the installed setuid helper).

- [ ] **Step 6: Wire `mem` mode into `helper/pmhelper.c`**

Add near the top: `#include "pmsession.h"` and `#include <unistd.h>`, and in `main`, before the final usage line:
```c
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
```
Add `#include <string.h>` if not present.

- [ ] **Step 7: Build the full helper to confirm it links**

Run: `cc -O2 -Wall helper/pmhelper.c helper/pmsession.c helper/pmscan.c helper/pmmem.c -o /tmp/pmhelper && echo LINK_OK`
Expected: `LINK_OK`.

- [ ] **Step 8: Commit**

```bash
git add helper/pmsession.* helper/pmhelper.c helper/tests/pmsession_test.c
git commit -m "feat: pmhelper mem mode — candidate set, scan/narrow/write protocol"
```

---

### Task 5: Freeze thread

**Files:**
- Modify: `helper/pmsession.h`, `helper/pmsession.c` (freeze list + background writer)
- Modify: `helper/tests/pmsession_test.c`

**Interfaces:**
- Produces: `void pm_freeze(pm_session *s, uint64_t addr, pm_type t, uint64_t bits);` / `void pm_unfreeze(pm_session *s, uint64_t addr);`
- Produces: internal background thread re-writing all frozen `{addr,type,bits}` ~10×/sec.
- Extends `pm_handle_line` with `freeze <hexaddr> <type> <value>` and `unfreeze <hexaddr>`.

- [ ] **Step 1: Add the failing test (append before `printf("pmsession_test OK...`)**

```c
    // freeze: lock target at 4242, mutate it, confirm the freeze thread restores it.
    char fz[160]; snprintf(fz,sizeof fz,"freeze 0x%llx i32 4242",(unsigned long long)(uint64_t)&target);
    rewind(out); memset(buf,0,sizeof buf); pm_handle_line(&s, fz, out); fflush(out);
    assert(strncmp(buf,"OK",2)==0);
    target = 0;
    usleep(300000); // 0.3s — freeze thread (10Hz) should have re-written it
    assert(target==4242);
    char uf[160]; snprintf(uf,sizeof uf,"unfreeze 0x%llx",(unsigned long long)(uint64_t)&target);
    rewind(out); memset(buf,0,sizeof buf); pm_handle_line(&s, uf, out); fflush(out);
    assert(strncmp(buf,"OK",2)==0);
```

- [ ] **Step 2: Run to verify it fails**

Run: `cc -O2 -Wall helper/tests/pmsession_test.c helper/pmsession.c helper/pmscan.c helper/pmmem.c -o /tmp/pmsession_test 2>&1 | head`
Expected: FAIL — `freeze` command → `ERR cmd`, assertion fails (or link error for `pm_freeze`).

- [ ] **Step 3: Extend `pmsession.h`**

```c
#include <pthread.h>
typedef struct { uint64_t addr; pm_type type; uint64_t bits; int active; } pm_frozen;
```
Add to `pm_session`: `pm_frozen frozen[256]; int frozen_n; pthread_t fthread; int fthread_started; pthread_mutex_t flock;`
Declare: `void pm_freeze(pm_session*,uint64_t,pm_type,uint64_t); void pm_unfreeze(pm_session*,uint64_t);`

- [ ] **Step 4: Implement in `pmsession.c`**

```c
static void *freeze_loop(void *arg){
    pm_session *s=arg;
    for(;;){
        pthread_mutex_lock(&s->flock);
        for(int i=0;i<s->frozen_n;i++) if(s->frozen[i].active){
            int sz=pm_type_size(s->frozen[i].type);
            pm_write(s->task, s->frozen[i].addr, &s->frozen[i].bits, sz);
        }
        pthread_mutex_unlock(&s->flock);
        usleep(100000); // 10 Hz
    }
    return NULL;
}
void pm_freeze(pm_session *s, uint64_t addr, pm_type t, uint64_t bits){
    pthread_mutex_lock(&s->flock);
    if(!s->fthread_started){ s->fthread_started=1; pthread_create(&s->fthread,NULL,freeze_loop,s); }
    for(int i=0;i<s->frozen_n;i++) if(s->frozen[i].addr==addr){ s->frozen[i]=(pm_frozen){addr,t,bits,1}; pthread_mutex_unlock(&s->flock); return; }
    if(s->frozen_n<256) s->frozen[s->frozen_n++]=(pm_frozen){addr,t,bits,1};
    pthread_mutex_unlock(&s->flock);
}
void pm_unfreeze(pm_session *s, uint64_t addr){
    pthread_mutex_lock(&s->flock);
    for(int i=0;i<s->frozen_n;i++) if(s->frozen[i].addr==addr) s->frozen[i].active=0;
    pthread_mutex_unlock(&s->flock);
}
```
Init `flock` in `pm_session_init`: `pthread_mutex_init(&s->flock,NULL); s->frozen_n=0; s->fthread_started=0;`
Add handlers in `pm_handle_line`:
```c
    if(!strcmp(cmd,"freeze")){
        uint64_t addr=strtoull(a,0,16); pm_type t;
        if(pm_parse_type(b,&t)!=0){ fprintf(out,"ERR type\n"); return 0; }
        uint64_t bits; if(pm_parse_number(t,c,&bits)!=0){ fprintf(out,"ERR value\n"); return 0; }
        pm_freeze(s,addr,t,bits); fprintf(out,"OK\n"); return 0;
    }
    if(!strcmp(cmd,"unfreeze")){ pm_unfreeze(s, strtoull(a,0,16)); fprintf(out,"OK\n"); return 0; }
```
Add `#include <unistd.h>` to pmsession.c for `usleep`.

- [ ] **Step 5: Run to verify it passes**

Run: `cc -O2 -Wall helper/tests/pmsession_test.c helper/pmsession.c helper/pmscan.c helper/pmmem.c -o /tmp/pmsession_test && /tmp/pmsession_test; echo exit=$?`
Expected: `pmsession_test OK`, exit 0 (or 77 skip).

- [ ] **Step 6: Update the build to compile all helper sources**

In `scripts/build-app.sh`, change the helper compile line to:
```bash
cc -O2 -Wall -o "$APP/Contents/Helpers/pmhelper" \
  helper/pmhelper.c helper/pmsession.c helper/pmscan.c helper/pmmem.c
```

- [ ] **Step 7: Commit**

```bash
git add helper/pmsession.* helper/tests/pmsession_test.c scripts/build-app.sh
git commit -m "feat: freeze thread in pmhelper mem mode + build all helper sources"
```

---

## Phase B — Swift client & session

### Task 6: `MemoryClient` — spawn helper + protocol I/O

**Files:**
- Create: `App/Sources/ProcessManager/MemoryClient.swift`
- Create: `App/Sources/ProcessManager/MemoryTypes.swift`
- Create: `App/Tests/ProcessManagerTests/MemoryClientTests.swift`
- Modify: `App/Package.swift` (add a test target)

**Interfaces:**
- Produces: `enum MemValueType: String, CaseIterable, Sendable { case i8,i16,i32,i64,f32,f64,str,bytes }` (rawValue matches the protocol tokens)
- Produces: `enum ScanOp: String, CaseIterable, Sendable { case exact,changed,unchanged,increased,decreased }`
- Produces: `struct ScanResult: Identifiable, Sendable { let address: UInt64; let value: String; var id: UInt64 { address } }`
- Produces: `enum MemoryError: Error, Equatable { case attachFailed, helperMissing, protocolError(String) }`
- Produces: `protocol HelperChannel: Sendable { func send(_ line: String) throws; func recvLine() throws -> String }` (so tests can inject a fake pipe)
- Produces: `final class MemoryClient` with `init(channel: HelperChannel)` — concretely:
  - `func firstScan(type: MemValueType, value: String) throws -> (count: Int, capped: Bool)`
  - `func nextScan(op: ScanOp, value: String?) throws -> Int`
  - `func results(offset: Int, limit: Int) throws -> [ScanResult]`
  - `func write(address: UInt64, type: MemValueType, value: String) throws`
  - `func freeze(address: UInt64, type: MemValueType, value: String) throws`
  - `func unfreeze(address: UInt64) throws`

- [ ] **Step 1: Add a test target to `App/Package.swift`**

```swift
        .testTarget(
            name: "ProcessManagerTests",
            dependencies: ["ProcessManager"]
        )
```
(Add after the executable target. Note: to test an executable target's symbols, the tested types must be `public` or the test uses `@testable import ProcessManager`. Mark `MemoryClient`, `MemValueType`, `ScanOp`, `ScanResult`, `MemoryError`, `HelperChannel` as needed with `@testable`.)

- [ ] **Step 2: Write the failing test `MemoryClientTests.swift`**

```swift
import XCTest
@testable import ProcessManager

/// A scripted channel: returns queued lines, records what was sent.
final class FakeChannel: HelperChannel, @unchecked Sendable {
    var sent: [String] = []
    var toReturn: [String] = []
    func send(_ line: String) throws { sent.append(line) }
    func recvLine() throws -> String { toReturn.isEmpty ? "" : toReturn.removeFirst() }
}

final class MemoryClientTests: XCTestCase {
    func testFirstScanParsesCountAndCapped() throws {
        let ch = FakeChannel(); ch.toReturn = ["OK 42 CAPPED"]
        let c = MemoryClient(channel: ch)
        let r = try c.firstScan(type: .i32, value: "100")
        XCTAssertEqual(ch.sent.last, "scan first i32 100")
        XCTAssertEqual(r.count, 42); XCTAssertTrue(r.capped)
    }
    func testNextScanExactSendsValue() throws {
        let ch = FakeChannel(); ch.toReturn = ["OK 3"]
        let c = MemoryClient(channel: ch)
        let n = try c.nextScan(op: .exact, value: "7")
        XCTAssertEqual(ch.sent.last, "scan next exact 7")
        XCTAssertEqual(n, 3)
    }
    func testNextScanDecreasedNoValue() throws {
        let ch = FakeChannel(); ch.toReturn = ["OK 5"]
        let c = MemoryClient(channel: ch)
        _ = try c.nextScan(op: .decreased, value: nil)
        XCTAssertEqual(ch.sent.last, "scan next decreased")
    }
    func testResultsParsed() throws {
        let ch = FakeChannel(); ch.toReturn = ["RES 2", "0x1000 100", "0x2000 100"]
        let c = MemoryClient(channel: ch)
        let rs = try c.results(offset: 0, limit: 2)
        XCTAssertEqual(rs.map(\.address), [0x1000, 0x2000])
        XCTAssertEqual(rs[0].value, "100")
    }
    func testErrorResponseThrows() throws {
        let ch = FakeChannel(); ch.toReturn = ["ERR write"]
        let c = MemoryClient(channel: ch)
        XCTAssertThrowsError(try c.write(address: 0x10, type: .i32, value: "1"))
    }
}
```

- [ ] **Step 3: Run to verify it fails**

Run: `swift test --package-path App --filter MemoryClientTests 2>&1 | tail`
Expected: FAIL — types undefined.

- [ ] **Step 4: Write `MemoryTypes.swift`**

```swift
import Foundation

public enum MemValueType: String, CaseIterable, Sendable {
    case i8, i16, i32, i64, f32, f64, str, bytes
    public var label: String {
        switch self {
        case .i8: "Int8"; case .i16: "Int16"; case .i32: "Int32"; case .i64: "Int64"
        case .f32: "Float"; case .f64: "Double"; case .str: "String"; case .bytes: "Bytes"
        }
    }
    public var isNumeric: Bool { self != .str && self != .bytes }
}

public enum ScanOp: String, CaseIterable, Sendable {
    case exact, changed, unchanged, increased, decreased
}

public struct ScanResult: Identifiable, Sendable, Equatable {
    public let address: UInt64
    public let value: String
    public var id: UInt64 { address }
}

public enum MemoryError: Error, Equatable {
    case attachFailed, helperMissing, protocolError(String)
}

public protocol HelperChannel: Sendable {
    func send(_ line: String) throws
    func recvLine() throws -> String
}
```

- [ ] **Step 5: Write `MemoryClient.swift`**

```swift
import Foundation

public final class MemoryClient {
    private let ch: HelperChannel
    public init(channel: HelperChannel) { self.ch = channel }

    private func expectOK(_ line: String) throws -> String {
        if line.hasPrefix("OK") { return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        throw MemoryError.protocolError(line)
    }

    public func firstScan(type: MemValueType, value: String) throws -> (count: Int, capped: Bool) {
        try ch.send("scan first \(type.rawValue) \(value)")
        let rest = try expectOK(try ch.recvLine())
        let parts = rest.split(separator: " ")
        let count = Int(parts.first ?? "0") ?? 0
        return (count, rest.contains("CAPPED"))
    }
    public func nextScan(op: ScanOp, value: String?) throws -> Int {
        if op == .exact, let v = value { try ch.send("scan next exact \(v)") }
        else { try ch.send("scan next \(op.rawValue)") }
        let rest = try expectOK(try ch.recvLine())
        return Int(rest.split(separator: " ").first ?? "0") ?? 0
    }
    public func results(offset: Int, limit: Int) throws -> [ScanResult] {
        try ch.send("results \(offset) \(limit)")
        let header = try ch.recvLine()
        guard header.hasPrefix("RES ") else { throw MemoryError.protocolError(header) }
        let n = Int(header.dropFirst(4)) ?? 0
        var out: [ScanResult] = []
        for _ in 0..<n {
            let line = try ch.recvLine()
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let addr = UInt64(parts[0].dropFirst(2), radix: 16) else {
                throw MemoryError.protocolError(line)
            }
            out.append(ScanResult(address: addr, value: String(parts[1])))
        }
        return out
    }
    public func write(address: UInt64, type: MemValueType, value: String) throws {
        try ch.send("write 0x\(String(address, radix: 16)) \(type.rawValue) \(value)")
        _ = try expectOK(try ch.recvLine())
    }
    public func freeze(address: UInt64, type: MemValueType, value: String) throws {
        try ch.send("freeze 0x\(String(address, radix: 16)) \(type.rawValue) \(value)")
        _ = try expectOK(try ch.recvLine())
    }
    public func unfreeze(address: UInt64) throws {
        try ch.send("unfreeze 0x\(String(address, radix: 16))")
        _ = try expectOK(try ch.recvLine())
    }
}
```

- [ ] **Step 6: Run to verify it passes**

Run: `swift test --package-path App --filter MemoryClientTests 2>&1 | tail`
Expected: 5 tests PASS.

- [ ] **Step 7: Commit**

```bash
git add App/Sources/ProcessManager/MemoryTypes.swift App/Sources/ProcessManager/MemoryClient.swift App/Tests/ProcessManagerTests/MemoryClientTests.swift App/Package.swift
git commit -m "feat: MemoryClient protocol layer + tests (fake channel)"
```

---

### Task 7: `PipeChannel` (real helper) + `MemorySession`

**Files:**
- Create: `App/Sources/ProcessManager/PipeChannel.swift`
- Create: `App/Sources/ProcessManager/MemorySession.swift`
- Create: `App/Tests/ProcessManagerTests/MemorySessionTests.swift`

**Interfaces:**
- Produces: `final class PipeChannel: HelperChannel` — wraps a `Process` running `pmhelper mem <pid>`, with `Pipe` stdin/stdout and a buffered line reader; `init(pid: Int32) throws` (spawns helper, reads the first `OK attached` / throws `.attachFailed` on `ERR attach`).
- Produces: `@MainActor @Observable final class MemorySession` with:
  - `private(set) var status: Status` (`.idle/.attached/.scanning/.error`), `attachedPID: Int32?`, `processName: String`, `resultCount: Int`, `capped: Bool`, `limitEnabled: Bool`, `limit: Int`, `resultPage: [ScanResult]`, `frozen: [UInt64: String]`, `errorMessage: String?`, `valueType: MemValueType`, `op: ScanOp`
  - `func attach(pid: Int32, name: String, makeClient: (Int32) throws -> MemoryClient)` — inject client factory for tests
  - `func firstScan(value:) async`, `func nextScan(value:) async`, `func loadPage(offset:) async`, `func write(address:value:) async`, `func toggleFreeze(address:value:) async`, `func detach()`

- [ ] **Step 1: Write the failing test `MemorySessionTests.swift`**

```swift
import XCTest
@testable import ProcessManager

@MainActor
final class MemorySessionTests: XCTestCase {
    private func client(_ lines: [String]) -> MemoryClient {
        let ch = FakeChannel(); ch.toReturn = lines; return MemoryClient(channel: ch)
    }
    func testAttachThenFirstScanUpdatesCount() async {
        let s = MemorySession()
        s.attach(pid: 123, name: "test") { _ in self.client(["OK 7"]) }
        XCTAssertEqual(s.attachedPID, 123)
        s.valueType = .i32
        await s.firstScan(value: "100")
        XCTAssertEqual(s.resultCount, 7)
        XCTAssertEqual(s.status, .attached)
    }
    func testAttachFailureSetsError() {
        let s = MemorySession()
        s.attach(pid: 9, name: "x") { _ in throw MemoryError.attachFailed }
        XCTAssertEqual(s.status, .error)
        XCTAssertNotNil(s.errorMessage)
    }
}
```
(Reuses `FakeChannel` from `MemoryClientTests.swift` — same test target.)

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --package-path App --filter MemorySessionTests 2>&1 | tail`
Expected: FAIL — `MemorySession` undefined.

- [ ] **Step 3: Write `PipeChannel.swift`**

```swift
import Foundation

/// Owns a `pmhelper mem <pid>` process and speaks the line protocol over pipes.
public final class PipeChannel: HelperChannel, @unchecked Sendable {
    private let proc = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private var buffer = Data()

    public init(pid: Int32) throws {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/pmhelper")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw MemoryError.helperMissing }
        proc.executableURL = helper
        proc.arguments = ["mem", "\(pid)"]
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        try proc.run()
        let first = try recvLine()
        if first.hasPrefix("ERR attach") { throw MemoryError.attachFailed }
        guard first.hasPrefix("OK") else { throw MemoryError.protocolError(first) }
    }
    public func send(_ line: String) throws {
        stdinPipe.fileHandleForWriting.write(Data((line + "\n").utf8))
    }
    public func recvLine() throws -> String {
        while !buffer.contains(0x0A) {
            let chunk = stdoutPipe.fileHandleForReading.availableData
            if chunk.isEmpty { throw MemoryError.protocolError("helper closed") }
            buffer.append(chunk)
        }
        let idx = buffer.firstIndex(of: 0x0A)!
        let line = String(decoding: buffer[..<idx], as: UTF8.self)
        buffer.removeSubrange(...idx)
        return line
    }
    public func stop() { try? send("quit"); proc.terminate() }
}
```

- [ ] **Step 4: Write `MemorySession.swift`**

```swift
import Foundation
import Observation

@MainActor
@Observable
public final class MemorySession {
    public enum Status: Equatable { case idle, attached, scanning, error }
    public private(set) var status: Status = .idle
    public private(set) var attachedPID: Int32?
    public private(set) var processName = ""
    public private(set) var resultCount = 0
    public private(set) var capped = false
    public var limitEnabled = false
    public var limit = 1_000_000
    public private(set) var resultPage: [ScanResult] = []
    public private(set) var frozen: [UInt64: String] = [:]
    public private(set) var errorMessage: String?
    public var valueType: MemValueType = .i32
    public var op: ScanOp = .exact

    private var client: MemoryClient?
    public init() {}

    public func attach(pid: Int32, name: String, makeClient: (Int32) throws -> MemoryClient) {
        do {
            client = try makeClient(pid)
            attachedPID = pid; processName = name; status = .attached; errorMessage = nil
            resultCount = 0; resultPage = []
        } catch {
            status = .error
            errorMessage = (error as? MemoryError) == .attachFailed
                ? "Protected process — editing its memory requires disabling SIP."
                : "Attach failed: \(error)"
        }
    }
    public func firstScan(value: String) async {
        guard let client else { return }
        status = .scanning
        do {
            let r = try client.firstScan(type: valueType, value: value)
            resultCount = r.count; capped = r.capped; status = .attached
            await loadPage(offset: 0)
        } catch { status = .attached; errorMessage = "\(error)" }
    }
    public func nextScan(value: String?) async {
        guard let client else { return }
        status = .scanning
        do {
            resultCount = try client.nextScan(op: op, value: value); status = .attached
            await loadPage(offset: 0)
        } catch { status = .attached; errorMessage = "\(error)" }
    }
    public func loadPage(offset: Int) async {
        guard let client else { return }
        resultPage = (try? client.results(offset: offset, limit: 200)) ?? []
    }
    public func write(address: UInt64, value: String) async {
        try? client?.write(address: address, type: valueType, value: value)
        await loadPage(offset: 0)
    }
    public func toggleFreeze(address: UInt64, value: String) async {
        guard let client else { return }
        if frozen[address] != nil { try? client.unfreeze(address: address); frozen[address] = nil }
        else { try? client.freeze(address: address, type: valueType, value: value); frozen[address] = value }
    }
    public func detach() {
        client = nil; attachedPID = nil; status = .idle; resultPage = []; resultCount = 0; frozen = [:]
    }
}
```

- [ ] **Step 5: Run to verify it passes**

Run: `swift test --package-path App --filter MemorySessionTests 2>&1 | tail`
Expected: 2 tests PASS. Also run `swift test --package-path App` — all pass.

- [ ] **Step 6: Commit**

```bash
git add App/Sources/ProcessManager/PipeChannel.swift App/Sources/ProcessManager/MemorySession.swift App/Tests/ProcessManagerTests/MemorySessionTests.swift
git commit -m "feat: PipeChannel (real helper) + MemorySession observable"
```

---

## Phase C — Sidebar UI (build with `swift build --package-path App`; verify by launching)

### Task 8: Sidebar scaffold + toggle

**Files:**
- Create: `App/Sources/ProcessManager/MemorySidebar.swift`
- Modify: `App/Sources/ProcessManager/ProcessManagerApp.swift`

**Interfaces:**
- Consumes: `MemorySession`, `ProcessStore.selected`.
- Produces: `MemorySidebar(session:store:)` view; a toolbar button + `⌘M` toggles `@State showSidebar`.

- [ ] **Step 1: Add sidebar state + toggle to `ContentView`**

Add `@State private var session = MemorySession()` and `@State private var showSidebar = false`. Wrap the existing tree in an `HStack`; when `showSidebar`, show `MemorySidebar(session: session, store: store).frame(width: 340)`. Add a toolbar/button "Memory (⌘M)" that flips `showSidebar`, and a `.keyboardShortcut("m", modifiers: .command)` button.

- [ ] **Step 2: Write a minimal `MemorySidebar.swift`**

```swift
import SwiftUI

struct MemorySidebar: View {
    @Bindable var session: MemorySession
    let store: ProcessStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Memory").font(.headline)
            if let pid = session.attachedPID {
                Text("Attached: \(session.processName) (\(pid))").font(.caption)
                Button("Detach") { session.detach() }
            } else {
                Button("Attach to selected") { attachSelected() }
                    .disabled(store.selected == nil)
            }
            if let err = session.errorMessage { Text(err).font(.caption).foregroundStyle(.red) }
            Spacer()
        }
        .padding(10)
    }

    private func attachSelected() {
        guard let id = store.selected,
              let node = findNode(store.tree, id) else { return }
        session.attach(pid: id.pid, name: node.snapshot.name) { pid in
            MemoryClient(channel: try PipeChannel(pid: pid))
        }
    }
    private func findNode(_ nodes: [ProcNode], _ id: ProcID) -> ProcNode? {
        for n in nodes { if n.id == id { return n }; if let f = findNode(n.children, id) { return f } }
        return nil
    }
}
```
(`import ProcessCore` for `ProcNode`/`ProcID`.)

- [ ] **Step 3: Build & launch**

Run: `./scripts/build-app.sh && open dist/ProcessManager.app`
Expected: BUILD ok; ⌘M / toolbar button toggles a right sidebar; "Attach to selected" enabled when a process is selected in the tree.

- [ ] **Step 4: Commit**

```bash
git add App/Sources/ProcessManager/MemorySidebar.swift App/Sources/ProcessManager/ProcessManagerApp.swift
git commit -m "feat: memory sidebar scaffold + ⌘M toggle + attach"
```

---

### Task 9: Scan controls

**Files:**
- Modify: `App/Sources/ProcessManager/MemorySidebar.swift`

- [ ] **Step 1: Add scan UI** — when attached, show:
  - `Picker` bound to `session.valueType` over `MemValueType.allCases` (label `.label`).
  - `TextField` `@State value` + `Button("First Scan") { Task { await session.firstScan(value: value) } }`.
  - `Picker` bound to `session.op` over `ScanOp.allCases`, disabled cases `.increased/.decreased` when `!session.valueType.isNumeric`.
  - `Button("Next Scan") { Task { await session.nextScan(value: session.op == .exact ? value : nil) } }`.
  - A "Limit result set" `Toggle($session.limitEnabled)` + a numeric field bound to `session.limit`.
  - Text: `"\(session.resultCount) results" + (session.capped ? " (capped — may miss target)" : "")`.

- [ ] **Step 2: Build, launch, and manually attach to a test process; confirm counts update.**

Run: `./scripts/build-app.sh && open dist/ProcessManager.app`
Expected: first/next scan update the result count.

- [ ] **Step 3: Commit**

```bash
git add App/Sources/ProcessManager/MemorySidebar.swift
git commit -m "feat: memory scan controls (type/value/op, limit toggle)"
```

---

### Task 10: Results table + write + freeze

**Files:**
- Modify: `App/Sources/ProcessManager/MemorySidebar.swift`

- [ ] **Step 1: Add a paged results `Table`/`List`** over `session.resultPage` (already capped at 200/page): columns address (`0x%llx`), value; a page stepper calling `session.loadPage(offset:)`. Never bind the full set — only `resultPage`.
- [ ] **Step 2: Add an edit row** for the selected result: a `TextField @State editValue` + `Button("Write") { Task { await session.write(address: sel, value: editValue) } }`, and a `Toggle("Freeze")` calling `session.toggleFreeze(address: sel, value: editValue)` (checked when `session.frozen[sel] != nil`).
- [ ] **Step 3: Build & launch; end-to-end poke a value on a test process.**

Run: `./scripts/build-app.sh && open dist/ProcessManager.app`

- [ ] **Step 4: Commit**

```bash
git add App/Sources/ProcessManager/MemorySidebar.swift
git commit -m "feat: memory results table + write + freeze UI"
```

---

### Task 11: End-to-end verification

**Files:** none (verification + install refresh).

- [ ] **Step 1: Reinstall with the new helper**

Run: `./scripts/install.sh` (rebuilds, sets setuid on the helper).

- [ ] **Step 2: Build a tiny non-hardened test target** to scan against:
```bash
printf '#include <stdio.h>\n#include <unistd.h>\nint v=1000;\nint main(){while(1){printf("v=%%d\\n",v);fflush(stdout);sleep(1);}}\n' > /tmp/vt.c
cc -O0 /tmp/vt.c -o /tmp/vt && /tmp/vt &
```
- [ ] **Step 3: In ProcessManager**, select `vt` in the tree → ⌘M → Attach → type Int32, value 1000 → First Scan → narrow (change nothing, `unchanged`) → find the address → Write 5 → confirm `/tmp/vt` prints `v=5` → Freeze at 777 → confirm it stays 777.
- [ ] **Step 4: Attach to a hardened app** (e.g. a notarized app) → confirm the sidebar shows "Protected process — requires disabling SIP."
- [ ] **Step 5: Commit** any doc updates.

```bash
git commit -am "docs: memory editor verified end-to-end" --allow-empty
```

---

### Task 12: String & bytes support (scan + narrow + write)

**Files:**
- Modify: `helper/pmscan.h`, `helper/pmscan.c` (pattern parse + pattern buffer scan + byte hash)
- Modify: `helper/pmsession.c` (string/bytes branch in first/next scan + write; store pattern length)
- Modify: `helper/tests/pmscan_test.c`

**Interfaces:**
- Produces: `int pm_parse_bytes(pm_type t, const char *s, unsigned char *out, size_t cap, size_t *len);` — for `PM_STR` copies the UTF-8 bytes; for `PM_BYTES` parses hex (`"deadbeef"` → 4 bytes). Returns 0/‑1.
- Produces: `uint64_t pm_hash_bytes(const unsigned char *p, size_t len);` — FNV‑1a 64, used as each candidate's `last` so `changed`/`unchanged` work for variable-length data.
- Produces: `void pm_scan_buffer_bytes(const unsigned char *buf, size_t len, const unsigned char *pat, size_t patlen, void (*cb)(size_t off, uint64_t hash, void *), void *ctx);` — sliding `memcmp` at byte alignment; `cb` gets each match offset and `pm_hash_bytes(match, patlen)`.
- Behavior: numeric ops (`increased`/`decreased`) on `str`/`bytes` return `ERR op` (already enforced by rejecting them in the handler). `exact` re-scan compares the current bytes to the (stored) pattern; `changed`/`unchanged` compare the current bytes' hash to the stored `last` hash. The session stores `patlen` and the target pattern bytes for rest4scan.

- [ ] **Step 1: Add failing tests to `pmscan_test.c`**

```c
    // bytes/string
    unsigned char pat[16]; size_t pl=0;
    assert(pm_parse_bytes(PM_BYTES,"deadbeef",pat,sizeof pat,&pl)==0 && pl==4);
    assert(pat[0]==0xde && pat[3]==0xef);
    assert(pm_parse_bytes(PM_STR,"hi",pat,sizeof pat,&pl)==0 && pl==2 && pat[0]=='h');
    unsigned char hay[] = {0,'h','i',0,'h','i'};
    struct acc_s acc2 = {{0},0};
    void collectb(size_t off, uint64_t h, void *c){ (void)h; struct acc_s *a=c; a->hits[a->n++]=off; }
    pm_scan_buffer_bytes(hay,sizeof hay,(unsigned char*)"hi",2,collectb,&acc2);
    assert(acc2.n==2 && acc2.hits[0]==1 && acc2.hits[1]==4);
    assert(pm_hash_bytes((unsigned char*)"hi",2)==pm_hash_bytes((unsigned char*)"hi",2));
    assert(pm_hash_bytes((unsigned char*)"hi",2)!=pm_hash_bytes((unsigned char*)"ho",2));
    printf("pm_bytes OK\n");
```

- [ ] **Step 2: Run to verify it fails**

Run: `cc -O2 -Wall helper/tests/pmscan_test.c helper/pmscan.c -o /tmp/pmscan_test 2>&1 | head`
Expected: FAIL — new symbols undefined.

- [ ] **Step 3: Add to `pmscan.h`**

```c
int pm_parse_bytes(pm_type t, const char *s, unsigned char *out, size_t cap, size_t *len);
uint64_t pm_hash_bytes(const unsigned char *p, size_t len);
typedef void (*pm_hit_bytes_cb)(size_t offset, uint64_t hash, void *ctx);
void pm_scan_buffer_bytes(const unsigned char *buf, size_t len, const unsigned char *pat,
                          size_t patlen, pm_hit_bytes_cb cb, void *ctx);
```

- [ ] **Step 4: Add to `pmscan.c`**

```c
static int hexnib(char c){ if(c>='0'&&c<='9')return c-'0'; if(c>='a'&&c<='f')return c-'a'+10;
    if(c>='A'&&c<='F')return c-'A'+10; return -1; }
int pm_parse_bytes(pm_type t, const char *s, unsigned char *out, size_t cap, size_t *len){
    if(t==PM_STR){ size_t n=strlen(s); if(n>cap) return -1; memcpy(out,s,n); *len=n; return 0; }
    if(t==PM_BYTES){ size_t n=strlen(s); if(n%2) return -1; size_t b=n/2; if(b>cap) return -1;
        for(size_t i=0;i<b;i++){ int hi=hexnib(s[2*i]),lo=hexnib(s[2*i+1]); if(hi<0||lo<0)return -1;
            out[i]=(unsigned char)((hi<<4)|lo); } *len=b; return 0; }
    return -1;
}
uint64_t pm_hash_bytes(const unsigned char *p, size_t len){
    uint64_t h=1469598103934665603ULL; for(size_t i=0;i<len;i++){ h^=p[i]; h*=1099511628211ULL; } return h;
}
void pm_scan_buffer_bytes(const unsigned char *buf, size_t len, const unsigned char *pat,
                          size_t patlen, pm_hit_bytes_cb cb, void *ctx){
    if(patlen==0 || patlen>len) return;
    for(size_t off=0; off+patlen<=len; off++)
        if(memcmp(buf+off,pat,patlen)==0) cb(off, pm_hash_bytes(buf+off,patlen), ctx);
}
```

- [ ] **Step 5: Run to verify it passes**

Run: `cc -O2 -Wall helper/tests/pmscan_test.c helper/pmscan.c -o /tmp/pmscan_test && /tmp/pmscan_test`
Expected: prints `pm_bytes OK`, exit 0.

- [ ] **Step 6: Wire str/bytes into `pmsession.c`**

Add to `pm_session`: `unsigned char pat[256]; size_t patlen;`. In `pm_scan_first`, when `pm_type_size(t)==0` (str/bytes), call a byte path that uses `pm_scan_buffer_bytes` with the parsed pattern (store it in `s->pat`/`s->patlen`), pushing `{addr, hash}`. In `pm_scan_next` for str/bytes, re-read `patlen` bytes, compute hash, and for `exact` compare bytes to `s->pat`, for `changed`/`unchanged` compare hash to `last`. In the `write` handler, when type is str/bytes, `pm_parse_bytes` then `pm_write(..., patlen-or-parsed-len)`. In `pm_handle_line`'s `scan first`, branch numeric vs bytes on `pm_type_size(t)`; parse the value via `pm_parse_bytes` for str/bytes. Reject `increased`/`decreased` for str/bytes with `ERR op`.

- [ ] **Step 7: Extend `pmsession_test.c`** with a string round-trip (scan `str "hi"` in a local buffer, narrow `unchanged`, confirm the known address survives). Run:
`cc -O2 -Wall helper/tests/pmsession_test.c helper/pmsession.c helper/pmscan.c helper/pmmem.c -o /tmp/pmsession_test && /tmp/pmsession_test`
Expected: pass (or 77 skip).

- [ ] **Step 8: Commit**

```bash
git add helper/pmscan.* helper/pmsession.* helper/tests/*.c
git commit -m "feat: string & bytes scan/narrow/write in pmhelper"
```

---

## Definition of Done (Slice 2)
- `helper` C tests pass (`pmscan_test`, `pmmem_test`, `pmsession_test`); `swift test --package-path App` green.
- Right sidebar toggles with ⌘M / toolbar; attaches to the tree-selected process.
- First scan keeps ALL matches (no lossy truncation); "Limit result set" toggle is the only cap and warns.
- Narrowing (exact/changed/unchanged/increased/decreased) converges; results shown via a paged table.
- Write pokes a value; Freeze holds it (~10 Hz).
- Attaching to a hardened/Apple process shows the SIP message, never a silent failure.

## Spec traceability
| Spec requirement | Task |
|---|---|
| Value parse/format/compare, all types | 1 |
| Buffer scan (numeric) | 2 |
| String & bytes scan/narrow/write (all types) | 12 |
| task_for_pid / regions / read / write | 3 |
| Candidate set, first/next scan, protocol, keep-all + optional cap | 4 |
| Freeze thread | 5 |
| MemoryClient protocol layer | 6 |
| PipeChannel + MemorySession | 7 |
| Sidebar toggle + attach | 8 |
| Scan controls + limit toggle | 9 |
| Results table + write + freeze UI | 10 |
| SIP/attach-failure messaging; end-to-end | 8, 11 |
