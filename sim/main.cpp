#include "Vdut.h"
#include "Vdut_cpu_types.h"
#include "platform.hpp"
#include <array>
#include <charconv>
#include <optional>
#include <poll.h>
#include <string_view>
#include <unistd.h>

// Keep the monitor usable independently of Verilator and check its wire encoding at build time.
static_assert(unsigned(Origin::Fetch) == Vdut_cpu_types::FETCH);
static_assert(unsigned(Origin::Data) == Vdut_cpu_types::DATA);
static_assert(unsigned(Origin::PageTable) == Vdut_cpu_types::PAGE_TABLE);

struct Options {
    std::string image, stats, trace, bus_trace, traps, until_line, timing;
    std::vector<std::pair<std::uint64_t, std::string>> loads;
    bool stop_on_trap = false, uart_stdin = false, full_bus_trace = false;
    std::uint64_t wait = 0, max_cycles = 100000;
};

static std::uint64_t number(std::string_view text) {
    std::uint64_t value = 0;
    auto end = text.data() + text.size();
    int base = 10;
    if (text.substr(0, 2) == "0x") { text.remove_prefix(2); base = 16; }
    const auto parsed = std::from_chars(text.data(), end, value, base);
    if (parsed.ec != std::errc{} || parsed.ptr != end)
        throw std::invalid_argument("invalid unsigned number: " + std::string(text));
    return value;
}

static Options parse(int argc, char** argv) {
    if (argc < 2) throw std::invalid_argument(
        "usage: Vdut IMAGE [--wait N] [--max-cycles N] [--stats FILE] [--trace FILE] "
        "[--bus-trace FILE | --bus-trace-full FILE] [--timing FILE] [--traps FILE] [--stop-on-trap] [--load ADDRESS FILE] "
        "[--until-uart-line TEXT] [--uart-stdin]");
    Options opt;
    opt.image = argv[1];
    for (int i = 2; i < argc; ++i) {
        const std::string key = argv[i];
        if (key == "--stop-on-trap") { opt.stop_on_trap = true; continue; }
        if (key == "--uart-stdin") { opt.uart_stdin = true; continue; }
        if (i + 1 == argc) throw std::invalid_argument("missing value for " + key);
        const std::string value = argv[++i];
        if (key == "--wait") opt.wait = number(value);
        else if (key == "--max-cycles") opt.max_cycles = number(value);
        else if (key == "--stats") opt.stats = value;
        else if (key == "--trace") opt.trace = value;
        else if (key == "--bus-trace" || key == "--bus-trace-full") {
            opt.bus_trace = value;
            opt.full_bus_trace = key == "--bus-trace-full";
        }
        else if (key == "--timing") opt.timing = value;
        else if (key == "--traps") opt.traps = value;
        else if (key == "--until-uart-line") opt.until_line = value;
        else if (key == "--load" && i + 1 < argc) opt.loads.emplace_back(number(value), argv[++i]);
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
    Platform platform(opt.image, sizeof(decltype(Vdut::bus_wdata)));
    for (const auto& load : opt.loads) platform.load(load.first, load.second);
    platform.console.until_line = opt.until_line;
    bool input_open = opt.uart_stdin;
    Traffic counts;
    VerilatedContext context;
    Vdut cpu(&context);
    std::ofstream trace;
    if (!opt.trace.empty()) {
        trace = output(opt.trace);
        trace << "order,pc,insn,next_pc,rd,wdata,branch,taken,store_addr,store_mask,store_data\n";
    }
    std::ofstream bus_log, trap_log, timing;
    std::array<std::uint64_t, 3> stalls{};
    if (!opt.timing.empty()) {
        timing = output(opt.timing);
        timing << "order,cycle,fetch,data_reads,data_writes,ptw_reads,ptw_writes,fetch_wait,data_wait,ptw_wait\n";
    }
    if (!opt.bus_trace.empty()) {
        bus_log = output(opt.bus_trace);
        bus_log << "cycle,kind,addr,strobes,data,error";
        if (opt.full_bus_trace) bus_log << ",read_lanes,atomic";
        bus_log << '\n';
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
    struct Fault { std::uint64_t pc, insn, cause, tval; };
    std::optional<Fault> stopped;
    while (!platform.finished && !platform.console.matched && counts.cycles < opt.max_cycles) {
        if (input_open && (counts.cycles & 4095) == 0) {
            pollfd input{STDIN_FILENO, POLLIN, 0};
            if (poll(&input, 1, 0) > 0) {
                char bytes[128];
                const auto n = read(STDIN_FILENO, bytes, sizeof(bytes));
                if (n <= 0) input_open = false;
                for (ssize_t i = 0; i < n; ++i) platform.receive(bytes[i]);
            }
        }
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
                          bool(cpu.bus_atomic), cpu.bus_rstrb};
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
        if (timing.is_open()) {
            if (cpu.bus_valid && !cpu.bus_ready) ++stalls.at(unsigned(req.kind));
            if (cpu.retire_valid)
                timing << counts.retired << ',' << counts.cycles << ',' << counts.fetch << ','
                       << counts.data_reads << ',' << counts.data_writes << ',' << counts.ptw_reads << ','
                       << counts.ptw_writes << ',' << stalls[0] << ',' << stalls[1] << ',' << stalls[2] << '\n';
        }
        if (bus_log.is_open() && cpu.bus_valid && cpu.bus_ready) {
            bus_log << std::dec << counts.cycles << ',' << unsigned(req.kind) << ',' << std::hex
                    << req.addr << ',' << req.strobes << ',' << (req.strobes ? req.wdata : cpu.bus_rdata)
                    << ',' << unsigned(cpu.bus_error);
            if (opt.full_bus_trace) bus_log << ',' << req.read_lanes << ',' << unsigned(req.atomic);
            bus_log << '\n';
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
    if (timing.is_open()) timing.close();
    if (platform.passed || platform.console.matched) return 0;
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
