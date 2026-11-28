// Probe of the kernel features a native arm64 host would rely on: run with no
// argument, it reports cross-architecture support and hardware TSO, then spawns
// itself with 4 KiB pages and reports what that child can map.
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>
#include <libkern/OSCacheControl.h>

extern char **environ;

static void child(const char *path) {
    printf("child: getpagesize=%d vm_page_size=%lu\n", getpagesize(), (unsigned long)vm_page_size);
    int fd = open(path, O_RDONLY);
    // Map one 4 KiB page of a file at a 4 KiB offset, at a 4 KiB-aligned fixed address.
    void *base = mmap(NULL, 0x10000, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    void *at = (char *)base + 0x3000;
    void *m = mmap(at, 0x1000, PROT_READ, MAP_PRIVATE | MAP_FIXED, fd, 0x1000);
    printf("child: file map at +0x3000 off 0x1000: %s\n", m == at ? "ok" : strerror(errno));
    int r = mprotect((char *)base + 0x5000, 0x1000, PROT_READ | PROT_WRITE);
    printf("child: mprotect 4K granule: %s\n", r == 0 ? "ok" : strerror(errno));
    void *low = mmap((void *)0x10000000, 0x1000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0);
    printf("child: map at 0x10000000: %s\n", low == (void *)0x10000000 ? "ok" : strerror(errno));
    void *jit = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
    if (jit == MAP_FAILED) { printf("child: MAP_JIT: %s\n", strerror(errno)); return; }
    pthread_jit_write_protect_np(0);
    uint32_t *code = jit;
    code[0] = 0xd2800540; // mov x0, #42
    code[1] = 0xd65f03c0; // ret
    pthread_jit_write_protect_np(1);
    sys_icache_invalidate(jit, 8);
    printf("child: MAP_JIT call returned %d\n", ((int (*)(void))jit)());
}

int main(int argc, char **argv) {
    if (argc > 1) { child(argv[0]); return 0; }
    printf("parent: getpagesize=%d\n", getpagesize());
    bool (*supported)(uint32_t) = dlsym(RTLD_DEFAULT, "os_cross_arch_is_supported");
    printf("os_cross_arch_is_supported: %s\n", supported ? (supported(1) ? "true" : "false") : "absent");
    kern_return_t (*tso)(uint32_t) = dlsym(RTLD_DEFAULT, "thread_set_x86_64_compat");
    printf("thread_set_x86_64_compat(1): %s", tso ? "" : "absent\n");
    if (tso) printf("kr=%d\n", tso(1));
    void (*x18)(bool) = dlsym(RTLD_DEFAULT, "os_set_custom_x18_abi_enabled");
    printf("os_set_custom_x18_abi_enabled: %s\n", x18 ? "present" : "absent");
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    int r = posix_spawnattr_set_4k_page_size_np(&attr);
    printf("posix_spawnattr_set_4k_page_size_np: %d\n", r);
    pid_t pid;
    char *args[] = { argv[0], "child", NULL };
    r = posix_spawn(&pid, argv[0], NULL, &attr, args, environ);
    if (r) { printf("posix_spawn: %s\n", strerror(r)); return 1; }
    int st; waitpid(pid, &st, 0);
    printf("child status: %d\n", st);
    return 0;
}
