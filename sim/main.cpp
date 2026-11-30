#include "Vdut.h"
#include "Vdut_cpu_types.h"
#include "platform.hpp"
#include <charconv>
#include <optional>
#include <string_view>

// Keep the monitor usable independently of Verilator and check its wire encoding at build time.
static_assert(unsigned(Origin::Fetch) == Vdut_cpu_types::FETCH);
static_assert(unsigned(Origin::Data) == Vdut_cpu_types::DATA);
static_assert(unsigned(Origin::PageTable) == Vdut_cpu_types::PAGE_TABLE);

struct Options {
    std::string image, stats, trace, bus_trace, traps;
    bool stop_on_trap = false;
    std::uint64_t wait = 0, max_cycles = 100000;
};

static std::uint64_t number(std::string_view text) {
    std::uint64_t value = 0;
    auto end = text.data() + text.size();
    const auto parsed = std::from_chars(text.data(), end, value);
    if (parsed.ec != std::errc{} || parsed.ptr != end)
        throw std::invalid_argument("invalid unsigned number: " + std::string(text));
    return value;
}

static Options parse(int argc, char** argv) {
    if (argc < 2) throw std::invalid_argument(
        "usage: Vdut IMAGE [--wait N] [--max-cycles N] [--stats FILE] [--trace FILE] "
        "[--bus-trace FILE] [--traps FILE] [--stop-on-trap]");
    Options opt;
    opt.image = argv[1];
    for (int i = 2; i < argc; ++i) {
        const std::string key = argv[i];
        if (key == "--stop-on-trap") { opt.stop_on_trap = true; continue; }
        if (i + 1 == argc) throw std::invalid_argument("missing value for " + key);
        const std::string value = argv[++i];
        if (key == "--wait") opt.wait = number(value);
        else if (key == "--max-cycles") opt.max_cycles = number(value);
        else if (key == "--stats") opt.stats = value;
        else if (key == "--trace") opt.trace = value;
        else if (key == "--bus-trace") opt.bus_trace = value;
        else if (key == "--traps") opt.traps = value;
        else throw std::invalid_argument("unknown argument: " + key);
    }
    return opt;
}

static std::ofstream output(const std::string& path) {
    std::ofstream stream;
    stream.exceptions(std::ios::badbit | std::ios::failbit);
    stream.open(path);
    return stream;
}

static int run(const Options& opt) {
    Platform platform(opt.image);
    Traffic counts;
    VerilatedContext context;
    Vdut cpu(&context);
    std::ofstream trace;
    if (!opt.trace.empty()) {
        trace = output(opt.trace);
        trace << "order,pc,insn,next_pc,rd,wdata,branch,taken,store_addr,store_mask,store_data\n";
    }
    std::ofstream bus_log, trap_log;
    if (!opt.bus_trace.empty()) {
        bus_log = output(opt.bus_trace);
        bus_log << "cycle,kind,addr,strobes,data,error\n";
    }
    if (!opt.traps.empty()) {
        trap_log = output(opt.traps);
        trap_log << "cycle,epc,cause,tval,target\n";
    }
    cpu.clk = 0;
    cpu.reset = 1;
    cpu.bus_ready = 0;
    cpu.bus_error = 0;
    cpu.bus_rdata = 0;
    cpu.msip = cpu.mtip = cpu.meip = cpu.seip = 0;
    cpu.time_value = 0;
    cpu.eval();
    cpu.clk = 1;
    cpu.eval();
    cpu.reset = 0;

    std::optional<Request> stalled;
    std::uint64_t waits = 0;
    struct Fault { std::uint32_t pc, insn, cause, tval; };
    std::optional<Fault> stopped;
    while (!platform.finished && counts.cycles < opt.max_cycles) {
        cpu.clk = 0;
        cpu.time_value = platform.time;
        cpu.msip = platform.software_interrupt;
        cpu.mtip = platform.time >= platform.timer_compare;
        cpu.meip = platform.external_irq(0);
        cpu.seip = platform.external_irq(1);
        cpu.bus_ready = 0;
        cpu.bus_error = 0;
        cpu.bus_rdata = 0;
        cpu.eval();
        const Request req{static_cast<Origin>(cpu.bus_kind), cpu.bus_addr, cpu.bus_wdata, cpu.bus_wstrb,
                          bool(cpu.bus_atomic)};
        if (stalled && (!cpu.bus_valid || !req.matches(*stalled)))
            throw std::logic_error("physical request changed while stalled");
        if (cpu.bus_valid) {
            if (waits == opt.wait) {
                const Response response = platform.transfer(req);
                cpu.bus_ready = 1;
                cpu.bus_rdata = response.data;
                cpu.bus_error = response.error;
                stalled.reset();
                waits = 0;
            } else {
                stalled = req;
                ++waits;
            }
        }
        cpu.eval();
        counts.sample(cpu.bus_valid, cpu.bus_ready, req.kind, req.strobes != 0, cpu.retire_valid);
        if (bus_log.is_open() && cpu.bus_valid && cpu.bus_ready) {
            bus_log << std::dec << counts.cycles << ',' << unsigned(req.kind) << ',' << std::hex
                    << req.addr << ',' << req.strobes << ',' << (req.strobes ? req.wdata : cpu.bus_rdata)
                    << ',' << unsigned(cpu.bus_error) << '\n';
        }
        if (cpu.trap_valid && trap_log.is_open()) {
            trap_log << std::dec << counts.cycles << ',' << std::hex << cpu.retire_pc << ','
                     << cpu.trap_cause << ',' << cpu.trap_tval << ',' << (cpu.trap_to_s ? "S" : "M") << '\n';
        }
        if (cpu.retire_valid && trace.is_open()) {
            trace << std::dec << counts.retired << ',' << std::hex << cpu.retire_pc << ','
                  << cpu.retire_insn << ',' << cpu.retire_next_pc << ',' << std::dec
                  << unsigned(cpu.retire_rd) << ',' << std::hex << cpu.retire_wdata << ','
                  << unsigned(cpu.retire_branch) << ',' << unsigned(cpu.retire_taken) << ','
                  << cpu.retire_store_addr << ',' << unsigned(cpu.retire_store_mask) << ','
                  << cpu.retire_store_data << '\n';
        }
        if (opt.stop_on_trap && cpu.fault)
            stopped = Fault{cpu.retire_pc, cpu.retire_insn, cpu.trap_cause, cpu.trap_tval};
        cpu.clk = 1;
        cpu.eval();
        ++platform.time;
        if (stopped) break;
    }
    cpu.final();
    if (!opt.stats.empty()) {
        auto stats = output(opt.stats);
        counts.json(stats);
        stats.close();
    }
    if (trace.is_open()) trace.close();
    if (platform.passed) return 0;
    if (stopped) {
        std::cerr << "CPU fault at PC=0x" << std::hex << stopped->pc << " cause=0x" << stopped->cause
                  << " tval=0x" << stopped->tval;
        if (stopped->cause != 1 && stopped->cause != 12) std::cerr << " insn=0x" << stopped->insn;
    } else {
        std::cerr << (platform.finished ? "guest FAIL" : "timeout") << " at PC=0x" << std::hex << cpu.retire_pc
                  << " insn=0x" << cpu.retire_insn;
    }
    std::cerr << '\n';
    return 1;
}

int main(int argc, char** argv) {
    try {
        return run(parse(argc, argv));
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
