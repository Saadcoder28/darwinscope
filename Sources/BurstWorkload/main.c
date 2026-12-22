// One process of workload C1 of docs/research/experiment-methodology.md: it computes in bursts and
// sleeps in between. The profiler starts many of them, all writing to one file.
//
//   BurstWorkload <seed> <number of this process>
//
// Writes one line per event, with times in nanoseconds of CLOCK_UPTIME_RAW:
//   process <number> <pid> <mean burst in ns>
//   burst <number> <time> <own CPU time in ns>      a burst starts
//   pause <number> <time> <own CPU time in ns>      it ends
#include <WorkloadRandom.h>

#include <mach/mach_time.h>
#include <math.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

static long number;

static uint64_t uptime(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

// One write per line, so that lines of different processes do not mix.
static void report(const char *event, uint64_t value, uint64_t last) {
    char line[96];
    int length = snprintf(line, sizeof line, "%s %ld %llu %llu\n", event, number, value, last);
    if (write(STDOUT_FILENO, line, (size_t)length) != length) exit(1);
}

static void sleep_until(uint64_t deadline) {
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    uint64_t now = uptime();
    if (deadline > now) mach_wait_until(mach_absolute_time() + (deadline - now) * timebase.denom / timebase.numer);
}

int main(int argc, char **argv) {
    if (argc != 3) return 64;
    number = strtol(argv[2], NULL, 10);
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
    // Mixed once, so that neighbouring seeds and numbers have nothing in common.
    uint64_t state = strtoull(argv[1], NULL, 10) * 1000 + (uint64_t)number;
    state = wl_next(&state);

    // Between 0.2 s and 5 s, evenly on a log scale. Pauses are nine times as long.
    double mean = 0.2e9 * pow(25, wl_uniform(&state));
    report("process", (uint64_t)getpid(), (uint64_t)mean);
    int active = wl_uniform(&state) < 0.1;
    // Every length counts from the planned end of the last one, so that delays do not add up.
    uint64_t deadline = uptime();
    volatile uint64_t work = 0;
    // Adopted by launchd: the profiler is gone.
    while (getppid() != 1) {
        deadline += (uint64_t)(-log(wl_uniform(&state)) * mean * (active ? 1 : 9));
        if (active) {
            report("burst", uptime(), clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID));
            while (uptime() < deadline) {
                for (int i = 0; i < 2000; i++) work += (uint64_t)i;
            }
            report("pause", uptime(), clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID));
        } else {
            sleep_until(deadline);
        }
        active = !active;
    }
    return 0;
}
