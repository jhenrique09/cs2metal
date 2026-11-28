// A spike: run a static x86-64 Linux ELF in a native arm64 macOS process, with
// FEXCore as the translator and a handful of Linux system calls answered here.
// It is the smallest proof that the native route's engine runs on this Mac:
// 16 KiB host pages, no Rosetta, MAP_JIT code. See README.md.
//
//   harness <static-elf> [args...]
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
#include <FEXCore/Utils/LogManager.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <unistd.h>
#include <mach/mach_time.h>

using namespace FEXCore::X86State;

// The two ELF64 records the loader reads; macOS has no <elf.h>.
struct Elf64_Ehdr {
    unsigned char e_ident[16];
    uint16_t e_type, e_machine;
    uint32_t e_version;
    uint64_t e_entry, e_phoff, e_shoff;
    uint32_t e_flags;
    uint16_t e_ehsize, e_phentsize, e_phnum, e_shentsize, e_shnum, e_shstrndx;
};
struct Elf64_Phdr {
    uint32_t p_type, p_flags;
    uint64_t p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, p_align;
};
constexpr uint32_t PT_LOAD = 1;
constexpr uint16_t EM_X86_64 = 62;

namespace {

constexpr uint64_t HOST_PAGE = 16384;
uint64_t g_hlt;  // a guest page holding HLT: rip set there ends the thread's run
FEXCore::Context::Context *g_ctx;
int g_status = -1;

uint64_t round_down(uint64_t v, uint64_t a) { return v & ~(a - 1); }
uint64_t round_up(uint64_t v, uint64_t a) { return (v + a - 1) & ~(a - 1); }

[[noreturn]] void die(const char *what) {
    fprintf(stderr, "harness: %s\n", what);
    exit(70);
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
    hf.SupportsFCMA = feat("hw.optional.arm.FEAT_FCMA");
    hf.SupportsFlagM = feat("hw.optional.arm.FEAT_FlagM");
    hf.SupportsFlagM2 = feat("hw.optional.arm.FEAT_FlagM2");
    hf.SupportsFRINTTS = feat("hw.optional.arm.FEAT_FRINTTS");
    hf.SupportsRPRES = feat("hw.optional.arm.FEAT_RPRES");
    hf.SupportsECV = feat("hw.optional.arm.FEAT_ECV");
    hf.SupportsI8MM = feat("hw.optional.arm.FEAT_I8MM");
    hf.SupportsDotProd = feat("hw.optional.arm.FEAT_DotProd");
    hf.SupportsBF16 = feat("hw.optional.arm.FEAT_BF16");
    hf.SupportsAVX = true;
    hf.SupportsAES256 = hf.SupportsAES;
    hf.SupportsPreserveAllABI = true;
    int ncpu = 1;
    size_t len = sizeof ncpu;
    sysctlbyname("hw.ncpu", &ncpu, &len, nullptr, 0);
    hf.CPUMIDRs.assign((size_t)ncpu, 0x61u << 24);
    hf.ProcessFeatures.HostType = FEXCore::HostFeatures::HostTypeEnum::Linux;
    hf.ProcessFeatures.Is64BitMode = 1;
    return hf;
}

void tsc_timer() {
    static const uint64_t zero = 0;
    uint64_t f = 0;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
    auto &t = FEXCore::TSCTimer;
    t.Mrs = 0xd53be040u;  // CNTVCT_EL0
    t.Isb = true;
    t.OffsetAddr = (uint64_t)(uintptr_t)&zero;
    t.Numer = 1000000000u;
    t.Denom = (uint32_t)f;
}

class Syscalls final : public FEXCore::HLE::SyscallHandler {
public:
    void HandleSyscall(FEXCore::Core::CpuStateFrame *Frame) override {
        auto &S = Frame->State;
        uint64_t *r = S.gregs;
        S.rip += 2;  // FEXCore gives the system call instruction's address
        switch (r[REG_RAX]) {
        case 1:  // write
            r[REG_RAX] = (uint64_t)write((int)r[REG_RDI], (const void *)r[REG_RSI], r[REG_RDX]);
            break;
        case 60:   // exit
        case 231:  // exit_group
            g_status = (int)r[REG_RDI];
            S.rip = g_hlt;
            break;
        default:
            fprintf(stderr, "harness: system call %llu not answered\n", (unsigned long long)r[REG_RAX]);
            r[REG_RAX] = (uint64_t)-38;  // -ENOSYS
        }
    }
    FEXCore::HLE::ExecutableRangeInfo QueryGuestExecutableRange(FEXCore::Core::InternalThreadState *,
                                                                uint64_t Address) override {
        return {round_down(Address, 0x1000), 0x1000, true};
    }
    std::optional<FEXCore::ExecutableFileSectionInfo> LookupExecutableFileSection(FEXCore::Core::InternalThreadState *,
                                                                                   uint64_t) override {
        return std::nullopt;
    }
};

class Thunks final : public FEXCore::ThunkHandler {
public:
    FEXCore::ThunkedFunction *LookupThunk(const FEXCore::IR::SHA256Sum &) override { return nullptr; }
};

class Signals final : public FEXCore::SignalDelegator {};

Syscalls g_syscalls;
Thunks g_thunks;
Signals g_signals;

// Maps a static ELF's PT_LOAD segments into anonymous memory, by copying: the
// file's 4 KiB alignment cannot be mapped directly on 16 KiB host pages.
uint64_t load(const char *path) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) die("cannot open the program");
    Elf64_Ehdr eh;
    if (pread(fd, &eh, sizeof eh, 0) != sizeof eh || memcmp(eh.e_ident, "\177ELF", 4) || eh.e_machine != EM_X86_64)
        die("not an x86-64 ELF");
    // Two passes: reserve the span of every segment at once, since segments
    // 4 KiB apart share a host page, then read each one in.
    Elf64_Phdr ph[64];
    if (eh.e_phnum > 64) die("too many program headers");
    uint64_t lo = UINT64_MAX, hi = 0;
    for (int i = 0; i < eh.e_phnum; i++) {
        if (pread(fd, &ph[i], sizeof ph[i], eh.e_phoff + (off_t)i * eh.e_phentsize) != sizeof ph[i])
            die("short program header");
        if (ph[i].p_type != PT_LOAD) continue;
        lo = std::min(lo, round_down(ph[i].p_vaddr, HOST_PAGE));
        hi = std::max(hi, round_up(ph[i].p_vaddr + ph[i].p_memsz, HOST_PAGE));
    }
    if (mmap((void *)lo, hi - lo, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0) == MAP_FAILED)
        die("cannot map the image");
    for (int i = 0; i < eh.e_phnum; i++) {
        if (ph[i].p_type != PT_LOAD) continue;
        if (pread(fd, (void *)ph[i].p_vaddr, ph[i].p_filesz, ph[i].p_offset) != (ssize_t)ph[i].p_filesz)
            die("short segment");
    }
    close(fd);
    return eh.e_entry;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) die("usage: harness <static-elf> [args...]");
    LogMan::Throw::InstallHandler([](const char *m) { fprintf(stderr, "harness: FEXCore: %s\n", m); });
    LogMan::Msg::InstallHandler([](LogMan::DebugLevels level, const char *m) {
        if (level <= LogMan::ERROR || getenv("HARNESS_FEX_LOG")) fprintf(stderr, "harness: FEXCore: %s\n", m);
    });
    FEXCore::Config::Initialize();
    FEXCore::Config::Set(FEXCore::Config::CONFIG_IS64BIT_MODE, "1");
    FEXCore::Config::Set(FEXCore::Config::CONFIG_SOFTWARERNG, "1");
    tsc_timer();

    uint64_t entry = load(argv[1]);

    void *stub = mmap(nullptr, HOST_PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    *(uint8_t *)stub = 0xf4;
    g_hlt = (uint64_t)stub;

    // The initial stack, as Linux builds it: argc, argv, an empty environment, no auxiliary vector.
    constexpr size_t STACK = 8 << 20;
    auto *stack = (uint8_t *)mmap(nullptr, STACK, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    auto *sp = (uint64_t *)(stack + STACK - 4096);
    int guest_argc = argc - 1;
    uint64_t *w = sp;
    *w++ = (uint64_t)guest_argc;
    for (int i = 1; i < argc; i++) *w++ = (uint64_t)argv[i];
    *w++ = 0;  // argv end
    *w++ = 0;  // envp end
    *w++ = 0;  // AT_NULL
    *w++ = 0;

    g_ctx = FEXCore::Context::Context::CreateNewContext(host_features()).release();
    g_ctx->SetSignalDelegator(&g_signals);
    g_ctx->SetSyscallHandler(&g_syscalls);
    g_ctx->SetThunkHandler(&g_thunks);
    g_ctx->EnableExitOnHLT();
    if (!g_ctx->InitCore()) die("FEXCore did not start");

    auto *thread = g_ctx->CreateThread();
    auto &S = thread->CurrentFrame->State;
    // A flat 64-bit code segment, which FEXCore checks for long mode.
    static FEXCore::Core::CPUState::gdt_segment gdt[32] {};
    S.segment_arrays[FEXCore::Core::CPUState::SEGMENT_ARRAY_INDEX_GDT] = gdt;
    S.cs_idx = 0x33;
    S.ss_idx = 0x2b;
    auto *cs = FEXCore::Core::CPUState::GetSegmentFromIndex(S, S.cs_idx);
    FEXCore::Core::CPUState::SetGDTLimit(cs, 0xF'FFFFU);
    cs->L = 1;
    constexpr size_t CALLRET = FEXCore::Core::InternalThreadState::CALLRET_STACK_SIZE;
    auto *callret = (uint8_t *)mmap(nullptr, CALLRET, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    thread->CallRetStackBase = callret;
    S.callret_sp = (uint64_t)callret + CALLRET / 4;
    S.rip = entry;
    S.gregs[REG_RSP] = (uint64_t)sp;

    uint64_t t0 = mach_absolute_time();
    g_ctx->ExecuteThread(thread);
    uint64_t t1 = mach_absolute_time();
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    fprintf(stderr, "harness: guest exited with %d after %.1f ms\n", g_status,
            (double)(t1 - t0) * tb.numer / tb.denom / 1e6);
    return g_status;
}
