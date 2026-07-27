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
    *bits=0; char *e=NULL;
    switch(t){
        case PM_I8:{ long v=strtol(s,&e,0); if(e==s||*e) return -1; int8_t x=(int8_t)v; memcpy(bits,&x,1); return 0; }
        case PM_I16:{ long v=strtol(s,&e,0); if(e==s||*e) return -1; int16_t x=(int16_t)v; memcpy(bits,&x,2); return 0; }
        case PM_I32:{ long v=strtol(s,&e,0); if(e==s||*e) return -1; int32_t x=(int32_t)v; memcpy(bits,&x,4); return 0; }
        case PM_I64:{ long long v=strtoll(s,&e,0); if(e==s||*e) return -1; int64_t x=(int64_t)v; memcpy(bits,&x,8); return 0; }
        case PM_F32:{ float x=strtof(s,&e); if(e==s||*e) return -1; memcpy(bits,&x,4); return 0; }
        case PM_F64:{ double x=strtod(s,&e); if(e==s||*e) return -1; memcpy(bits,&x,8); return 0; }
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
void pm_scan_buffer(const unsigned char *buf, size_t len, pm_type t, uint64_t target,
                    pm_hit_cb cb, void *ctx){
    int sz = pm_type_size(t);
    if(sz<=0) return;
    for(size_t off=0; off+(size_t)sz<=len; off+=sz){
        uint64_t cur=0; memcpy(&cur, buf+off, sz);
        if(pm_match(t, PM_EXACT, cur, 0, target)) cb(off, cur, ctx);
    }
}
