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
