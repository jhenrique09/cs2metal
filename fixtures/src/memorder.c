/* memorder: x86's total store order, as two threads see it.
 *
 * Message passing: a writer stores each slot's data and then its flag; a reader
 * reads a slot's flag and then its data. On x86 a reader that sees the flag
 * also sees the data, always. Arm's own order allows the opposite, so a
 * translator that runs this on an Arm processor must keep x86's order, in
 * software (ordered loads and stores) or in hardware (Apple silicon's TSO
 * switch). The program counts the slots read out of order: 0 is the only
 * correct answer. The argument is the number of rounds (default 400).
 */
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define SLOTS 65536u
#define LINE 64

/* Data and flag of a slot on cache lines of their own. */
struct slot {
    volatile uint32_t v;
    char pad[LINE - sizeof(uint32_t)];
} __attribute__((aligned(LINE)));

static struct slot *data, *flag;
static unsigned long rounds = 400;
static atomic_ulong go, written, read_;
static unsigned long out_of_order;

/* Keeps the compiler's order; the processor's is what is tested. */
#define KEEP_ORDER() __asm__ volatile("" ::: "memory")

static void *writer(void *arg) {
    (void)arg;
    for (unsigned long r = 1; r <= rounds; r++) {
        while (atomic_load_explicit(&go, memory_order_acquire) != r) {
        }
        for (uint32_t i = 0; i < SLOTS; i++) {
            data[i].v = (uint32_t)r;
            KEEP_ORDER();
            flag[i].v = (uint32_t)r;
            KEEP_ORDER();
        }
        atomic_store_explicit(&written, r, memory_order_release);
    }
    return NULL;
}

static void *reader(void *arg) {
    (void)arg;
    unsigned long bad = 0;
    for (unsigned long r = 1; r <= rounds; r++) {
        while (atomic_load_explicit(&go, memory_order_acquire) != r) {
        }
        /* Backwards, so that the reader meets the slots the writer is at. */
        for (uint32_t k = 0; k < SLOTS; k++) {
            uint32_t i = SLOTS - 1 - k;
            uint32_t f = flag[i].v;
            KEEP_ORDER();
            uint32_t d = data[i].v;
            KEEP_ORDER();
            if (f == (uint32_t)r && d != (uint32_t)r) bad++;
        }
        atomic_store_explicit(&read_, r, memory_order_release);
    }
    out_of_order = bad;
    return NULL;
}

int main(int argc, char **argv) {
    if (argc > 1) rounds = strtoul(argv[1], NULL, 10);
    if (rounds == 0) rounds = 1;
    data = aligned_alloc(LINE, sizeof(struct slot) * SLOTS);
    flag = aligned_alloc(LINE, sizeof(struct slot) * SLOTS);
    if (!data || !flag) return 2;
    memset((void *)data, 0, sizeof(struct slot) * SLOTS);
    memset((void *)flag, 0, sizeof(struct slot) * SLOTS);

    pthread_t w, rd;
    if (pthread_create(&w, NULL, writer, NULL) || pthread_create(&rd, NULL, reader, NULL)) return 3;
    for (unsigned long r = 1; r <= rounds; r++) {
        atomic_store_explicit(&go, r, memory_order_release);
        while (atomic_load_explicit(&written, memory_order_acquire) != r ||
               atomic_load_explicit(&read_, memory_order_acquire) != r) {
        }
    }
    pthread_join(w, NULL);
    pthread_join(rd, NULL);
    printf("message passing: %lu rounds of %u slots, %lu read out of order\n", rounds, SLOTS, out_of_order);
    return out_of_order == 0 ? 0 : 1;
}
