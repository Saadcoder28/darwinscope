#ifndef WORKLOADRANDOM_H
#define WORKLOADRANDOM_H

#include <stdint.h>

// SplitMix64: small, and the same sequence for a seed on every system.
static inline uint64_t wl_next(uint64_t *state) {
    uint64_t z = (*state += 0x9e3779b97f4a7c15ULL);
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    return z ^ (z >> 31);
}

// In (0, 1), never exactly 0, so that its logarithm is finite.
static inline double wl_uniform(uint64_t *state) { return ((double)(wl_next(state) >> 11) + 0.5) * 0x1p-53; }

#endif
