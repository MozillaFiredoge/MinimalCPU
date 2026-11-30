#include "traffic.hpp"
#include <iostream>

int main() {
    Traffic counts;
    counts.sample(true, false, Origin::PageTable, false, 0);
    counts.sample(true, false, Origin::PageTable, false, 0);
    counts.sample(true, true,  Origin::PageTable, false, 0);
    counts.sample(true, true,  Origin::PageTable, true,  0);
    counts.sample(true, true,  Origin::Fetch,     false, 0);
    counts.sample(true, true,  Origin::Data,      false, 1);
    counts.sample(true, true,  Origin::Data,      true,  0);
    counts.sample(false, true, Origin::Fetch,     false, 2);
    if (counts.cycles != 8 || counts.retired != 3 || counts.fetch != 1 ||
        counts.data_reads != 1 || counts.data_writes != 1 ||
        counts.ptw_reads != 1 || counts.ptw_writes != 1) {
        counts.json(std::cerr);
        return 1;
    }
    std::cout << "Traffic monitor passed (including a stalled page-table read and an A/D write)\n";
}
