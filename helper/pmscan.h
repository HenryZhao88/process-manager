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

typedef void (*pm_hit_cb)(size_t offset, uint64_t bits, void *ctx);
void pm_scan_buffer(const unsigned char *buf, size_t len, pm_type t, uint64_t target,
                    pm_hit_cb cb, void *ctx);

int pm_parse_bytes(pm_type t, const char *s, unsigned char *out, size_t cap, size_t *len);
uint64_t pm_hash_bytes(const unsigned char *p, size_t len);
typedef void (*pm_hit_bytes_cb)(size_t offset, uint64_t hash, void *ctx);
void pm_scan_buffer_bytes(const unsigned char *buf, size_t len, const unsigned char *pat,
                          size_t patlen, pm_hit_bytes_cb cb, void *ctx);

#endif
