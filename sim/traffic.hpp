#pragma once
#include <cstdint>
#include <ostream>
#include <stdexcept>

enum class Origin : unsigned { Fetch, Data, PageTable };

struct Traffic {
    std::uint64_t cycles = 0, retired = 0, fetch = 0;
    std::uint64_t data_reads = 0, data_writes = 0, ptw_reads = 0, ptw_writes = 0;

    // Called once per active rising edge. Retirement and physical traffic are independent.
    void sample(bool valid, bool ready, Origin origin, bool write, unsigned committed) {
        ++cycles;
        retired += committed;
        if (!(valid && ready)) return;
        switch (origin) {
        case Origin::Fetch:
            if (write) throw std::logic_error("instruction fetch with write strobes");
            ++fetch;
            break;
        case Origin::Data:
            if (write) ++data_writes;
            else ++data_reads;
            break;
        case Origin::PageTable:
            if (write) ++ptw_writes;
            else ++ptw_reads;
            break;
        default:
            throw std::logic_error("unknown bus origin");
        }
    }

    void json(std::ostream& out) const {
        out << "{\n  \"cycles\": " << cycles << ",\n  \"retired\": " << retired
            << ",\n  \"fetch\": " << fetch << ",\n  \"data_reads\": " << data_reads
            << ",\n  \"data_writes\": " << data_writes << ",\n  \"ptw_reads\": " << ptw_reads
            << ",\n  \"ptw_writes\": " << ptw_writes << "\n}\n";
    }
};
