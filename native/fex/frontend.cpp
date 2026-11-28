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
// Faults: FEXCore's ordered loads and stores need natural alignment within 16
// bytes, and FEXCore fixes an access that faults on it when the frontend hands
// it the SIGBUS. Every other fault in translated code is the guest's, reported
// by the host's fault handler.
#include <FEXCore/Config/Config.h>
#include <FEXCore/Core/Context.h>
#include <FEXCore/Core/CoreState.h>
#include <FEXCore/Core/HostFeatures.h>
#include <FEXCore/Core/HostTimer.h>
#include <FEXCore/Core/SignalDelegator.h>
#include <FEXCore/Core/Thunks.h>
#include <FEXCore/Core/X86Enums.h>
#include <FEXCore/Debug/InternalThreadState.h>
#include <FEXCore/HLE/SyscallHandler.h>
#include <FEXCore/Utils/ArchHelpers/Arm64.h>
#include <FEXCore/Utils/LogManager.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <atomic>
#include <mutex>
#include <vector>
#include <pthread.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/ucontext.h>
#include <mach/mach.h>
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

}  // extern "C"

namespace {

constexpr size_t STUB_PAGE = 16384;
constexpr uint64_t STUB_HLT = 0, STUB_SYSCALL = 16, STUB_HOSTCALL = 32;
const uint8_t HOSTCALL_INSN[2 + 32] = {0x0f, 0x3f, 'c', 's', '2', 'm', 'e', 't', 'a', 'l', ' ', 'h', 'o', 's', 't', 'c', 'a', 'l', 'l'};

FEXCore::Context::Context *g_ctx;
cs2fex_syscall_fn g_syscall;
cs2fex_hostcall_fn g_hostcall;
uint64_t g_stubs;

struct Thread {
    FEXCore::Core::InternalThreadState *fex;
    mach_port_t port;
    pthread_t pthread;
    std::atomic<uint64_t> probe_pc;
    uint8_t *callret;
    FEXCore::Core::CPUState::gdt_segment gdt[32];
    bool leaving;
    uint64_t status;
};

std::mutex g_threads_lock;
std::vector<Thread *> g_threads;
thread_local Thread *t_thread;

constexpr size_t CALLRET_SIZE = FEXCore::Core::InternalThreadState::CALLRET_STACK_SIZE;
constexpr size_t CALLRET_GUARD = 16384;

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

// rdtsc: nanoseconds of CNTVCT_EL0, scaled by its frequency.
void tsc_timer() {
    static const uint64_t zero = 0;
    uint64_t f = 0;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
    auto &t = FEXCore::TSCTimer;
    t.Mrs = 0xd53be040u;
    t.Isb = true;
    t.OffsetAddr = (uint64_t)(uintptr_t)&zero;
    t.Numer = 1000000000u;
    t.Denom = f && f <= UINT32_MAX ? (uint32_t)f : 1000000000u;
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
    r[REG_RAX] = g_syscall(&f);
    Thread *t = t_thread;
    if (t && t->leaving) S.rip = g_stubs + STUB_HLT;
}

class Syscalls final : public FEXCore::HLE::SyscallHandler {
public:
    void HandleSyscall(FEXCore::Core::CpuStateFrame *Frame) override { handle_syscall(Frame); }
    FEXCore::HLE::ExecutableRangeInfo QueryGuestExecutableRange(FEXCore::Core::InternalThreadState *,
                                                                uint64_t Address) override {
        constexpr uint64_t page = 0x1000;
        if (Address < 0x100000000ull) return {Address & ~(page - 1), 0, false};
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
    __uint128_t lo[16], hi[16];
    g_ctx->ReconstructXMMRegisters(t->fex, lo, hi);
    g_hostcall(S.gregs[REG_R11], S.gregs, lo);
    g_ctx->SetXMMRegistersFromState(t->fex, lo, hi);
}

class Thunks final : public FEXCore::ThunkHandler {
public:
    FEXCore::ThunkedFunction *LookupThunk(const FEXCore::IR::SHA256Sum &sum) override {
        if (memcmp(&sum, HOSTCALL_INSN + 2, 32) == 0) return hostcall;
        return nullptr;
    }
};

class Signals final : public FEXCore::SignalDelegator {};

Syscalls g_syscalls;
Thunks g_thunks;
Signals g_signals;

Thread *new_thread() {
    auto *t = new Thread {};
    t->fex = g_ctx->CreateThread();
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
    g_ctx->DestroyThread(t->fex);
    munmap(t->callret, CALLRET_SIZE + 2 * CALLRET_GUARD);
    delete t;
}

struct sigaction g_prev_bus_action, g_prev_segv_action;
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
        const uint64_t pc = mc->__ss.__pc, esr = mc->__es.__esr;
        if (sig == ALIGN_PROBE && t->probe_pc.exchange(0) != pc) return;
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
    if (sig == ALIGN_PROBE) return;
    g_bus_other++;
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
    const useconds_t us = period ? (useconds_t)atoi(period) : 1000;
    for (;;) {
        usleep(us);
        std::scoped_lock lk(g_threads_lock);
        for (Thread *t : g_threads) {
            if (!t->port) continue;
            arm_exception_state64_t es;
            mach_msg_type_number_t n = ARM_EXCEPTION_STATE64_COUNT;
            if (thread_get_state(t->port, ARM_EXCEPTION_STATE64, (thread_state_t)&es, &n) != KERN_SUCCESS) continue;
            if (((es.__esr >> 26) & 0x3f) != 0x24 || (es.__esr & 0x3f) != 0x21) continue;
            arm_thread_state64_t ts;
            n = ARM_THREAD_STATE64_COUNT;
            if (thread_get_state(t->port, ARM_THREAD_STATE64, (thread_state_t)&ts, &n) != KERN_SUCCESS) continue;
            const uint64_t pc = arm_thread_state64_get_pc(ts);
            if (!g_ctx->IsAddressInCodeBuffer(t->fex, pc)) continue;
            if (t->probe_pc.load() == pc) continue;  // already sent
            const uint32_t insn = *(const uint32_t *)pc;
            // Load/store class (op0 x1x0) only.
            if ((insn & 0x0a000000) != 0x08000000) continue;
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
}

}  // namespace

extern "C" {

// Starts FEXCore. Returns 0, or -1 when it cannot run here.
int cs2fex_init(cs2fex_syscall_fn syscall, cs2fex_hostcall_fn host) {
    LogMan::Throw::InstallHandler([](const char *m) { fprintf(stderr, "cs2metal: FEXCore: %s\n", m); });
    LogMan::Msg::InstallHandler([](LogMan::DebugLevels level, const char *m) {
        if (level <= LogMan::ERROR || getenv("CS2METAL_FEX_LOG")) fprintf(stderr, "cs2metal: FEXCore: %s\n", m);
    });
    g_syscall = syscall;
    g_hostcall = host;
    FEXCore::Config::Initialize();
    FEXCore::Config::Set(FEXCore::Config::CONFIG_SOFTWARERNG, "1");
    static const std::pair<const char *, FEXCore::Config::ConfigOption> env_options[] = {
#define OPT_BASE(type, group, enum, json, default) {"FEX_" #enum, FEXCore::Config::ConfigOption::CONFIG_##enum},
#include <FEXCore/Config/ConfigValues.inl>
    };
    for (const auto &[name, option] : env_options)
        if (const char *v = getenv(name)) FEXCore::Config::Set(option, v);
    FEXCore::Config::Set(FEXCore::Config::CONFIG_IS64BIT_MODE, "1");
    FEXCore::Config::Set(FEXCore::Config::CONFIG_INTERPRETER_INSTALLED, "0");
    tsc_timer();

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
