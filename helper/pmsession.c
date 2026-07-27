#include "pmsession.h"
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

void pm_session_init(pm_session *s, mach_port_t task){
    s->task=task; s->cands=NULL; s->n=0; s->cap=0; s->type=PM_I32;
    pthread_mutex_init(&s->flock,NULL); s->frozen_n=0; s->fthread_started=0;
}
static int push(pm_session *s, uint64_t addr, uint64_t bits){
    if(s->n==s->cap){
        size_t ncap = s->cap? s->cap*2 : 4096;
        pm_cand *np = realloc(s->cands, ncap*sizeof(pm_cand));
        if(!np) return 0;            // OOM: keep the old buffer, signal caller
        s->cands=np; s->cap=ncap;
    }
    s->cands[s->n].addr=addr; s->cands[s->n].last=bits; s->n++;
    return 1;
}

struct scanctx { pm_session *s; uint64_t region_base; int oom; };
static void hit(size_t off, uint64_t bits, void *ctx){
    struct scanctx *c=ctx; if(!push(c->s, c->region_base+off, bits)) c->oom=1;
}

struct regionctx { pm_session *s; pm_type t; uint64_t target; size_t limit; int *capped; };
static void scan_region(uint64_t base, uint64_t size, int writable, void *ctx){
    struct regionctx *r=ctx;
    if(!writable) return;
    if(r->limit && r->s->n>=r->limit){ *r->capped=1; return; }
    enum { CHUNK = 1<<20 };
    unsigned char *buf = malloc(CHUNK);
    if(!buf){ *r->capped=1; return; }             // OOM allocating scan buffer
    for(uint64_t off=0; off<size; off+=CHUNK){
        size_t len = (size-off) < CHUNK ? (size_t)(size-off) : CHUNK;
        if(pm_read(r->s->task, base+off, buf, len)!=0) continue;
        struct scanctx sc = { r->s, base+off, 0 };
        pm_scan_buffer(buf, len, r->t, r->target, hit, &sc);
        if(sc.oom){ *r->capped=1; break; }         // candidate array OOM: stop, flag incomplete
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

struct scanctx_bytes { pm_session *s; uint64_t region_base; int oom; };
static void hit_bytes(size_t off, uint64_t hash, void *ctx){
    struct scanctx_bytes *c=ctx; if(!push(c->s, c->region_base+off, hash)) c->oom=1;
}
struct regionctx_bytes { pm_session *s; const unsigned char *pat; size_t patlen; size_t limit; int *capped; };
static void scan_region_bytes(uint64_t base, uint64_t size, int writable, void *ctx){
    struct regionctx_bytes *r=ctx;
    if(!writable) return;
    if(r->limit && r->s->n>=r->limit){ *r->capped=1; return; }
    enum { CHUNK = 1<<20 };
    unsigned char *buf = malloc(CHUNK);
    if(!buf){ *r->capped=1; return; }             // OOM allocating scan buffer
    for(uint64_t off=0; off<size; off+=CHUNK){
        size_t len = (size-off) < CHUNK ? (size_t)(size-off) : CHUNK;
        if(pm_read(r->s->task, base+off, buf, len)!=0) continue;
        struct scanctx_bytes sc = { r->s, base+off, 0 };
        pm_scan_buffer_bytes(buf, len, r->pat, r->patlen, hit_bytes, &sc);
        if(sc.oom){ *r->capped=1; break; }         // candidate array OOM: stop, flag incomplete
        if(r->limit && r->s->n>=r->limit){ *r->capped=1; break; }
    }
    free(buf);
}
size_t pm_scan_first_bytes(pm_session *s, pm_type t, const unsigned char *pat, size_t patlen,
                           size_t limit, int *capped){
    free(s->cands); s->cands=NULL; s->n=0; s->cap=0; s->type=t; *capped=0;
    if(patlen>sizeof s->pat) patlen=sizeof s->pat;
    memcpy(s->pat, pat, patlen); s->patlen=patlen;
    struct regionctx_bytes r = { s, s->pat, s->patlen, limit, capped };
    pm_each_region(s->task, scan_region_bytes, &r);
    return s->n;
}

size_t pm_scan_next(pm_session *s, pm_op op, uint64_t target){
    int sz = pm_type_size(s->type);
    if(sz<=0){
        // str/bytes narrowing: exact compares raw bytes to the stored pattern;
        // changed/unchanged compare the current hash to the stored hash.
        size_t w=0;
        unsigned char cur[sizeof s->pat];
        for(size_t i=0;i<s->n;i++){
            if(pm_read(s->task, s->cands[i].addr, cur, s->patlen)!=0) continue; // gone -> drop
            uint64_t h = pm_hash_bytes(cur, s->patlen);
            int keep;
            if(op==PM_EXACT) keep = (memcmp(cur, s->pat, s->patlen)==0);
            else if(op==PM_CHANGED) keep = (h != s->cands[i].last);
            else if(op==PM_UNCHANGED) keep = (h == s->cands[i].last);
            else keep = 0; // increased/decreased are rejected before reaching here
            if(keep){ s->cands[w].addr=s->cands[i].addr; s->cands[w].last=h; w++; }
        }
        s->n=w; return s->n;
    }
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
int pm_freeze(pm_session *s, uint64_t addr, pm_type t, uint64_t bits){
    pthread_mutex_lock(&s->flock);
    if(!s->fthread_started){ s->fthread_started=1; pthread_create(&s->fthread,NULL,freeze_loop,s); }
    for(int i=0;i<s->frozen_n;i++) if(s->frozen[i].addr==addr){ s->frozen[i]=(pm_frozen){addr,t,bits,1}; pthread_mutex_unlock(&s->flock); return 1; }
    if(s->frozen_n>=256){ pthread_mutex_unlock(&s->flock); return 0; }
    s->frozen[s->frozen_n++]=(pm_frozen){addr,t,bits,1};
    pthread_mutex_unlock(&s->flock);
    return 1;
}
void pm_unfreeze(pm_session *s, uint64_t addr){
    pthread_mutex_lock(&s->flock);
    for(int i=0;i<s->frozen_n;i++) if(s->frozen[i].addr==addr) s->frozen[i].active=0;
    pthread_mutex_unlock(&s->flock);
}
int pm_handle_line(pm_session *s, const char *line, FILE *out){
    char cmd[16]={0}, a[16]={0}, b[64]={0}, c[64]={0}, d[32]={0};
    int nf = sscanf(line, "%15s %15s %63s %63s %31s", cmd, a, b, c, d);
    if(nf<1){ fprintf(out,"ERR parse\n"); return 0; }
    size_t limit = (nf>=5) ? strtoul(d,0,10) : 0;

    if(!strcmp(cmd,"quit")) return 1;

    if(!strcmp(cmd,"scan")){
        pm_type t;
        if(!strcmp(a,"first")){
            if(pm_parse_type(b,&t)!=0){ fprintf(out,"ERR type\n"); return 0; }
            if(pm_type_size(t)==0){
                unsigned char pat[256]; size_t patlen=0;
                if(pm_parse_bytes(t,c,pat,sizeof pat,&patlen)!=0){ fprintf(out,"ERR value\n"); return 0; }
                int capped=0; size_t n=pm_scan_first_bytes(s,t,pat,patlen,limit,&capped);
                fprintf(out,"OK %zu%s\n", n, capped?" CAPPED":""); return 0;
            }
            uint64_t target; if(pm_parse_number(t,c,&target)!=0){ fprintf(out,"ERR value\n"); return 0; }
            int capped=0; size_t n=pm_scan_first(s,t,target,limit,&capped);
            fprintf(out,"OK %zu%s\n", n, capped?" CAPPED":""); return 0;
        } else if(!strcmp(a,"next")){
            pm_op op; if(pm_parse_op(b,&op)!=0){ fprintf(out,"ERR op\n"); return 0; }
            int is_bytes = pm_type_size(s->type)==0;
            if(is_bytes && (op==PM_INCREASED || op==PM_DECREASED)){ fprintf(out,"ERR op\n"); return 0; }
            uint64_t target=0;
            if(op==PM_EXACT && !is_bytes){ if(pm_parse_number(s->type,c,&target)!=0){ fprintf(out,"ERR value\n"); return 0; } }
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
        int is_bytes = pm_type_size(s->type)==0;
        for(size_t i=off;i<end;i++){
            if(is_bytes) snprintf(vbuf,sizeof vbuf,"#%016llx",(unsigned long long)s->cands[i].last);
            else pm_format_number(s->type, s->cands[i].last, vbuf, sizeof vbuf);
            fprintf(out,"0x%llx %s\n",(unsigned long long)s->cands[i].addr, vbuf);
        }
        return 0;
    }
    if(!strcmp(cmd,"write")){
        uint64_t addr = strtoull(a,0,16); pm_type t;
        if(pm_parse_type(b,&t)!=0){ fprintf(out,"ERR type\n"); return 0; }
        if(pm_type_size(t)==0){
            unsigned char pat[256]; size_t patlen=0;
            if(pm_parse_bytes(t,c,pat,sizeof pat,&patlen)!=0){ fprintf(out,"ERR value\n"); return 0; }
            if(pm_write(s->task, addr, pat, patlen)!=0){ fprintf(out,"ERR write\n"); return 0; }
            // Resync: pm_scan_next always re-reads s->patlen bytes (the ORIGINAL scan
            // pattern length), not the just-written length. If they differ, hashing the
            // written buffer would desync from what the next narrow re-reads, silently
            // dropping this candidate on the next changed/unchanged pass. Re-read patlen
            // bytes from the address and hash those instead.
            for(size_t i=0;i<s->n;i++) if(s->cands[i].addr==addr){
                unsigned char cur[sizeof s->pat];
                if(s->patlen<=sizeof cur && pm_read(s->task, addr, cur, s->patlen)==0)
                    s->cands[i].last = pm_hash_bytes(cur, s->patlen);
            }
            fprintf(out,"OK\n"); return 0;
        }
        uint64_t bits; if(pm_parse_number(t,c,&bits)!=0){ fprintf(out,"ERR value\n"); return 0; }
        int sz=pm_type_size(t);
        if(pm_write(s->task, addr, &bits, sz)!=0){ fprintf(out,"ERR write\n"); return 0; }
        for(size_t i=0;i<s->n;i++) if(s->cands[i].addr==addr) s->cands[i].last=bits;
        fprintf(out,"OK\n"); return 0;
    }
    if(!strcmp(cmd,"freeze")){
        uint64_t addr=strtoull(a,0,16); pm_type t;
        if(pm_parse_type(b,&t)!=0){ fprintf(out,"ERR type\n"); return 0; }
        uint64_t bits; if(pm_parse_number(t,c,&bits)!=0){ fprintf(out,"ERR value\n"); return 0; }
        if(pm_freeze(s,addr,t,bits)) fprintf(out,"OK\n"); else fprintf(out,"ERR frozenfull\n");
        return 0;
    }
    if(!strcmp(cmd,"unfreeze")){ pm_unfreeze(s, strtoull(a,0,16)); fprintf(out,"OK\n"); return 0; }
    fprintf(out,"ERR cmd\n"); return 0;
}
