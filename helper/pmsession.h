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
