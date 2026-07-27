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
