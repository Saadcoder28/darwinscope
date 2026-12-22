#include "CDarwinShim.h"

#include <mach/mach_vm.h>
#include <time.h>

// User addresses fit in 47 bits; the rest can hold a pointer authentication code.
static uint64_t strip(uint64_t address) { return address & 0x00007fffffffffffULL; }

kern_return_t ds_capture_stack(mach_port_t task, thread_act_t thread, uint64_t *frames,
                               uint32_t capacity, uint32_t *count, uint64_t *link, uint64_t *suspended_ns) {
    *count = 0;
    *link = 0;
    *suspended_ns = 0;
    // Suspending a thread of this process could stop the one that has to resume it.
    if (task == mach_task_self()) return KERN_INVALID_ARGUMENT;
#if defined(__arm64__)
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    kern_return_t status = thread_suspend(thread);
    if (status != KERN_SUCCESS) return status;

    arm_thread_state64_t state;
    mach_msg_type_number_t size = ARM_THREAD_STATE64_COUNT;
    status = thread_get_state(thread, ARM_THREAD_STATE64, (thread_state_t)&state, &size);
    if (status == KERN_SUCCESS && capacity > 0) {
        frames[(*count)++] = strip((uint64_t)arm_thread_state64_get_pc(state));
        *link = strip((uint64_t)arm_thread_state64_get_lr(state));
        uint64_t frame = strip((uint64_t)arm_thread_state64_get_fp(state));
        while (*count < capacity && frame != 0 && frame % 8 == 0) {
            uint64_t record[2];  // The caller's frame pointer, then the return address.
            mach_vm_size_t read = 0;
            if (mach_vm_read_overwrite(task, frame, sizeof(record), (mach_vm_address_t)record, &read) != KERN_SUCCESS ||
                read != sizeof(record) || strip(record[1]) == 0) break;
            frames[(*count)++] = strip(record[1]);
            uint64_t next = strip(record[0]);
            if (next <= frame) break;  // Stacks grow down, so a caller's frame is always higher.
            frame = next;
        }
    }
    thread_resume(thread);
    *suspended_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
    return status;
#else
    return KERN_NOT_SUPPORTED;
#endif
}
