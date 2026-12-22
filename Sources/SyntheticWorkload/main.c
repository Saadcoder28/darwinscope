// A test program for the stack sampler. It divides its CPU time between two functions in a known
// ratio, and stops when the profiler that launched it is gone.
//
//   SyntheticWorkload <percent of time in work_a> [number of threads] [extra frames on each stack]
//
// Before handing itself over it prints the address range of each function:
//   <name> <first address> <end address>
#include <CDarwinShim.h>

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

// One section per function, so that the linker supplies its exact address range.
#define SECTION(name) __attribute__((noinline, section("__TEXT,__" #name ",regular,pure_instructions")))
#define RANGE(name) \
    extern const char name##_start __asm("section$start$__TEXT$__" #name); \
    extern const char name##_end __asm("section$end$__TEXT$__" #name)
RANGE(work_a);
RANGE(work_b);
RANGE(caller);

static uint64_t cpu_time(void) { return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); }

#define SPIN(until) \
    volatile uint64_t value = 0; \
    do { for (int i = 0; i < 2000; i++) value += (uint64_t)i; } while (cpu_time() < (until))

SECTION(work_a) static void work_a(uint64_t until) { SPIN(until); }
SECTION(work_b) static void work_b(uint64_t until) { SPIN(until); }

static uint64_t share_of_a = 50;
static long depth = 0;

SECTION(caller) static void *caller(void *unused) {
    // Each function gets its share of a 2 ms block. Working towards a fixed schedule keeps small
    // overruns from adding up.
    const uint64_t block = 2000000;
    for (uint64_t start = cpu_time(); getppid() != 1; start += block) {
        if (share_of_a > 0) work_a(start + block * share_of_a / 100);
        if (share_of_a < 100) work_b(start + block);
    }
    return unused;
}

// Calls itself until the stack is as deep as asked, then starts the work.
__attribute__((noinline)) static void *nest(void *remaining) {
    long left = (long)remaining;
    void *result = left > 0 ? nest((void *)(left - 1)) : caller(NULL);
    // Something to do after the call, so that it does not become a jump.
    __asm__ volatile("");
    return result;
}

int main(int argc, char **argv) {
    share_of_a = argc > 1 ? strtoull(argv[1], NULL, 10) : 50;
    long threads = argc > 2 ? strtol(argv[2], NULL, 10) : 1;
    depth = argc > 3 ? strtol(argv[3], NULL, 10) : 0;
    if (share_of_a > 100 || threads < 1 || threads > 64 || depth < 0 || depth > 1000) return 64;

    printf("work_a %lu %lu\n", (unsigned long)&work_a_start, (unsigned long)&work_a_end);
    printf("work_b %lu %lu\n", (unsigned long)&work_b_start, (unsigned long)&work_b_end);
    printf("caller %lu %lu\n", (unsigned long)&caller_start, (unsigned long)&caller_end);
    fflush(stdout);

    if (ds_hand_over_task() != KERN_SUCCESS) {
        fprintf(stderr, "SyntheticWorkload: must be launched by the profiler\n");
        return 1;
    }
    for (long i = 1; i < threads; i++) {
        pthread_t thread;
        if (pthread_create(&thread, NULL, depth > 0 ? nest : caller, (void *)depth) != 0) return 1;
    }
    if (depth > 0) nest((void *)depth); else caller(NULL);
    return 0;
}
