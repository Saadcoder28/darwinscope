#ifndef WORKLOADSUPPORT_H
#define WORKLOADSUPPORT_H

#include "WorkloadRandom.h"

#include <stdbool.h>
#include <stdint.h>

// Runs a program as a series of phases for the sampling experiments, and logs the truth that
// sampled profiles are compared with. The seed fixes the phases: their lengths and what share of
// time each function is meant to get.

typedef struct {
    // The symbol name, so that samples can be matched to it.
    const char *name;
    // Does a fixed amount of work, some microseconds long, this many times.
    void (*work)(long units);
    // 0 or 1. When both are present, every phase moves at least 30% of the time from one group to
    // the other. Give the groups different instructions per cycle to make changes visible there.
    int group;
} wl_function;

// Hands this process over to the profiler that launched it, then runs phases until the profiler
// is gone. Returns only on failure. With steady set there is a single, endless phase.
//
// Never sleeps. It would block if the output were left unread until the pipe is full, so read it
// during long runs: expect up to about 1 KB per phase and per second.
//
// Writes lines to standard output. Times are nanoseconds of CLOCK_UPTIME_RAW, which is
// mach_absolute_time in other units:
//   functions <name>...
//   clock <ns that one reading of the CPU clock takes>
//   unit <CPU ns that one unit of each function took when it was calibrated>...
//   begin <phase> <time> <intended share of each function, in millionths>...
//   total <phase> <time> <CPU ns measured in each function>... <units done by each>... <clock readings>
//   end <phase> <time> <the same>
// A total counts from the start of its phase. It comes about once a second, so that the truth is
// also known for a phase that is cut short. A unit is the same amount of work in every run.
int wl_run(const wl_function *functions, int count, uint64_t seed, bool steady);

#endif
