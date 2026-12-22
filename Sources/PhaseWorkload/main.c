// Workloads S1 to S3 of docs/research/experiment-methodology.md.
//
//   PhaseWorkload visible <seed>   S1: function mix and instructions per cycle change together
//   PhaseWorkload hidden <seed>    S2: only the function mix changes
//   PhaseWorkload steady <seed>    S3: one endless phase
#include <WorkloadSupport.h>

#include <stdlib.h>
#include <string.h>

#define KEEP(value) __asm__ volatile("" : "+r"(value))

// Independent chains of simple operations: many instructions per cycle. The number makes each
// function different, so that the linker cannot merge them.
#define FAST(n) \
    __attribute__((noinline)) void fast_##n(long units) { \
        uint64_t a = n, b = n + 1, c = n + 2, d = n + 3; \
        for (long i = units * 1000; i > 0; i--) { \
            a += 3; b ^= 5; c += 7; d ^= 9; \
            KEEP(a); KEEP(b); KEEP(c); KEEP(d); \
        } \
    }

// One chain of divisions, each waiting for the last: few instructions per cycle.
#define SLOW(n) \
    __attribute__((noinline)) void slow_##n(long units) { \
        double x = n + 2; \
        for (long i = units * 200; i > 0; i--) { \
            x = (n + 3.0) / x; \
            __asm__ volatile("" : "+w"(x)); \
        } \
    }

#define EACH_10(X) X(0) X(1) X(2) X(3) X(4) X(5) X(6) X(7) X(8) X(9)
#define EACH_NEXT_10(X) X(10) X(11) X(12) X(13) X(14) X(15) X(16) X(17) X(18) X(19)
EACH_10(FAST)
EACH_NEXT_10(FAST)
EACH_10(SLOW)

#define FAST_ENTRY(n) {"fast_" #n, fast_##n, 0},
#define SLOW_ENTRY(n) {"slow_" #n, slow_##n, 1},
static const wl_function mixed[] = {EACH_10(FAST_ENTRY) EACH_10(SLOW_ENTRY)};
static const wl_function alike[] = {EACH_10(FAST_ENTRY) EACH_NEXT_10(FAST_ENTRY)};

int main(int argc, char **argv) {
    if (argc != 3) return 64;
    uint64_t seed = strtoull(argv[2], NULL, 10);
    if (strcmp(argv[1], "visible") == 0) return wl_run(mixed, 20, seed, false);
    if (strcmp(argv[1], "hidden") == 0) return wl_run(alike, 20, seed, false);
    if (strcmp(argv[1], "steady") == 0) return wl_run(mixed, 20, seed, true);
    return 64;
}
