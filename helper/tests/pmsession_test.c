#include "../pmsession.h"
#include "../pmmem.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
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
    pm_handle_line(&s, "scan next decreased", out); fflush(out);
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

    // --- string scan/narrow/write round-trip ---
    static volatile char strbuf[8] = "hi";
    rewind(out); memset(buf,0,sizeof buf);
    pm_handle_line(&s, "scan first str hi", out); fflush(out);
    assert(strncmp(buf,"OK ",3)==0);
    size_t scount = strtoul(buf+3,0,10); assert(scount>=1);
    int sfound=0; for(size_t i=0;i<s.n;i++){ if(s.cands[i].addr==(uint64_t)&strbuf[0]) sfound=1; }
    assert(sfound);

    // nothing mutated -> 'unchanged' narrow keeps our address.
    rewind(out); memset(buf,0,sizeof buf);
    pm_handle_line(&s, "scan next unchanged", out); fflush(out);
    assert(strncmp(buf,"OK ",3)==0);
    sfound=0; for(size_t i=0;i<s.n;i++){ if(s.cands[i].addr==(uint64_t)&strbuf[0]) sfound=1; }
    assert(sfound);

    // increased/decreased are not valid ops on str/bytes.
    rewind(out); memset(buf,0,sizeof buf);
    pm_handle_line(&s, "scan next increased", out); fflush(out);
    assert(strncmp(buf,"ERR op",6)==0);

    // write a new string and confirm the buffer actually changed.
    char sw[160]; snprintf(sw,sizeof sw,"write 0x%llx str yo",(unsigned long long)(uint64_t)&strbuf[0]);
    rewind(out); memset(buf,0,sizeof buf);
    pm_handle_line(&s, sw, out); fflush(out);
    assert(strncmp(buf,"OK",2)==0);
    assert(strbuf[0]=='y' && strbuf[1]=='o');

    // --- write with a DIFFERENT length than the scan pattern must not desync
    // the candidate's stored hash from what 'scan next' re-reads (s->patlen). ---
    static volatile char sbuf[32] = "abcd"; // comfortably larger than "abcd" (4) and "xy" (2)
    rewind(out); memset(buf,0,sizeof buf);
    pm_handle_line(&s, "scan first str abcd", out); fflush(out); // patlen becomes 4
    assert(strncmp(buf,"OK ",3)==0);
    int bfound=0; for(size_t i=0;i<s.n;i++){ if(s.cands[i].addr==(uint64_t)&sbuf[0]) bfound=1; }
    assert(bfound);

    char bw[160]; snprintf(bw,sizeof bw,"write 0x%llx str xy",(unsigned long long)(uint64_t)&sbuf[0]); // 2 bytes, shorter than patlen 4
    rewind(out); memset(buf,0,sizeof buf);
    pm_handle_line(&s, bw, out); fflush(out);
    assert(strncmp(buf,"OK",2)==0);
    assert(sbuf[0]=='x' && sbuf[1]=='y');

    rewind(out); memset(buf,0,sizeof buf);
    pm_handle_line(&s, "scan next unchanged", out); fflush(out); // re-reads 4 bytes ("xy\0d" now vs the resynced hash)
    assert(strncmp(buf,"OK ",3)==0);
    bfound=0; for(size_t i=0;i<s.n;i++){ if(s.cands[i].addr==(uint64_t)&sbuf[0]) bfound=1; }
    assert(bfound); // fails pre-fix: stored hash was over the 2-byte write, re-read hash is over 4 bytes -> mismatch -> dropped

    fclose(out);
    printf("pmsession_test OK\n");
    return 0;
}
