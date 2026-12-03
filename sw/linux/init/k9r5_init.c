// K9R5 Linux in simulation: /init of the min variant.
//
// The kernel runs it as soon as it has booted (rdinit=/init). It prints the
// cycle, instruction and time counters at that point, which is the cost of the
// boot on the simulated hardware, then the pass marker the testbench waits for
// (+UART_PASS=K9R5_LINUX_PASS). As PID 1 it must never exit, so it then sleeps.

#include <stdint.h>
#include <stdio.h>
#include <sys/utsname.h>
#include <unistd.h>

static inline uint64_t rdcycle(void) {
    uint64_t v;
    asm volatile("rdcycle %0" : "=r"(v));
    return v;
}
static inline uint64_t rdinstret(void) {
    uint64_t v;
    asm volatile("rdinstret %0" : "=r"(v));
    return v;
}
static inline uint64_t rdtime(void) {
    uint64_t v;
    asm volatile("rdtime %0" : "=r"(v));
    return v;
}

int main(void) {
    // Read first: printing costs cycles too
    uint64_t cycles = rdcycle(), instret = rdinstret(), time = rdtime();
    struct utsname u;

    if (uname(&u) == 0) printf("K9R5 /init on %s %s %s\n", u.sysname, u.release, u.machine);
    printf("K9R5 boot: cycle %llu instret %llu time %llu\n", (unsigned long long)cycles,
           (unsigned long long)instret, (unsigned long long)time);
    printf("K9R5_LINUX_PASS\n");
    fflush(stdout);
    for (;;) pause();
}
