#ifndef CDARWINSHIM_H
#define CDARWINSHIM_H

#include <mach/mach.h>
#include <stdint.h>
#include <sys/types.h>

// Stack sampling of cooperating test programs.
//
// The profiler never calls task_for_pid. It can only sample a program that it launched itself
// and that hands over its own task port, which needs no entitlement or administrator rights and
// leaves every other process out of reach.

// Called by a test program: gives the launching profiler this process's task port and returns
// once the profiler has accepted it. Returns a Mach error when there is no profiler.
kern_return_t ds_hand_over_task(void);

// Launches the program without this process's environment and waits for it to hand over its task port.
// Its standard output goes to output_fd. Returns 0, or an errno value after killing the program:
// ETIMEDOUT if it handed nothing over in time, EPERM if it handed over some other task.
int ds_launch(const char *path, char *const argv[], int output_fd, uint32_t timeout_ms,
              pid_t *pid, mach_port_t *task);

// Suspends one thread, records its return addresses, innermost first, and resumes it. Does not
// allocate while the thread is suspended. A function that has not yet set up its frame hides its
// caller. Then the caller's address is in *link, the link register, or 0 if that could not be read.
// In a function that has made calls of its own, *link usually points into the function itself.
kern_return_t ds_capture_stack(mach_port_t task, thread_act_t thread, uint64_t *frames,
                               uint32_t capacity, uint32_t *count, uint64_t *link, uint64_t *suspended_ns);

#endif
