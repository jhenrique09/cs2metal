// A freestanding x86-64 Linux program for the native FEXCore harness: it
// writes, computes with integer, SSE, and x87 arithmetic, and exits with a
// status that proves the arithmetic ran.
typedef unsigned long u64;

static long sys3(long n, long a, long b, long c) {
    long r;
    __asm__ volatile("syscall" : "=a"(r) : "0"(n), "D"(a), "S"(b), "d"(c) : "rcx", "r11", "memory");
    return r;
}

static u64 len(const char *s) { u64 n = 0; while (s[n]) n++; return n; }
static void say(const char *s) { sys3(1, 1, (long)s, (long)len(s)); }

static void put_u64(u64 v) {
    char b[24]; int i = 23; b[i] = 0;
    do { b[--i] = (char)('0' + v % 10); v /= 10; } while (v);
    say(b + i);
}

void _start_c(u64 *sp) {
    u64 argc = sp[0];
    say("hello from x86-64 Linux code, argc=");
    put_u64(argc);
    say("\n");
    u64 fib_a = 0, fib_b = 1;
    for (int i = 0; i < 90; i++) { u64 t = fib_a + fib_b; fib_a = fib_b; fib_b = t; }
    say("fib(90)="); put_u64(fib_a); say("\n");
    volatile double x = 1.0;
    for (int i = 0; i < 1000000; i++) x = x * 1.0000001 + 0.0000001;
    say("sse result*1e6="); put_u64((u64)(x * 1e6)); say("\n");
    volatile long double y = 2.0L;
    long double s = y * y * y; // x87
    say("x87 2^3="); put_u64((u64)s); say("\n");
    sys3(231, fib_a == 2880067194370816120ULL ? 42 : 1, 0, 0);
}

__asm__(".globl _start\n_start:\n  mov %rsp, %rdi\n  and $-16, %rsp\n  call _start_c\n  hlt\n");
