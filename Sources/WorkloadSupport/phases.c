#include "WorkloadSupport.h"

#include <CDarwinShim.h>
#include <math.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

enum { MAXIMUM_FUNCTIONS = 64 };
// Every function gets its share of each block, in a new random order.
static const double block_ns = 5e6;

static uint64_t uptime(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static uint64_t cpu_clock(void) { return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); }

// SplitMix64: small, and the same sequence for a seed on every system.
static uint64_t next(uint64_t *state) {
    uint64_t z = (*state += 0x9e3779b97f4a7c15ULL);
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    return z ^ (z >> 31);
}

// In (0, 1), never exactly 0, so that its logarithm is finite.
static double uniform(uint64_t *state) { return ((double)(next(state) >> 11) + 0.5) * 0x1p-53; }

static double normal(uint64_t *state) {
    double radius = sqrt(-2 * log(uniform(state)));
    return radius * cos(2 * M_PI * uniform(state));
}

// Marsaglia and Tsang's method, with their correction for shapes below 1.
static double gamma_sample(uint64_t *state, double shape) {
    if (shape < 1) return gamma_sample(state, shape + 1) * pow(uniform(state), 1 / shape);
    double d = shape - 1.0 / 3, c = 1 / sqrt(9 * d);
    for (;;) {
        double x = normal(state), v = 1 + c * x;
        if (v <= 0) continue;
        v = v * v * v;
        if (log(uniform(state)) < 0.5 * x * x + d - d * v + d * log(v)) return d * v;
    }
}

// Random shares: within each group from a Dirichlet distribution, as in the simulation.
static void draw_shares(uint64_t *state, const wl_function *functions, int count, bool steady,
                        double *weight, double *shares) {
    // Low values give most of the time to a few functions, 1 spreads it out.
    double concentration = steady ? 0.3 : pow(10, 1.5 * (uniform(state) - 1));
    double total[2] = {0, 0};
    for (int i = 0; i < count; i++) {
        // The small addition keeps a group from summing to zero.
        shares[i] = gamma_sample(state, concentration) + 1e-9;
        total[functions[i].group] += shares[i];
    }
    double previous = *weight;
    do { *weight = uniform(state); } while (!steady && previous >= 0 && fabs(*weight - previous) < 0.3);
    for (int i = 0; i < count; i++) {
        int group = functions[i].group;
        double of_group = total[0] == 0 || total[1] == 0 ? 1 : group ? *weight : 1 - *weight;
        shares[i] *= of_group / total[group];
    }
}

// CPU time of one unit of work, the best of several tries.
static double calibrate(const wl_function *function) {
    double best = INFINITY;
    for (int i = 0; i < 5; i++) {
        long units = 16;
        uint64_t start = cpu_clock(), elapsed;
        for (;; units *= 2, start = cpu_clock()) {
            function->work(units);
            elapsed = cpu_clock() - start;
            if (elapsed > 200000) break;
        }
        best = fmin(best, (double)elapsed / (double)units);
    }
    return best;
}

static double clock_cost(void) {
    enum { READINGS = 10000 };
    uint64_t start = cpu_clock();
    for (int i = 0; i < READINGS; i++) (void)cpu_clock();
    return (double)(cpu_clock() - start) / READINGS;
}

typedef struct {
    uint64_t cpu_ns[MAXIMUM_FUNCTIONS], units[MAXIMUM_FUNCTIONS], readings;
} totals;

static void report(const char *event, int phase, const totals *sum, int count) {
    printf("%s %d %llu", event, phase, uptime());
    for (int i = 0; i < count; i++) printf(" %llu", sum->cpu_ns[i]);
    for (int i = 0; i < count; i++) printf(" %llu", sum->units[i]);
    printf(" %llu\n", sum->readings);
    fflush(stdout);
}

int wl_run(const wl_function *functions, int count, uint64_t seed, bool steady) {
    if (count < 1 || count > MAXIMUM_FUNCTIONS) return 64;
    // The same class for every workload, so that they compete for the same kinds of core.
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
    double unit_ns[MAXIMUM_FUNCTIONS], shares[MAXIMUM_FUNCTIONS], owed[MAXIMUM_FUNCTIONS];
    printf("functions");
    for (int i = 0; i < count; i++) {
        unit_ns[i] = calibrate(&functions[i]);
        printf(" %s", functions[i].name);
    }
    printf("\nclock %.1f\nunit", clock_cost());
    for (int i = 0; i < count; i++) printf(" %.2f", unit_ns[i]);
    printf("\n");
    fflush(stdout);
    if (ds_hand_over_task() != KERN_SUCCESS) {
        fprintf(stderr, "This program must be launched by the profiler.\n");
        return 1;
    }

    double weight = -1;
    // Separate sequences, so that the phases do not depend on how many blocks fit in each.
    uint64_t phases = seed, orders = ~seed;
    for (int phase = 0;; phase++) {
        // Phase lengths as in the simulation: 2 s in the middle, with a long tail.
        double seconds = steady ? INFINITY : fmax(0.2, 2 * exp(1.2 * normal(&phases)));
        draw_shares(&phases, functions, count, steady, &weight, shares);
        totals sum = {0};
        int order[MAXIMUM_FUNCTIONS];
        for (int i = 0; i < count; i++) {
            order[i] = i;
            owed[i] = 0;
        }
        uint64_t start = uptime(), reported = start;
        printf("begin %d %llu", phase, start);
        for (int i = 0; i < count; i++) printf(" %.0f", shares[i] * 1e6);
        printf("\n");
        fflush(stdout);

        while ((double)(uptime() - start) < seconds * 1e9) {
            // Adopted by launchd: the profiler is gone.
            if (getppid() == 1) return 0;
            for (int i = count - 1; i > 0; i--) {
                int other = (int)(next(&orders) % (uint64_t)(i + 1)), swap = order[i];
                order[i] = order[other];
                order[other] = swap;
            }
            if (uptime() - reported >= 1000000000) {
                report("total", phase, &sum, count);
                reported = uptime();
            }
            uint64_t before = cpu_clock();
            sum.readings++;
            for (int i = 0; i < count; i++) {
                int f = order[i];
                // What does not add up to a whole unit is carried over to the next block.
                owed[f] += shares[f] * block_ns / unit_ns[f];
                long units = (long)owed[f];
                if (units == 0) continue;
                owed[f] -= (double)units;
                functions[f].work(units);
                uint64_t after = cpu_clock();
                sum.readings++;
                sum.cpu_ns[f] += after - before;
                sum.units[f] += (uint64_t)units;
                before = after;
            }
        }
        report("end", phase, &sum, count);
    }
}
