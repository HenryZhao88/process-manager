#include "../pmscan.h"
#include <assert.h>
#include <string.h>
#include <stdio.h>

static uint64_t bits_i32(int32_t v){ uint64_t b=0; memcpy(&b,&v,4); return b; }
static uint64_t bits_f32(float v){ uint64_t b=0; memcpy(&b,&v,4); return b; }
static uint64_t bits_i64(int64_t v){ uint64_t b=0; memcpy(&b,&v,8); return b; }
static uint64_t bits_f64(double v){ uint64_t b=0; memcpy(&b,&v,8); return b; }

struct acc_s { size_t hits[8]; int n; };
void collect(size_t off, uint64_t bits, void *ctx){ (void)bits; struct acc_s *a=ctx; a->hits[a->n++]=off; }
void collectb(size_t off, uint64_t h, void *c){ (void)h; struct acc_s *a=c; a->hits[a->n++]=off; }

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
    // invalid input must be rejected (0 ok / -1 bad contract)
    uint64_t junk;
    assert(pm_parse_number(PM_I32,"abc",&junk)!=0);
    assert(pm_parse_number(PM_I32,"12x",&junk)!=0);
    assert(pm_parse_number(PM_F32,"nope",&junk)!=0);
    // sign-flip ordering: a raw-uint64 compare would get these WRONG
    assert(pm_match(PM_I32,PM_DECREASED, bits_i32(-1), bits_i32(5), 0)==1);   // -1 < 5
    assert(pm_match(PM_I32,PM_INCREASED, bits_i32(-1), bits_i32(5), 0)==0);
    assert(pm_match(PM_F32,PM_DECREASED, bits_f32(-1.0f), bits_f32(1.0f), 0)==1); // -1.0 < 1.0
    // wider types
    assert(pm_parse_number(PM_I64,"-9000000000",&junk)==0 && junk==bits_i64(-9000000000LL));
    assert(pm_match(PM_F64,PM_INCREASED, bits_f64(2.0), bits_f64(1.0), 0)==1);

    // buffer scan
    int32_t arr[5] = {7, 100, 3, 100, 42};
    struct acc_s acc = {{0},0};
    extern void collect(size_t off, uint64_t bits, void *ctx);
    pm_scan_buffer((unsigned char*)arr, sizeof arr, PM_I32, bits_i32(100), collect, &acc);
    assert(acc.n==2);
    assert(acc.hits[0]==4 && acc.hits[1]==12); // byte offsets of the two 100s
    printf("pm_scan_buffer OK\n");

    // bytes/string
    unsigned char pat[16]; size_t pl=0;
    assert(pm_parse_bytes(PM_BYTES,"deadbeef",pat,sizeof pat,&pl)==0 && pl==4);
    assert(pat[0]==0xde && pat[3]==0xef);
    assert(pm_parse_bytes(PM_STR,"hi",pat,sizeof pat,&pl)==0 && pl==2 && pat[0]=='h');
    unsigned char hay[] = {0,'h','i',0,'h','i'};
    struct acc_s acc2 = {{0},0};
    pm_scan_buffer_bytes(hay,sizeof hay,(unsigned char*)"hi",2,collectb,&acc2);
    assert(acc2.n==2 && acc2.hits[0]==1 && acc2.hits[1]==4);
    assert(pm_hash_bytes((unsigned char*)"hi",2)==pm_hash_bytes((unsigned char*)"hi",2));
    assert(pm_hash_bytes((unsigned char*)"hi",2)!=pm_hash_bytes((unsigned char*)"ho",2));
    printf("pm_bytes OK\n");

    printf("pmscan_test OK\n");
    return 0;
}
