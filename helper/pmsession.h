#ifndef PMSESSION_H
#define PMSESSION_H
#include <stdio.h>
#include <pthread.h>
#include "pmscan.h"
#include "pmmem.h"

typedef struct { uint64_t addr; uint64_t last; } pm_cand;
typedef struct { uint64_t addr; pm_type type; uint64_t bits; int active; } pm_frozen;
typedef struct { mach_port_t task; pm_cand *cands; size_t n, cap; pm_type type; pm_frozen frozen[256]; int frozen_n; pthread_t fthread; int fthread_started; pthread_mutex_t flock; unsigned char pat[256]; size_t patlen; } pm_session;

void pm_session_init(pm_session *s, mach_port_t task);
size_t pm_scan_first(pm_session *s, pm_type t, uint64_t target, size_t limit, int *capped);
size_t pm_scan_first_bytes(pm_session *s, pm_type t, const unsigned char *pat, size_t patlen,
                           size_t limit, int *capped);
size_t pm_scan_next(pm_session *s, pm_op op, uint64_t target);
void pm_freeze(pm_session *s, uint64_t addr, pm_type t, uint64_t bits);
void pm_unfreeze(pm_session *s, uint64_t addr);
int pm_handle_line(pm_session *s, const char *line, FILE *out);

#endif
