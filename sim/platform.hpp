#pragma once
#include "traffic.hpp"
#include "uart.hpp"
#include <cstdint>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

struct Request {
    Origin kind;
    std::uint64_t addr;
    std::uint64_t wdata;
    unsigned strobes;
    bool atomic;
    unsigned read_lanes;

    bool matches(const Request& other) const {
        return kind == other.kind && addr == other.addr && strobes == other.strobes && read_lanes == other.read_lanes && atomic == other.atomic &&
               (strobes == 0 || wdata == other.wdata);
    }
};

struct Response {
    std::uint64_t data = 0;
    bool error = false;
};

class Platform {
public:
    explicit Platform(const std::string& image, unsigned beat_bytes = 4) : bytes(beat_bytes), ram(128 * 1024 * 1024) {
        load(ram_base, image);
    }
    void load(std::uint64_t address, const std::string& image) {
        std::ifstream file(image, std::ios::binary | std::ios::ate);
        const auto length = file.tellg();
        const auto offset = address - ram_base;
        if (length <= 0 || offset >= ram.size() || std::uint64_t(length) > ram.size() - offset)
            throw std::runtime_error("missing, empty or out-of-RAM image: " + image);
        const auto end = offset + std::uint64_t(length);
        for (const auto& range : loaded)
            if (offset < range.second && range.first < end)
                throw std::runtime_error("overlapping RAM image: " + image);
        file.seekg(0);
        if (!file.read(reinterpret_cast<char*>(ram.data() + offset), length))
            throw std::runtime_error("short image read: " + image);
        loaded.emplace_back(offset, end);
    }

    // Invoked exactly once for an accepted physical transfer.
    Response transfer(const Request& req) {
        if (req.addr & (bytes - 1)) return {0, true};
        const std::uint64_t offset = req.addr - ram_base;
        if (offset < ram.size()) {
            std::uint64_t value = 0;
            for (unsigned lane = 0; lane < bytes; ++lane) {
                value |= std::uint64_t(ram[offset + lane]) << (8 * lane);
                if (req.strobes & (1u << lane))
                    ram[offset + lane] = static_cast<std::uint8_t>(req.wdata >> (8 * lane));
            }
            return {value, false};
        }
        // Page-table and atomic accesses require normal RAM on this single-master platform.
        if (req.kind == Origin::PageTable || req.atomic || req.kind == Origin::Fetch)
            return {0, true};
        std::uint64_t data = 0;
        for (unsigned offset_bytes = 0; offset_bytes < bytes; offset_bytes += 4) {
            const unsigned w = (req.strobes >> offset_bytes) & 15, r = (req.read_lanes >> offset_bytes) & 15;
            if (!(w || r)) continue;
            const Response part = device_word({req.kind, req.addr + offset_bytes, std::uint32_t(req.wdata >> (8 * offset_bytes)),
                                               w, req.atomic, r});
            if (part.error) return part;
            data |= part.data << (8 * offset_bytes);
        }
        return {data, false};
    }

    Uart console;
    void receive(char byte) { console.receive(byte); latch_uart_irq(); }
    bool finished = false, passed = false;
    bool software_interrupt = false;
    std::uint64_t time = 0, timer_compare = UINT64_MAX;
    bool external_irq(unsigned context) const {
        return source_pending && enabled[context] && priority > threshold[context];
    }

private:
    Response device_word(const Request& req) {
        if (req.addr == 0x02000000 && (req.strobes == 0 || req.strobes == 15)) {
            if (req.strobes) software_interrupt = (req.wdata & 1) != 0;
            return {software_interrupt, false};
        }
        if (req.addr == 0x02004000 || req.addr == 0x02004004)
            return timer_word(req, timer_compare);
        if (req.addr == 0x0200bff8 || req.addr == 0x0200bffc)
            return timer_word(req, time);
        if (req.addr >= plic && req.addr < plic + 0x400000)
            return plic_word(req);
        if (req.addr == uart || req.addr == uart + 4) {
            std::uint32_t value = 0;
            for (unsigned lane = 0; lane < 4; ++lane) {
                const unsigned reg = unsigned(req.addr - uart) + lane;
                if (req.strobes & (1u << lane)) console.write(reg, req.wdata >> (8 * lane));
                else if (req.read_lanes & (1u << lane)) value |= std::uint32_t(console.read(reg)) << (8 * lane);
            }
            latch_uart_irq();
            return {value, false};
        }
        if (req.addr == finisher && req.strobes == 15) {
            finished = true;
            passed = req.wdata == 0x5555;
            return {};
        }
        return {0, true};
    }

    // QEMU virt: UART source 10, hart 0 contexts M (0) and S (1).
    static constexpr std::uint32_t plic = 0x0c000000, source_mask = 1u << 10;
    unsigned priority = 0, threshold[2]{};
    bool enabled[2]{}, source_pending = false, in_service = false;

    void latch_uart_irq() {
        if (console.irq() && !in_service) source_pending = true;
    }

    Response plic_word(const Request& req) {
        if (req.strobes != 0 && req.strobes != 15) return {0, true};
        const auto offset = req.addr - plic;
        if (offset == 10 * 4) {
            if (req.strobes) priority = req.wdata & 7;
            return {priority, false};
        }
        if (offset == 0x1000) return {source_pending ? source_mask : 0, false};
        for (unsigned ctx = 0; ctx < 2; ++ctx) {
            if (offset == 0x2000 + ctx * 0x80) {
                if (req.strobes) enabled[ctx] = (req.wdata & source_mask) != 0;
                return {enabled[ctx] ? source_mask : 0, false};
            }
            if (offset == 0x200000 + ctx * 0x1000) {
                if (req.strobes) threshold[ctx] = req.wdata & 7;
                return {threshold[ctx], false};
            }
            if (offset == 0x200004 + ctx * 0x1000) {
                if (req.strobes) {
                    if (req.wdata == 10 && enabled[ctx]) {
                        in_service = false;
                        latch_uart_irq();
                    }
                } else if (source_pending && enabled[ctx] && priority != 0) {
                    source_pending = false;
                    in_service = true;
                    return {10, false};
                }
                return {};
            }
        }
        return {};
    }
    static Response timer_word(const Request& req, std::uint64_t& timer) {
        if (req.strobes != 0 && req.strobes != 15) return {0, true};
        const unsigned shift = (req.addr & 4) ? 32 : 0;
        if (req.strobes) {
            const auto mask = std::uint64_t(UINT32_MAX) << shift;
            timer = (timer & ~mask) | (std::uint64_t(req.wdata) << shift);
        }
        return {static_cast<std::uint32_t>(timer >> shift), false};
    }
    static constexpr std::uint32_t ram_base = 0x80000000;
    static constexpr std::uint32_t uart = 0x10000000;
    static constexpr std::uint32_t finisher = 0x00100000;
    unsigned bytes;
    std::vector<std::uint8_t> ram;
    std::vector<std::pair<std::uint64_t, std::uint64_t>> loaded;
};
