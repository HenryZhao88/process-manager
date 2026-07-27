#include "../pmscan.h"
#include <assert.h>
#include <string.h>
#include <stdio.h>

static uint64_t bits_i32(int32_t v){ uint64_t b=0; memcpy(&b,&v,4); return b; }
static uint64_t bits_f32(float v){ uint64_t b=0; memcpy(&b,&v,4); return b; }
static uint64_t bits_i64(int64_t v){ uint64_t b=0; memcpy(&b,&v,8); return b; }
static uint64_t bits_f64(double v){ uint64_t b=0; memcpy(&b,&v,8); return b; }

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
    printf("pmscan_test OK\n");
    return 0;
}
