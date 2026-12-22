// cs2metal's FEXCore frontend: the native arm64 host's CPU (docs/NATIVE_ROUTE_DECISION.md).
//
// One FEXCore context serves the process. Each guest thread runs on a host
// thread of its own, as one FEXCore thread made when it starts. The host's
// Linux system call layer, in Rust, answers every guest `syscall` through the
// handler given to cs2fex_init; this file only moves registers.
//
// The guest's rebuilt glibc makes its system calls with `call *%fs:0x20`. The
// slot holds the address of a guest stub, `syscall; ret`, in a page of x86 code
// this file writes: FEXCore translates it like any guest code. The same page
// holds the HLT that ends a thread's run (FEXCore's ExitOnHLT returns from
// ExecuteThread there) and the thunk instruction that the bridges' entries use
// to call host functions.
//
// Memory order: x86 promises total store order, Arm does not. When the host
// carries com.apple.developer.cross-architecture-support, macOS 26 turns on
// the processor's own TSO for a thread (thread_set_x86_64_compat), and every
// thread that runs guest code gets it; FEXCore then emits plain loads and
// stores. Without the entitlement FEXCore keeps the order in software, with
// acquire loads and release stores.
//
// Faults: FEXCore's ordered loads and stores need natural alignment within 16
// bytes, and FEXCore fixes an access that faults on it when the frontend hands
// it the SIGBUS. Every other fault in translated code is the guest's, reported
// by the host's fault handler.
#include <FEXCore/Config/Config.h>
#include <FEXCore/Core/Context.h>
#include <FEXCore/Core/CoreState.h>
#include <FEXCore/Core/DiskCacheFileMapper.h>
#include <FEXCore/Core/HostFeatures.h>
#include <FEXCore/Core/HostTimer.h>
#include <FEXCore/Core/SignalDelegator.h>
#include <FEXCore/Core/Thunks.h>
#include <FEXCore/Core/X86Enums.h>
#include <FEXCore/Debug/InternalThreadState.h>
#include <FEXCore/HLE/SyscallHandler.h>
#include <FEXCore/Utils/ArchHelpers/Arm64.h>
#include <FEXCore/Utils/LogManager.h>
#include <FEXCore/Utils/SHMStats.h>
#include <FEXCore/Utils/Threads.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <array>
#include <atomic>
#include <map>
#include <mutex>
#include <string>
#include <vector>
#include <dlfcn.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/ucontext.h>
#include <mach/mach.h>
#include <crt_externs.h>
#include <mach-o/loader.h>
#include <unistd.h>

using namespace FEXCore::X86State;

extern "C" {

// The registers of a guest system call, laid out as cs2metal_loader::SyscallFrame.
struct Cs2SyscallFrame {
    uint64_t number, arg5, arg4, arg3, arg2, arg1, arg0, saved_rbx, saved_rbp, return_address;
};

typedef uint64_t (*cs2fex_syscall_fn)(Cs2SyscallFrame *frame);

// A host call from a bridge's entry: `id` is what the entry left in R11, and
// `regs` the guest's sixteen general registers, rax first in FEXCore's order;
// `xmm` the low halves of xmm0 to xmm7. It returns nothing: it writes rax (and
// xmm0, rdx) itself.
typedef void (*cs2fex_hostcall_fn)(uint64_t id, uint64_t *regs, __uint128_t *xmm);

// The executable guest mapping `addr` is in: its start and end go to `range`,
// and the result is 1 when the guest may write to it and 0 when not; -1 when
// the address is in none, or the layer cannot say now.
typedef int (*cs2fex_range_fn)(uint64_t addr, uint64_t *range);

}  // extern "C"

namespace {

constexpr size_t STUB_PAGE = 16384;
constexpr uint64_t STUB_HLT = 0, STUB_SYSCALL = 16, STUB_HOSTCALL = 32;
const uint8_t HOSTCALL_INSN[2 + 32] = {0x0f, 0x3f, 'c', 's', '2', 'm', 'e', 't', 'a', 'l', ' ', 'h', 'o', 's', 't', 'c', 'a', 'l', 'l'};

FEXCore::Context::Context *g_ctx;
cs2fex_syscall_fn g_syscall;
cs2fex_range_fn g_range;
cs2fex_hostcall_fn g_hostcall;
uint64_t g_stubs;
// thread_set_x86_64_compat, while the processor keeps x86's memory order for
// every guest thread; null when FEXCore keeps it in software.
kern_return_t (*g_hw_tso)(uint32_t);

struct Thread {
    FEXCore::Core::InternalThreadState *fex;
    mach_port_t port;
    pthread_t pthread;
    std::atomic<uint64_t> probe_pc;
    // In a system call or a host call: not in translated code, so the
    // alignment watch need not look.
    std::atomic<bool> in_host;
    uint64_t stuck_pc, stuck_far, stuck_esr;
    uint64_t failed_pc;
    int failed_probes;
    int stuck_samples;
    uint8_t *callret;
    FEXCore::Core::CPUState::gdt_segment gdt[32];
    bool leaving;
    uint64_t status;
};

// Never destroyed: when the guest exits, exit() runs the static destructors
// while the alignment watch and the guest's own threads still run, and a
// destroyed mutex makes their next lock throw ("mutex lock failed: Invalid
// argument"), which aborts the process as the game quits.
std::mutex &g_threads_lock = *new std::mutex;
std::vector<Thread *> &g_threads = *new std::vector<Thread *>;
thread_local Thread *t_thread;

constexpr size_t CALLRET_SIZE = FEXCore::Core::InternalThreadState::CALLRET_STACK_SIZE;
constexpr size_t CALLRET_GUARD = 16384;

// FEXCore's own threads (its disk cache has one), as pthreads.
class HostThread final : public FEXCore::Threads::Thread {
public:
    HostThread(FEXCore::Threads::ThreadFunc func, void *arg, FEXCore::Threads::Flags flags) {
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        if (flags.LowPriority) pthread_attr_set_qos_class_np(&attr, QOS_CLASS_UTILITY, 0);
        valid = pthread_create(&thread, &attr, func, arg) == 0;
        pthread_attr_destroy(&attr);
    }
    bool joinable() override { return valid; }
    bool join(void **ret) override {
        if (!valid) return false;
        valid = false;
        return pthread_join(thread, ret) == 0;
    }
    bool detach() override {
        if (!valid) return false;
        valid = false;
        return pthread_detach(thread) == 0;
    }
    bool IsSelf() override { return valid && pthread_equal(thread, pthread_self()); }

private:
    pthread_t thread {};
    bool valid = false;
};

fextl::unique_ptr<FEXCore::Threads::Thread> create_host_thread(FEXCore::Threads::ThreadFunc func, void *arg,
                                                               FEXCore::Threads::Flags flags, const char *) {
    return fextl::make_unique<HostThread>(func, arg, flags);
}

bool feat(const char *name) {
    int v = 0;
    size_t n = sizeof v;
    return sysctlbyname(name, &v, &n, nullptr, 0) == 0 && v;
}

FEXCore::HostFeatures host_features() {
    FEXCore::HostFeatures hf {};
    hf.DCacheLineLog2 = 4;
    hf.SupportsCacheMaintenanceOps = true;
    hf.SupportsAES = feat("hw.optional.arm.FEAT_AES");
    hf.SupportsCRC = feat("hw.optional.arm.FEAT_CRC32");
    hf.SupportsSHA = feat("hw.optional.arm.FEAT_SHA1") && feat("hw.optional.arm.FEAT_SHA256");
    hf.SupportsAtomics = feat("hw.optional.arm.FEAT_LSE");
    hf.SupportsAFP = feat("hw.optional.arm.FEAT_AFP");
    hf.SupportsRCPC = feat("hw.optional.arm.FEAT_LRCPC");
    hf.SupportsTSOImm9 = feat("hw.optional.arm.FEAT_LRCPC2");
    hf.SupportsPMULL_128Bit = feat("hw.optional.arm.FEAT_PMULL");
    hf.SupportsCSSC = feat("hw.optional.arm.FEAT_CSSC");
    hf.SupportsFCMA = feat("hw.optional.arm.FEAT_FCMA");
    hf.SupportsFlagM = feat("hw.optional.arm.FEAT_FlagM");
    hf.SupportsFlagM2 = feat("hw.optional.arm.FEAT_FlagM2");
    hf.SupportsFRINTTS = feat("hw.optional.arm.FEAT_FRINTTS");
    hf.SupportsRPRES = feat("hw.optional.arm.FEAT_RPRES");
    hf.SupportsECV = feat("hw.optional.arm.FEAT_ECV");
    hf.SupportsWFXT = false;
    hf.SupportsI8MM = feat("hw.optional.arm.FEAT_I8MM");
    hf.SupportsDotProd = feat("hw.optional.arm.FEAT_DotProd");
    hf.SupportsBF16 = feat("hw.optional.arm.FEAT_BF16");
    hf.SupportsAVX = getenv("CS2METAL_NO_AVX") == nullptr;
    hf.SupportsAES256 = hf.SupportsAES;
    hf.SupportsPreserveAllABI = true;
    int ncpu = 1;
    size_t len = sizeof ncpu;
    if (sysctlbyname("hw.ncpu", &ncpu, &len, nullptr, 0) != 0 || ncpu < 1) ncpu = 1;
    hf.CPUMIDRs.assign((size_t)ncpu, 0x61u << 24);
    hf.ProcessFeatures.HostType = FEXCore::HostFeatures::HostTypeEnum::Linux;
    hf.ProcessFeatures.Is64BitMode = 1;
    return hf;
}

// rdtsc: nanoseconds of CNTVCT_EL0, as the counter times numer / denom. The
// translated code multiplies in 64 bits, so the ratio comes in lowest terms
// (cs2metal_fex::tsc_ratio): with 1,000,000,000 over the counter's 24 MHz the
// product passed 64 bits every 768.6 seconds of the Mac's uptime, and the
// guest's time-stamp counter went back by as much. No offset is added: the
// address of one would be an address of this host in every block that reads
// the counter (native/fex/tsc-without-host-address.patch).
void tsc_timer(uint32_t numer, uint32_t denom) {
    auto &t = FEXCore::TSCTimer;
    t.Mrs = 0xd53be040u;
    t.Isb = true;
    t.OffsetAddr = 0;
    t.Numer = numer ? numer : 1;
    t.Denom = denom ? denom : 1;
}

void handle_syscall(FEXCore::Core::CpuStateFrame *Frame) {
    auto &S = Frame->State;
    uint64_t *r = S.gregs;
    const bool via_slot = S.rip == g_stubs + STUB_SYSCALL;
    Cs2SyscallFrame f {
        r[REG_RAX], r[REG_R9], r[REG_R8], r[REG_R10], r[REG_RDX], r[REG_RSI], r[REG_RDI], r[REG_RBX], r[REG_RBP],
        via_slot ? *(const uint64_t *)r[REG_RSP] : S.rip + 2,
    };
    S.rip += 2;
    Thread *t = t_thread;
    if (t) t->in_host.store(true, std::memory_order_relaxed);
    r[REG_RAX] = g_syscall(&f);
    if (t) t->in_host.store(false, std::memory_order_relaxed);
    if (t && t->leaving) S.rip = g_stubs + STUB_HLT;
}

// The executable guest mapping an address is in, as the system call layer
// knows it. A thread remembers the last few it was told; g_ranges_changed
// counts the times cs2fex_invalidate was called, which the layer does before
// any change to memory that holds guest code, so a remembered mapping is
// forgotten before it can be wrong.
std::atomic<uint64_t> g_ranges_changed {1};

struct KnownRanges {
    struct Range {
        uint64_t base, end;
        bool writable;
    };
    uint64_t as_of = 0;
    size_t next = 0;
    std::array<Range, 8> ranges {};
};
thread_local KnownRanges t_ranges;

class Syscalls final : public FEXCore::HLE::SyscallHandler {
public:
    void HandleSyscall(FEXCore::Core::CpuStateFrame *Frame) override { handle_syscall(Frame); }
    // FEXCore's decoder reads guest code only inside the range it is told,
    // and its disk cache takes a block only if the whole of it lies in one:
    // told a page at a time, the cache missed every block that crosses a
    // page, a tenth of them and the largest. Where the layer does not know
    // the address as executable guest memory (the stubs and trampolines of
    // this file, or its table is being changed), the answer is the page.
    FEXCore::HLE::ExecutableRangeInfo QueryGuestExecutableRange(FEXCore::Core::InternalThreadState *,
                                                                uint64_t Address) override {
        constexpr uint64_t page = 0x1000;
        if (Address < 0x100000000ull) return {Address & ~(page - 1), 0, false};
        if (g_range) {
            auto &known = t_ranges;
            const uint64_t now = g_ranges_changed.load(std::memory_order_acquire);
            if (known.as_of != now) {
                known.ranges.fill({});
                known.as_of = now;
            }
            for (const auto &r : known.ranges)
                if (Address >= r.base && Address < r.end) return {r.base, r.end - r.base, r.writable};
            uint64_t found[2];
            if (const int writable = g_range(Address, found); writable >= 0 && found[0] <= Address && Address < found[1]) {
                known.ranges[known.next] = {found[0], found[1], writable != 0};
                known.next = (known.next + 1) % known.ranges.size();
                return {found[0], found[1] - found[0], writable != 0};
            }
        }
        return {Address & ~(page - 1), page, true};
    }
    std::optional<FEXCore::ExecutableFileSectionInfo> LookupExecutableFileSection(FEXCore::Core::InternalThreadState *,
                                                                                   uint64_t) override {
        return std::nullopt;
    }
};

void hostcall(void *) {
    Thread *t = t_thread;
    auto &S = t->fex->CurrentFrame->State;
    // The handler reads and writes the guest's xmm registers where FEXCore
    // keeps them: without SVE256, which no Apple processor has, their low
    // halves are sixteen 128-bit words in a row and the high halves live
    // apart, untouched. Copying all thirty-two out and back cost more on the
    // render thread than the call it wrapped.
    static_assert(sizeof(S.xmm.sse.data) == 16 * sizeof(__uint128_t));
    static_assert(offsetof(FEXCore::Core::CPUState, xmm) % alignof(__uint128_t) == 0);
    t->in_host.store(true, std::memory_order_relaxed);
    g_hostcall(S.gregs[REG_R11], S.gregs, reinterpret_cast<__uint128_t *>(S.xmm.sse.data));
    t->in_host.store(false, std::memory_order_relaxed);
}

class Thunks final : public FEXCore::ThunkHandler {
public:
    FEXCore::ThunkedFunction *LookupThunk(const FEXCore::IR::SHA256Sum &sum) override {
        if (memcmp(&sum, HOSTCALL_INSN + 2, 32) == 0) return hostcall;
        return nullptr;
    }
};

class Signals final : public FEXCore::SignalDelegator {};

// Never destroyed either, for the same reason: FEXCore calls them from
// threads that outlive exit()'s destructors.
Syscalls &g_syscalls = *new Syscalls;
Thunks &g_thunks = *new Thunks;
Signals &g_signals = *new Signals;

// Gives the calling thread the processor's x86 memory order, when the host
// uses it. All or nothing: translated code is shared by every thread and is
// made without barriers, and a litmus test on an M4 Pro saw message passing
// break whenever either of two threads lacked the switch
// (docs/HARDWARE_TSO_MEASUREMENT_2026-12-02.md). A thread that cannot have it
// must not run guest code.
void hardware_tso_for_this_thread() {
    if (!g_hw_tso) return;
    if (const kern_return_t kr = g_hw_tso(1); kr != KERN_SUCCESS) {
        fprintf(stderr, "cs2metal: fatal: no hardware TSO for a guest thread (thread_set_x86_64_compat: %d)\n", kr);
        abort();
    }
}

// ---- FEXCore's counters ----
//
// CS2METAL_FEX_STATS=<file>: what FEXCore compiled and what its disk cache
// answered, summed over the guest threads, a line every two seconds:
//   <seconds since the start> compiled <blocks> in <ms> ms, <ms> on the
//   busiest thread; cache <hits> hits, <misses> misses, <ms> ms of lookups;
//   <n> blocks not in a thread's own table; <MB> MB of code in <n> buffers
// The time of compiling counts the lookups and the loads of cached blocks,
// as FEXCore counts it. The code is what was written to every code buffer so
// far; a second buffer means the first filled, and what it held is translated
// again (native/fex/larger-code-buffers.patch counts both). FEXCore's errors
// go to the file too: a guest may close the standard error, as the dedicated
// server does.

}  // namespace

// FEXCore's, of native/fex/larger-code-buffers.patch.
extern std::atomic<uint64_t> cs2metal_code_bytes;
extern std::atomic<uint64_t> cs2metal_code_buffers;

namespace {

FILE *g_stats_file;
std::mutex g_stats_lock;
std::vector<FEXCore::SHMStats::ThreadStats *> g_stats;
// What the threads that ended had counted: compile time, the most of it on
// one thread, blocks, hits, misses, lookup time, and the times the thread's
// own table of blocks did not have the one it was to run.
uint64_t g_stats_gone[7];

void *fex_stats(void *) {
    uint64_t hz;
    __asm__("mrs %0, cntfrq_el0" : "=r"(hz));
    const double ms = 1000.0 / (double)(hz ? hz : 1);
    const uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (;;) {
        usleep(2'000'000);
        uint64_t sum[7];
        {
            std::scoped_lock lk(g_stats_lock);
            memcpy(sum, g_stats_gone, sizeof sum);
            for (const auto *s : g_stats) {
                sum[0] += s->AccumulatedJITTime;
                sum[1] = std::max(sum[1], s->AccumulatedJITTime);
                sum[2] += s->AccumulatedJITCount;
                sum[3] += s->AccumulatedDiskCacheHitCount;
                sum[4] += s->AccumulatedDiskCacheMissCount;
                sum[5] += s->AccumulatedDiskCacheLookupTime;
                sum[6] += s->AccumulatedCacheMissCount;
            }
        }
        // The time is FEXCore's, of every entry to its compiler: an entry for a block that is compiled already,
        // which the thread's own table did not have, is in it too.
        fprintf(g_stats_file,
                "%.1f compiled %llu in %.0f ms, %.0f on the busiest thread; cache %llu hits, %llu misses, %.0f ms of lookups; "
                "%llu blocks not in a thread's own table; %.1f MB of code in %llu buffers\n",
                (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e9, (unsigned long long)sum[2], (double)sum[0] * ms,
                (double)sum[1] * ms, (unsigned long long)sum[3], (unsigned long long)sum[4], (double)sum[5] * ms,
                (unsigned long long)sum[6], (double)cs2metal_code_bytes.load(std::memory_order_relaxed) / (1024.0 * 1024.0),
                (unsigned long long)cs2metal_code_buffers.load(std::memory_order_relaxed));
        fflush(g_stats_file);
    }
    return nullptr;
}

// The thread that calls it is the one that runs the new FEXCore thread.
Thread *new_thread() {
    hardware_tso_for_this_thread();
    auto *t = new Thread {};
    t->fex = g_ctx->CreateThread();
    if (g_stats_file) {
        auto *stats = new FEXCore::SHMStats::ThreadStats {};
        t->fex->ThreadStats = stats;
        std::scoped_lock lk(g_stats_lock);
        g_stats.push_back(stats);
    }
    t->callret = (uint8_t *)mmap(nullptr, CALLRET_SIZE + 2 * CALLRET_GUARD, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (t->callret == MAP_FAILED) {
        fprintf(stderr, "cs2metal: fatal: no memory for FEXCore's call stack\n");
        abort();
    }
    t->fex->CallRetStackBase = t->callret + CALLRET_GUARD;
    mprotect(t->fex->CallRetStackBase, CALLRET_SIZE, PROT_READ | PROT_WRITE);
    auto &S = t->fex->CurrentFrame->State;
    S.callret_sp = (uint64_t)t->fex->CallRetStackBase + CALLRET_SIZE / 4;
    S.segment_arrays[FEXCore::Core::CPUState::SEGMENT_ARRAY_INDEX_GDT] = t->gdt;
    S.cs_idx = 0x33;  // Linux's 64-bit user code selector
    S.ss_idx = 0x2b;
    auto *cs = FEXCore::Core::CPUState::GetSegmentFromIndex(S, S.cs_idx);
    FEXCore::Core::CPUState::SetGDTLimit(cs, 0xF'FFFFU);
    cs->L = 1;
    std::scoped_lock lk(g_threads_lock);
    g_threads.push_back(t);
    return t;
}

void destroy_thread(Thread *t) {
    {
        std::scoped_lock lk(g_threads_lock);
        std::erase(g_threads, t);
    }
    auto *stats = t->fex->ThreadStats;
    g_ctx->DestroyThread(t->fex);
    if (stats) {
        std::scoped_lock lk(g_stats_lock);
        std::erase(g_stats, stats);
        g_stats_gone[0] += stats->AccumulatedJITTime;
        g_stats_gone[1] = std::max(g_stats_gone[1], stats->AccumulatedJITTime);
        g_stats_gone[2] += stats->AccumulatedJITCount;
        g_stats_gone[3] += stats->AccumulatedDiskCacheHitCount;
        g_stats_gone[4] += stats->AccumulatedDiskCacheMissCount;
        g_stats_gone[5] += stats->AccumulatedDiskCacheLookupTime;
        g_stats_gone[6] += stats->AccumulatedCacheMissCount;
        delete stats;
    }
    munmap(t->callret, CALLRET_SIZE + 2 * CALLRET_GUARD);
    delete t;
}

struct sigaction g_prev_bus_action, g_prev_segv_action;
void on_where(int, siginfo_t *, void *);
std::atomic<uint64_t> g_bus_fixed, g_bus_other, g_bus_probes;

// The signal the alignment watch sends; see align_watch.
constexpr int ALIGN_PROBE = SIGUSR1;

// SIGBUS or SIGSEGV in translated code: an ordered access that crossed 16
// bytes, which FEXCore rewrites in place and steps over. Anything else goes to
// the handler installed before.
void on_sigbus(int sig, siginfo_t *si, void *ucv) {
    Thread *t = t_thread;
    auto *uc = (ucontext_t *)ucv;
    if (t && uc) {
        auto *mc = uc->uc_mcontext;
        const uint64_t pc = mc->__ss.__pc;
        if (sig == ALIGN_PROBE && t->probe_pc.exchange(0) != pc) return;
        // A probe's own context holds the exception of its delivery, not the
        // fault: the watch recorded that.
        const uint64_t esr = sig == ALIGN_PROBE ? t->stuck_esr : mc->__es.__esr;
        t->stuck_pc = 0;
        if (g_ctx->IsAddressInCodeBuffer(t->fex, pc) && (esr & 0x3f) == 0x21) {
            auto moved = FEXCore::ArchHelpers::Arm64::HandleUnalignedAccess(
                t->fex, FEXCore::ArchHelpers::Arm64::UnalignedHandlerType::HalfBarrier, pc, (uint64_t *)&mc->__ss.__x[0]);
            if (moved) {
                g_bus_fixed++;
                mc->__ss.__pc = pc + *moved;
                return;
            }
        }
    }
    if (sig == ALIGN_PROBE) {
        // The kernel keeps retrying a fault FEXCore cannot mend: a guest access
        // to memory it may not touch, which on Linux is the guest's SIGSEGV.
        // The guest's handlers are not run (as on the Rosetta host): report it
        // and end the process, as an unhandled SIGSEGV would. A probe that
        // finds nothing to mend may have come from an exception long past, so
        // only the third at the same instruction is taken for one.
        if (t && uc) {
            const uint64_t pc = uc->uc_mcontext->__ss.__pc;
            if (t->failed_pc != pc) {
                t->failed_pc = pc;
                t->failed_probes = 0;
            }
            if (++t->failed_probes < 3) {
                t->stuck_pc = 0;
                return;
            }
            char line[192];
            int n = snprintf(line, sizeof line,
                             "cs2metal: fatal fault in guest code, address %#llx, esr %#llx, host instruction %08x\n",
                             (unsigned long long)t->stuck_far, (unsigned long long)t->stuck_esr,
                             *(const uint32_t *)uc->uc_mcontext->__ss.__pc);
            write(2, line, n);
            on_where(sig, si, ucv);
        }
        signal(SIGABRT, SIG_DFL);
        abort();
    }
    g_bus_other++;
    if (t && uc) {
        char line[96];
        int n = snprintf(line, sizeof line, "cs2metal: fatal signal %d in guest code, address %#llx\n", sig,
                         (unsigned long long)(uintptr_t)si->si_addr);
        write(2, line, n);
        on_where(sig, si, ucv);
    }
    const struct sigaction &prev = sig == SIGBUS ? g_prev_bus_action : g_prev_segv_action;
    if (prev.sa_flags & SA_SIGINFO && prev.sa_sigaction) {
        prev.sa_sigaction(sig, si, ucv);
        return;
    }
    signal(sig, SIG_DFL);
}

// macOS does not deliver SIGBUS for an ordered load or store that crosses 16
// bytes in a native arm64 process: it records the alignment fault in the
// thread's exception state and runs the instruction again, for ever (measured
// on an M1 Max with macOS 27.2: ldapur, ldar, and stlur alike). FEXCore's
// translation of x86 memory order uses exactly those instructions and counts on
// the fault to rewrite one that meets a misaligned address. So this thread
// watches the guest threads: one whose last exception is an alignment fault in
// translated code, and that is still at the instruction, gets ALIGN_PROBE, an
// asynchronous signal, which the kernel does deliver; its handler is the one
// SIGBUS would have reached.
void *align_watch(void *) {
    const char *period = getenv("CS2METAL_ALIGN_WATCH_US");
    const useconds_t us = period ? (useconds_t)atoi(period) : 500;
    // A fault that is not an alignment fault is taken for stuck after a fifth
    // of a second on the same instruction and address: a page being read in
    // from a file looks the same for a moment.
    const int other_samples = (int)(200000 / (us ? us : 1)) + 1;
    for (;;) {
        usleep(us);
        std::scoped_lock lk(g_threads_lock);
        for (Thread *t : g_threads) {
            if (!t->port || t->in_host.load(std::memory_order_relaxed)) continue;
            arm_exception_state64_t es;
            mach_msg_type_number_t n = ARM_EXCEPTION_STATE64_COUNT;
            if (thread_get_state(t->port, ARM_EXCEPTION_STATE64, (thread_state_t)&es, &n) != KERN_SUCCESS) continue;
            if (((es.__esr >> 26) & 0x3f) != 0x24) continue;  // a data abort from user code
            arm_thread_state64_t ts;
            n = ARM_THREAD_STATE64_COUNT;
            if (thread_get_state(t->port, ARM_THREAD_STATE64, (thread_state_t)&ts, &n) != KERN_SUCCESS) continue;
            const uint64_t pc = arm_thread_state64_get_pc(ts);
            if (!g_ctx->IsAddressInCodeBuffer(t->fex, pc)) continue;
            if (t->probe_pc.load() == pc) continue;  // already sent
            const uint32_t insn = *(const uint32_t *)pc;
            // Load/store class (op0 x1x0) only.
            if ((insn & 0x0a000000) != 0x08000000) continue;
            // The exception state is the thread's last exception, which may be
            // long past. It is this instruction's for certain when it is an
            // alignment fault at the very address the instruction accesses,
            // its base register plus, for ldapur and stlur, their offset: the
            // thread is then handed over at once. Otherwise a thread is stuck
            // only while it stays on the instruction with the same fault
            // address, for two samples if the fault is an alignment fault.
            const bool alignment = (es.__esr & 0x3f) == 0x21;
            bool certain = false;
            if (alignment) {
                const unsigned rn = (insn >> 5) & 31;
                const uint64_t base = rn == 31 ? arm_thread_state64_get_sp(ts) : ts.__x[rn];
                int64_t offset = 0;
                const uint32_t rcpc2 = insn & 0x3fe00c00;
                if (rcpc2 == 0x19400000 || rcpc2 == 0x19000000) offset = (int64_t)((uint64_t)((insn >> 12) & 0x1ff) << 55) >> 55;
                certain = es.__far == base + (uint64_t)offset;
            }
            if (!certain) {
                const int needed = alignment ? 2 : other_samples;
                if (t->stuck_pc == pc && t->stuck_far == es.__far) {
                    if (++t->stuck_samples < needed) continue;
                } else {
                    t->stuck_pc = pc;
                    t->stuck_far = es.__far;
                    t->stuck_samples = 1;
                    continue;
                }
            }
            t->stuck_far = es.__far;
            t->stuck_esr = es.__esr;
            t->probe_pc.store(pc);
            g_bus_probes++;
            pthread_kill(t->pthread, ALIGN_PROBE);
        }
    }
    return nullptr;
}

// SIGUSR2: where the interrupted guest thread is, for a thread that loops in
// translated code. One line on standard error; the process goes on.
void on_where(int, siginfo_t *, void *ucv) {
    Thread *t = t_thread;
    auto *uc = (ucontext_t *)ucv;
    if (!t || !uc) return;
    auto *mc = uc->uc_mcontext;
    const uint64_t pc = mc->__ss.__pc;
    char line[1024];
    auto &S = t->fex->CurrentFrame->State;
    if (g_ctx->IsAddressInCodeBuffer(t->fex, pc)) {
        const uint64_t rip = g_ctx->RestoreRIPFromHostPC(t->fex, pc);
        const auto &cfg = g_signals.GetConfig();
        uint64_t g[16];
        memcpy(g, S.gregs, sizeof g);
        for (size_t i = 0; i < cfg.SRAGPRCount && i < 16; i++) {
            const unsigned r = cfg.SRAGPRMapping[i];
            g[i] = r == 31 ? mc->__ss.__sp : r == 30 ? mc->__ss.__lr : r == 29 ? mc->__ss.__fp : mc->__ss.__x[r];
        }
        int n = snprintf(line, sizeof line, "cs2metal: guest thread in translated code at rip %#llx, host pc %#llx:",
                         (unsigned long long)rip, (unsigned long long)pc);
        static const char *names[16] = {"rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi",
                                        "r8",  "r9",  "r10", "r11", "r12", "r13", "r14", "r15"};
        for (int i = 0; i < 16 && n < (int)sizeof line - 32; i++)
            n += snprintf(line + n, sizeof line - n, " %s=%llx", names[i], (unsigned long long)g[i]);
        n += snprintf(line + n, sizeof line - n, " (alignment faults fixed %llu, probes %llu, other %llu) code:",
                 (unsigned long long)g_bus_fixed.load(), (unsigned long long)g_bus_probes.load(),
                 (unsigned long long)g_bus_other.load());
        if (getenv("CS2METAL_WHERE_CODE"))
            for (int i = -4; i < 4 && n < (int)sizeof line - 16; i++)
                n += snprintf(line + n, sizeof line - n, " %08x", ((const uint32_t *)pc)[i]);
        snprintf(line + n, sizeof line - n, "\n");
    } else {
        snprintf(line, sizeof line, "cs2metal: guest thread outside translated code, host pc %#llx, last rip %#llx\n",
                 (unsigned long long)pc, (unsigned long long)S.rip);
    }
    write(2, line, strlen(line));
    // Whose handlers the faults reach now: a native library may have put its
    // own over the frontend's.
    for (int sig : {SIGSEGV, SIGBUS}) {
        struct sigaction now {};
        sigaction(sig, nullptr, &now);
        Dl_info di {};
        const void *h = (const void *)now.sa_sigaction;
        const bool named = h && dladdr(h, &di) && di.dli_fname;
        const char *base = named ? strrchr(di.dli_fname, '/') : nullptr;
        snprintf(line, sizeof line, "cs2metal: signal %d goes to %p (%s`%s)%s\n", sig, h,
                 named ? (base ? base + 1 : di.dli_fname) : "?", named && di.dli_sname ? di.dli_sname : "?",
                 h == (const void *)on_sigbus ? ", the frontend's" : "");
        write(2, line, strlen(line));
    }
}

// ---- The guest profile ----
//
// CS2METAL_GUEST_PROFILE=<file>: where the guest threads spend their processor
// time, by guest address. A sampler thread stops each running guest thread for
// a moment, every millisecond (CS2METAL_GUEST_PROFILE_US), and counts where it
// is: the guest rip of the translated block it runs, or, outside translated
// code, the host function (the translator itself, a system call, a host call).
// The counts are written to the file every ten seconds, a line each:
//   G <thread name> <guest rip, hexadecimal> <samples>
//   H <thread name> <host image>`<host symbol> <samples>
// tools/guest-profile.py sums them by guest module.

void *guest_profile(void *arg) {
    const char *path = (const char *)arg;
    const char *period = getenv("CS2METAL_GUEST_PROFILE_US");
    const useconds_t us = period && atoi(period) > 0 ? (useconds_t)atoi(period) : 1000;
    std::map<std::pair<std::string, uint64_t>, uint64_t> guest, host;
    std::map<mach_port_t, std::string> names;
    std::vector<mach_port_t> seen;
    unsigned rounds = 0;
    for (;;) {
        usleep(us);
        {
            std::scoped_lock lk(g_threads_lock);
            seen.clear();
            for (Thread *t : g_threads) {
                const mach_port_t port = t->port;
                if (!port || std::find(seen.begin(), seen.end(), port) != seen.end()) continue;
                seen.push_back(port);
                thread_basic_info_data_t info;
                mach_msg_type_number_t n = THREAD_BASIC_INFO_COUNT;
                if (thread_info(port, THREAD_BASIC_INFO, (thread_info_t)&info, &n) != KERN_SUCCESS) continue;
                if (info.run_state != TH_STATE_RUNNING) continue;
                if (rounds % 1024 == 0 || !names.count(port)) {
                    char name[64] = "";
                    pthread_getname_np(t->pthread, name, sizeof name);
                    for (char *c = name; *c; c++)
                        if (*c == ' ') *c = '_';
                    names[port] = name[0] ? name : "unnamed";
                }
                // Nothing between the suspension and the resumption may take a
                // lock the stopped thread can hold: no allocation.
                if (thread_suspend(port) != KERN_SUCCESS) continue;
                arm_thread_state64_t ts;
                n = ARM_THREAD_STATE64_COUNT;
                const bool got = thread_get_state(port, ARM_THREAD_STATE64, (thread_state_t)&ts, &n) == KERN_SUCCESS;
                const uint64_t pc = got ? arm_thread_state64_get_pc(ts) : 0;
                // A guest thread in a callback from native code has more than
                // one FEXCore thread on its host thread.
                Thread *in = nullptr;
                for (Thread *l : g_threads)
                    if (got && l->port == port && g_ctx->IsAddressInCodeBuffer(l->fex, pc)) in = l;
                const uint64_t rip = in ? g_ctx->RestoreRIPFromHostPC(in->fex, pc) : 0;
                thread_resume(port);
                if (in) guest[{names[port], rip}]++;
                else if (got) host[{names[port], pc}]++;
            }
        }
        if (++rounds % (10'000'000 / us) != 0) continue;
        std::string tmp = std::string(path) + ".part";
        FILE *f = fopen(tmp.c_str(), "w");
        if (!f) continue;
        for (const auto &[k, count] : guest)
            fprintf(f, "G %s %llx %llu\n", k.first.c_str(), (unsigned long long)k.second, (unsigned long long)count);
        std::map<std::pair<std::string, std::string>, uint64_t> by_symbol;
        for (const auto &[k, count] : host) {
            Dl_info di {};
            std::string where = "?";
            if (dladdr((void *)k.second, &di) && di.dli_fname) {
                const char *base = strrchr(di.dli_fname, '/');
                where = std::string(base ? base + 1 : di.dli_fname) + "`" + (di.dli_sname ? di.dli_sname : "?");
            }
            by_symbol[{k.first, where}] += count;
        }
        for (const auto &[k, count] : by_symbol)
            fprintf(f, "H %s %s %llu\n", k.first.c_str(), k.second.c_str(), (unsigned long long)count);
        fclose(f);
        rename(tmp.c_str(), path);
    }
    return nullptr;
}

// ---- Calls from native code into guest code ----
//
// A native library calls a guest callback through one of 4096 trampolines,
// assembled below: trampoline i puts i in x16 and branches to the dispatcher,
// which saves the argument registers and calls cs2fex_trampoline_entry. That
// runs the guest function nested in the guest thread that is in a host call on
// this host thread, as a FEXCore thread of its own (a level), with the
// arguments moved from AAPCS64 to the x86-64 System V convention, and its
// return address the HLT stub, where FEXCore leaves ExecuteThread.

constexpr size_t TRAMPOLINES = 4096;
std::atomic<uint64_t> g_trampoline_targets[TRAMPOLINES];
std::atomic<size_t> g_trampolines_used;
thread_local std::vector<Thread *> *t_levels;

uint64_t call_guest(uint64_t rip, const uint64_t *ints, const __uint128_t *floats, uint64_t *rdx, __uint128_t *xmm0, __uint128_t *xmm1) {
    Thread *outer = t_thread;
    if (!outer) {
        fprintf(stderr, "cs2metal: a host thread without guest state called the guest function %#llx\n", (unsigned long long)rip);
        abort();
    }
    if (!t_levels) t_levels = new std::vector<Thread *>();
    Thread *t = nullptr;
    for (Thread *l : *t_levels)
        if (l != outer && !l->leaving && l->status == 1) { t = l; break; }
    if (!t) {
        t = new_thread();
        t->port = pthread_mach_thread_np(pthread_self());
        t->pthread = pthread_self();
        t_levels->push_back(t);
    }
    t->status = 0;  // in use
    auto &O = outer->fex->CurrentFrame->State;
    auto &S = t->fex->CurrentFrame->State;
    S.fs_cached = O.fs_cached;
    S.gs_cached = O.gs_cached;
    // Below the outer guest frame and its red zone, 16-byte aligned for the
    // callee: return address at rsp, the seventh and eighth arguments above it.
    uint64_t sp = ((O.gregs[REG_RSP] - 512) & ~0xfULL) - 24;
    ((uint64_t *)sp)[0] = g_stubs + STUB_HLT;
    ((uint64_t *)sp)[1] = ints[6];
    ((uint64_t *)sp)[2] = ints[7];
    S.gregs[REG_RSP] = sp;
    S.gregs[REG_RDI] = ints[0];
    S.gregs[REG_RSI] = ints[1];
    S.gregs[REG_RDX] = ints[2];
    S.gregs[REG_RCX] = ints[3];
    S.gregs[REG_R8] = ints[4];
    S.gregs[REG_R9] = ints[5];
    S.gregs[REG_RAX] = 8;  // vector registers used, as for a variadic callee
    S.rip = rip;
    __uint128_t lo[16], hi[16];
    g_ctx->ReconstructXMMRegisters(t->fex, lo, hi);
    for (int i = 0; i < 8; i++) lo[i] = floats[i];
    g_ctx->SetXMMRegistersFromState(t->fex, lo, hi);
    S.callret_sp = (uint64_t)t->fex->CallRetStackBase + CALLRET_SIZE / 4;
    t_thread = t;
    g_ctx->ExecuteThread(t->fex);
    t_thread = outer;
    g_ctx->ReconstructXMMRegisters(t->fex, lo, hi);
    *rdx = S.gregs[REG_RDX];
    *xmm0 = lo[0];
    *xmm1 = lo[1];
    t->status = 1;  // free
    return S.gregs[REG_RAX];
}

}  // namespace

extern "C" uint64_t cs2fex_trampoline_entry(uint64_t id, uint64_t *ints, __uint128_t *floats) {
    const uint64_t rip = id < TRAMPOLINES ? g_trampoline_targets[id].load() : 0;
    uint64_t rdx = 0;
    __uint128_t x0 = 0, x1 = 0;
    const uint64_t rax = call_guest(rip, ints, floats, &rdx, &x0, &x1);
    ints[1] = rdx;
    floats[0] = x0;
    floats[1] = x1;
    return rax;
}

__asm__(R"(
    .text
    .p2align 2
_cs2fex_dispatch:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    sub sp, sp, #192
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    stp q0, q1, [sp, #64]
    stp q2, q3, [sp, #96]
    stp q4, q5, [sp, #128]
    stp q6, q7, [sp, #160]
    mov x0, x16
    mov x1, sp
    add x2, sp, #64
    bl _cs2fex_trampoline_entry
    ldr x1, [sp, #8]
    ldp q0, q1, [sp, #64]
    mov sp, x29
    ldp x29, x30, [sp], #16
    ret

    .globl _cs2fex_trampolines
    .p2align 3
_cs2fex_trampolines:
    .set cs2fex_i, 0
    .rept 4096
    movz x16, #(cs2fex_i)
    b _cs2fex_dispatch
    .set cs2fex_i, cs2fex_i + 1
    .endr
)");

extern "C" char cs2fex_trampolines[];

extern "C" {

// A native function pointer that, called by native code on a thread that is in
// a host call, runs the guest function at rip. 0 when the 4096 are used up.
uint64_t cs2fex_guest_trampoline(uint64_t rip) {
    const size_t n = g_trampolines_used.load();
    for (size_t i = 0; i < n; i++)
        if (g_trampoline_targets[i].load() == rip) return (uint64_t)(cs2fex_trampolines + 8 * i);
    const size_t i = g_trampolines_used.fetch_add(1);
    if (i >= TRAMPOLINES) return 0;
    g_trampoline_targets[i].store(rip);
    return (uint64_t)(cs2fex_trampolines + 8 * i);
}

}  // extern "C"

extern "C" {

// The identity of this build of the host: the UUID the linker gave its
// executable, as 32 hexadecimal digits and a NUL, or an empty string. FEXCore
// is linked in, so two builds that translate differently differ in it.
void cs2fex_host_id(char *id) {
    id[0] = 0;
    const auto *header = (const mach_header_64 *)_NSGetMachExecuteHeader();
    if (!header || header->magic != MH_MAGIC_64) return;
    const auto *command = (const load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (command->cmd == LC_UUID) {
            const auto *uuid = (const uuid_command *)command;
            for (int b = 0; b < 16; b++) snprintf(id + 2 * b, 3, "%02x", uuid->uuid[b]);
            return;
        }
        command = (const load_command *)((const char *)command + command->cmdsize);
    }
}

// Starts FEXCore. Returns 0, or -1 when it cannot run here. `range` may be
// null: FEXCore is then told a page at a time. rdtsc gives the host's counter
// times tsc_numer / tsc_denom. `translations`, when not null, is a directory
// of this build's own, ending in a slash, where FEXCore's disk cache keeps
// its translations from one run to the next
// (docs/TRANSLATION_CACHE_DECISION.md); FEX_DISKCACHE=0 in the environment
// still turns the cache off.
int cs2fex_init(cs2fex_syscall_fn syscall, cs2fex_hostcall_fn host, cs2fex_range_fn range, uint32_t tsc_numer, uint32_t tsc_denom,
                const char *translations) {
    LogMan::Throw::InstallHandler([](const char *m) { fprintf(stderr, "cs2metal: FEXCore: %s\n", m); });
    LogMan::Msg::InstallHandler([](LogMan::DebugLevels level, const char *m) {
        if (level <= LogMan::ERROR || getenv("CS2METAL_FEX_LOG")) fprintf(stderr, "cs2metal: FEXCore: %s\n", m);
        if (level <= LogMan::ERROR && g_stats_file) {
            fprintf(g_stats_file, "FEXCore: %s\n", m);
            fflush(g_stats_file);
        }
    });
    g_syscall = syscall;
    g_hostcall = host;
    g_range = range;
    FEXCore::Threads::Thread::SetInternalPointers({.CreateThread = create_host_thread, .CleanupAfterFork = [] {}});
    FEXCore::Config::Initialize();
    FEXCore::Config::Set(FEXCore::Config::CONFIG_SOFTWARERNG, "1");
    // The processor's memory order, if this process may have it: the call
    // succeeds only with the cross-architecture entitlement. FEXCore is told
    // below, as FEX's own frontend tells it on Linux hosts with hardware TSO.
    // CS2METAL_NO_HW_TSO=1 keeps the software order, to compare the two.
    if (const char *off = getenv("CS2METAL_NO_HW_TSO"); !off || !*off || strcmp(off, "0") == 0) {
        auto set = reinterpret_cast<kern_return_t (*)(uint32_t)>(dlsym(RTLD_DEFAULT, "thread_set_x86_64_compat"));
        if (set && set(1) == KERN_SUCCESS) g_hw_tso = set;
    }
    if (translations && *translations) {
        // FEXCore keys what it keeps by its options and the processor's
        // features. Two things this frontend decides change the code as well
        // and are not among them, so they name the directory: whether the
        // processor keeps x86's memory order, without which a block carries
        // FEXCore's own ordering, and the ratio rdtsc scales the timer by.
        char kept[64];
        snprintf(kept, sizeof kept, "%s-order-%u-%u/", g_hw_tso ? "processor" : "software", tsc_numer ? tsc_numer : 1,
                 tsc_denom ? tsc_denom : 1);
        FEXCore::Config::Set(FEXCore::Config::CONFIG_DISKCACHE, "1");
        FEXCore::Config::Set(FEXCore::Config::CONFIG_DISKCACHEPATH, std::string(translations) + kept);
        // The cache's file is read through a mapping, not a read for every
        // block: all of it that may ever be, since the file grows.
        FEXCore::DiskCache::SetFileMapper([](FEXCore::File::File::FileHandleType file, uint64_t size) -> void * {
            void *at = mmap(nullptr, size, PROT_READ, MAP_SHARED, file, 0);
            return at == MAP_FAILED ? nullptr : at;
        });
    }
    static const std::pair<const char *, FEXCore::Config::ConfigOption> env_options[] = {
#define OPT_BASE(type, group, enum, json, default) {"FEX_" #enum, FEXCore::Config::ConfigOption::CONFIG_##enum},
#include <FEXCore/Config/ConfigValues.inl>
    };
    for (const auto &[name, option] : env_options)
        if (const char *v = getenv(name)) FEXCore::Config::Set(option, v);
    {
        const char *tso = getenv("FEX_TSOENABLED");
        const bool none = !g_hw_tso && tso && strcmp(tso, "0") == 0;
        fprintf(stderr, "cs2metal: memory order: %s\n",
                g_hw_tso ? "the processor's (hardware TSO)"
                : none   ? "none (FEX_TSOENABLED=0): x86 programs may see their stores out of order"
                         : "FEXCore's, in software");
    }
    FEXCore::Config::Set(FEXCore::Config::CONFIG_IS64BIT_MODE, "1");
    FEXCore::Config::Set(FEXCore::Config::CONFIG_INTERPRETER_INSTALLED, "0");
    tsc_timer(tsc_numer, tsc_denom);
    if (const char *stats = getenv("CS2METAL_FEX_STATS"); stats && *stats) {
        g_stats_file = fopen(stats, "w");
        if (!g_stats_file) fprintf(stderr, "cs2metal: FEXCore's counters are not written: cannot open %s\n", stats);
    }

    void *stubs = mmap(nullptr, STUB_PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (stubs == MAP_FAILED) return -1;
    g_stubs = (uint64_t)stubs;
    auto *p = (uint8_t *)stubs;
    p[STUB_HLT] = 0xf4;
    const uint8_t sys[] = {0x0f, 0x05, 0xc3};  // syscall; ret
    memcpy(p + STUB_SYSCALL, sys, sizeof sys);
    memcpy(p + STUB_HOSTCALL, HOSTCALL_INSN, sizeof HOSTCALL_INSN);
    mprotect(stubs, STUB_PAGE, PROT_READ);

    g_ctx = FEXCore::Context::Context::CreateNewContext(host_features()).release();
    g_ctx->SetSignalDelegator(&g_signals);
    g_ctx->SetSyscallHandler(&g_syscalls);
    g_ctx->SetThunkHandler(&g_thunks);
    g_ctx->EnableExitOnHLT();
    // Before any code is translated: no barriers in it from here on.
    if (g_hw_tso) g_ctx->SetHardwareTSOSupport(true);
    if (!g_ctx->InitCore()) return -1;

    struct sigaction sa {};
    sa.sa_sigaction = on_sigbus;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_NODEFER;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGBUS, &sa, &g_prev_bus_action);
    sigaction(SIGSEGV, &sa, &g_prev_segv_action);
    struct sigaction probe = sa;
    probe.sa_flags = SA_SIGINFO | SA_RESTART;
    sigaction(ALIGN_PROBE, &probe, nullptr);
    pthread_t watch;
    pthread_create(&watch, nullptr, align_watch, nullptr);
    pthread_detach(watch);
    if (g_stats_file) {
        pthread_t stats;
        pthread_create(&stats, nullptr, fex_stats, nullptr);
        pthread_detach(stats);
    }
    if (const char *profile = getenv("CS2METAL_GUEST_PROFILE"); profile && *profile) {
        pthread_t sampler;
        pthread_create(&sampler, nullptr, guest_profile, (void *)profile);
        pthread_detach(sampler);
    }
    struct sigaction where {};
    where.sa_sigaction = on_where;
    where.sa_flags = SA_SIGINFO | SA_RESTART;
    sigemptyset(&where.sa_mask);
    sigaction(SIGUSR2, &where, nullptr);
    return 0;
}

// The guest address of the system call stub, for the slot at fs:0x20.
uint64_t cs2fex_syscall_stub(void) { return g_stubs + STUB_SYSCALL; }

// The guest address of the host call instruction, which a bridge entry jumps
// to with its id in R11.
uint64_t cs2fex_hostcall_stub(void) { return g_stubs + STUB_HOSTCALL; }

// Runs a guest thread on the calling host thread, from rip with stack rsp and
// fs base fs, every other register zero, until it ends with cs2fex_leave.
// Returns the status it gave.
uint64_t cs2fex_run(uint64_t rip, uint64_t rsp, uint64_t fs) {
    Thread *t = new_thread();
    t->port = pthread_mach_thread_np(pthread_self());
    t->pthread = pthread_self();
    Thread *outer = t_thread;
    t_thread = t;
    auto &S = t->fex->CurrentFrame->State;
    S.rip = rip;
    S.gregs[REG_RSP] = rsp;
    S.fs_cached = fs;
    // A synchronous fault whose signal is blocked is retried by the kernel for
    // ever: the faults translated code depends on must reach their handlers.
    sigset_t faults, old;
    sigemptyset(&faults);
    sigaddset(&faults, SIGBUS);
    sigaddset(&faults, SIGSEGV);
    sigaddset(&faults, SIGILL);
    sigaddset(&faults, SIGTRAP);
    pthread_sigmask(SIG_UNBLOCK, &faults, &old);
    if (getenv("CS2METAL_FEX_LOG")) {
        fprintf(stderr, "cs2metal: FEXCore thread starts; SIGBUS was %s\n", sigismember(&old, SIGBUS) ? "blocked" : "open");
    }
    g_ctx->ExecuteThread(t->fex);
    const uint64_t status = t->status;
    if (!t->leaving) fprintf(stderr, "cs2metal: FEXCore left guest code at %#llx unasked\n", (unsigned long long)S.rip);
    t_thread = outer;
    destroy_thread(t);
    return status;
}

// From inside a system call: the calling guest thread ends when the call returns.
void cs2fex_leave(uint64_t status) {
    if (t_thread) {
        t_thread->leaving = true;
        t_thread->status = status;
    }
}

void cs2fex_set_fs(uint64_t fs) {
    if (t_thread) t_thread->fex->CurrentFrame->State.fs_cached = fs;
}

uint64_t cs2fex_fs(void) { return t_thread ? t_thread->fex->CurrentFrame->State.fs_cached : 0; }

// The calling thread's guest general registers, in FEXCore's order (rax, rcx,
// rdx, rbx, rsp, rbp, rsi, rdi, r8 to r15), or null outside guest code.
uint64_t *cs2fex_regs(void) { return t_thread ? t_thread->fex->CurrentFrame->State.gregs : nullptr; }

// Drops every translation of guest code in [addr, addr + len).
void cs2fex_invalidate(uint64_t addr, uint64_t len) {
    g_ranges_changed.fetch_add(1, std::memory_order_release);
    if (!g_ctx) return;
    std::scoped_lock lk(g_ctx->GetCodeInvalidationMutex());
    g_ctx->InvalidateCodeBuffersCodeRange(addr, len);
    std::scoped_lock all(g_threads_lock);
    for (Thread *t : g_threads) g_ctx->InvalidateThreadCachedCodeRange(t->fex, addr, len);
}

// Whether pc lies in translated code of the calling thread, for the fault handler.
int cs2fex_pc_in_code(uint64_t pc) { return t_thread && g_ctx->IsAddressInCodeBuffer(t_thread->fex, pc); }

// The guest rip of a host pc in translated code, for the fault report.
uint64_t cs2fex_guest_rip(uint64_t pc) { return t_thread ? g_ctx->RestoreRIPFromHostPC(t_thread->fex, pc) : 0; }

}  // extern "C"
