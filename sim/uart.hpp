#pragma once
#include <cstdint>
#include <deque>
#include <iostream>
#include <string>

// The console, OpenSBI and Linux all access the same NS16550 register file.
class Uart {
public:
    std::string until_line;
    bool matched = false;

    bool irq() const { return ((ier & 2) && tx_pending) || ((ier & 1) && !rx.empty()); }
    void receive(char byte) { rx.push_back(static_cast<std::uint8_t>(byte)); }

    void write(unsigned reg, std::uint8_t value) {
        if ((lcr & 0x80) && reg < 2) {
            (reg == 0 ? dll : dlm) = value;
            return;
        }
        switch (reg) {
        case 0:
            std::cout.put(static_cast<char>(value)).flush();
            if (!until_line.empty()) {
                if (value == '\n') {
                    matched = line.find(until_line) != std::string::npos;
                    line.clear();
                } else if (value != '\r' && line.size() < 4096)
                    line.push_back(static_cast<char>(value));
            }
            tx_pending = true;
            break;
        case 1:
            if ((value & 2) && !(ier & 2)) tx_pending = true;
            ier = value & 0xf;
            break;
        case 2:
            fifo = value & 1;
            if (value & 2) rx.clear();
            break;
        case 3: lcr = value; break;
        case 4: mcr = value; break;
        case 7: scratch = value; break;
        }
    }
    std::uint8_t read(unsigned reg) {
        if ((lcr & 0x80) && reg < 2) return reg == 0 ? dll : dlm;
        switch (reg) {
        case 0: {
            if (rx.empty()) return 0;
            const auto value = rx.front();
            rx.pop_front();
            return value;
        }
        case 1: return ier;
        case 2: {
            unsigned id = 1;
            if ((ier & 1) && !rx.empty()) id = 4;
            else if ((ier & 2) && tx_pending) { id = 2; tx_pending = false; }
            return (fifo ? 0xc0 : 0) | id;
        }
        case 3: return lcr;
        case 4: return mcr;
        case 5: return 0x60 | !rx.empty();
        case 6: return 0xb0; // CTS, DSR and carrier present.
        default: return scratch;
        }
    }
private:
    std::deque<std::uint8_t> rx;
    std::uint8_t dll = 0, dlm = 0, ier = 0, lcr = 0, mcr = 0, scratch = 0, fifo = 0;
    bool tx_pending = false;
    std::string line;
};
