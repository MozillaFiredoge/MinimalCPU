module rv32_priv #(parameter int XLEN = 32) (
    input logic clk, reset, retire,
    input cpu_types::system_t sys,
    input logic [31:0] insn,
    input logic [XLEN-1:0] rs1,
    input logic [63:0] time_value,
    input logic msip, mtip, meip, seip,
    input logic trap,
    input logic [XLEN-1:0] cause, epc, tval,
    output cpu_types::priv_t mode, data_mode,
    output logic [XLEN-1:0] satp, csr_data, return_pc, vector_pc,
    output logic sum, mxr, illegal, irq_valid, wake, translation_flush,
    output logic [4:0] irq_code,
    output logic to_supervisor
);
    import cpu_types::*;
    localparam logic [XLEN-1:0] MSTATUS_MASK = XLEN'(32'h007e19aa), SSTATUS_MASK = XLEN'(32'h000c0122);
    localparam logic [XLEN-1:0] IRQ_MASK = XLEN'(32'h00000aaa), S_IRQ_MASK = XLEN'(32'h00000222);
    logic [XLEN-1:0] status, mie, sw_pending, pending, medeleg, mideleg;
    logic [XLEN-1:0] mtvec, stvec, mepc, sepc, mcause, scause, mtval, stval, mscratch, sscratch;
    logic [2:0] mcounteren, scounteren, inhibit;
    logic [63:0] cycles, instret;
    logic [11:0] addr;
    logic [XLEN-1:0] operand, old_for_write, new_value, eligible_m, eligible_s, eligible, tvec;
    logic known, writing, counter_allowed;
    logic [63:0] new64;
    assign new64 = 64'(new_value);
    assign addr = insn[31:20];
    assign writing = insn[13:12] == 1 || insn[19:15] != 0;
    // One address space at a time (ASIDLEN=0). Only a committed write/fence can flush.
    assign translation_flush = retire && (sys == SFENCE || (sys == CSR && writing && addr == 12'h180));
    assign operand = insn[14] ? XLEN'(insn[19:15]) : rs1;
    assign sum = status[18];
    assign mxr = status[19];
    assign data_mode = mode == MACHINE && status[17] ? priv_t'(status[12:11]) : mode;
    assign return_pc = sys == MRET ? mepc : sepc;

    always_comb begin
        pending = sw_pending;
        pending[3] = msip;
        pending[7] = mtip;
        pending[11] = meip;
        pending[9] = sw_pending[9] || seip;
    end
    assign wake = |(mie & pending);
    assign eligible_m = (mode != MACHINE || status[3]) ? (mie & pending & ~mideleg) : 0;
    assign eligible_s = (mode == USER || (mode == SUPERVISOR && status[1])) ?
                        (mie & pending & mideleg) : 0;
    assign eligible = eligible_m != 0 ? eligible_m : eligible_s;
    assign irq_valid = |eligible;
    always_comb begin
        if (eligible[11]) irq_code = 11;
        else if (eligible[3]) irq_code = 3;
        else if (eligible[7]) irq_code = 7;
        else if (eligible[9]) irq_code = 9;
        else if (eligible[1]) irq_code = 1;
        else irq_code = 5;
    end
    assign to_supervisor = mode != MACHINE &&
        (cause[XLEN-1] ? mideleg[cause[$clog2(XLEN)-1:0]] : medeleg[cause[$clog2(XLEN)-1:0]]);
    assign tvec = to_supervisor ? stvec : mtvec;
    assign vector_pc = {tvec[XLEN-1:2], 2'b00} +
        (cause[XLEN-1] && tvec[0] ? XLEN'({cause[4:0], 2'b00}) : 0);

    always_comb begin
        known = 1;
        csr_data = 0;
        case (addr)
            12'h100: csr_data = (status & SSTATUS_MASK) | XLEN'(64'h2_0000_0000);
            12'h104: csr_data = mie & mideleg;
            12'h105: csr_data = stvec;
            12'h106: csr_data = XLEN'(scounteren);
            12'h140: csr_data = sscratch;
            12'h141: csr_data = sepc;
            12'h142: csr_data = scause;
            12'h143: csr_data = stval;
            12'h144: csr_data = pending & mideleg;
            12'h180: csr_data = satp;
            12'h300: csr_data = status | XLEN'(64'ha_0000_0000);
            12'h301: csr_data = (XLEN'(XLEN == 64 ? 2 : 1) << (XLEN-2)) | XLEN'(32'h00141101); // IMASU
            12'h302: csr_data = medeleg;
            12'h303: csr_data = mideleg;
            12'h304: csr_data = mie;
            12'h305: csr_data = mtvec;
            12'h306: csr_data = XLEN'(mcounteren);
            12'h310, 12'hf11, 12'hf12, 12'hf13, 12'hf14, 12'hf15: csr_data = 0;
            12'h320: csr_data = XLEN'(inhibit);
            12'h340: csr_data = mscratch;
            12'h341: csr_data = mepc;
            12'h342: csr_data = mcause;
            12'h343: csr_data = mtval;
            12'h344: csr_data = pending;
            12'hb00, 12'hc00: csr_data = XLEN'(cycles);
            12'hb80, 12'hc80: csr_data = XLEN'(cycles[63:32]);
            12'hb02, 12'hc02: csr_data = XLEN'(instret);
            12'hb82, 12'hc82: csr_data = XLEN'(instret[63:32]);
            12'hc01: csr_data = XLEN'(time_value);
            12'hc81: csr_data = XLEN'(time_value[63:32]);
            default: known = 0;
        endcase
        if (XLEN == 64 && (addr inside {12'h310, 12'hb80, 12'hb82, 12'hc80, 12'hc81, 12'hc82})) known = 0;
        counter_allowed = 1;
        if (addr[11:8] == 4'hc && mode != MACHINE)
            counter_allowed = mcounteren[addr[1:0]] && (mode != USER || scounteren[addr[1:0]]);
        case (sys)
            CSR: illegal = !known || mode < addr[9:8] || (addr[11:10] == 3 && writing) ||
                    !counter_allowed || (addr == 12'h180 && mode == SUPERVISOR && status[20]);
            MRET: illegal = mode != MACHINE;
            SRET: illegal = mode == USER || (mode == SUPERVISOR && status[22]);
            SFENCE: illegal = mode == USER || (mode == SUPERVISOR && status[20]);
            WFI: illegal = mode == USER || (mode == SUPERVISOR && status[21]);
            default: illegal = 0;
        endcase
        // CSRRS/CSRRC must not latch a hardware SEIP input into the software-pending bit.
        old_for_write = (addr == 12'h344 || addr == 12'h144) ? sw_pending : csr_data;
        case (insn[13:12])
            2: new_value = old_for_write | operand;
            3: new_value = old_for_write & ~operand;
            default: new_value = operand;
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            mode <= MACHINE;
            status <= 0;
            mie <= 0;
            sw_pending <= 0;
            medeleg <= 0;
            mideleg <= 0;
            mtvec <= 0;
            stvec <= 0;
            mepc <= 0;
            sepc <= 0;
            mcause <= 0;
            scause <= 0;
            mtval <= 0;
            stval <= 0;
            mscratch <= 0;
            sscratch <= 0;
            satp <= 0;
            mcounteren <= 0;
            scounteren <= 0;
            inhibit <= 0;
            cycles <= 0;
            instret <= 0;
        end else begin
            if (!inhibit[0]) cycles <= cycles + 1'b1;
            if (retire && !inhibit[2]) instret <= instret + 1'b1;
            if (trap) begin
                if (to_supervisor) begin
                    sepc <= epc;
                    scause <= cause;
                    stval <= tval;
                    status[8] <= mode == SUPERVISOR;
                    status[5] <= status[1];
                    status[1] <= 0;
                    mode <= SUPERVISOR;
                end else begin
                    mepc <= epc;
                    mcause <= cause;
                    mtval <= tval;
                    status[12:11] <= mode;
                    status[7] <= status[3];
                    status[3] <= 0;
                    mode <= MACHINE;
                end
            end else if (retire && sys == MRET) begin
                mode <= priv_t'(status[12:11]);
                if (status[12:11] != MACHINE) status[17] <= 0;
                status[12:11] <= USER;
                status[3] <= status[7];
                status[7] <= 1;
            end else if (retire && sys == SRET) begin
                mode <= status[8] ? SUPERVISOR : USER;
                status[8] <= 0;
                status[1] <= status[5];
                status[5] <= 1;
                status[17] <= 0;
            end else if (retire && sys == CSR && writing) begin
                case (addr)
                    12'h100: status <= (status & ~SSTATUS_MASK) | (new_value & SSTATUS_MASK);
                    12'h104: mie <= (mie & ~mideleg) | (new_value & mideleg);
                    12'h105: stvec <= {new_value[XLEN-1:2], 1'b0, new_value[1:0] == 1};
                    12'h106: scounteren <= new_value[2:0];
                    12'h140: sscratch <= new_value;
                    12'h141: sepc <= {new_value[XLEN-1:2], 2'b00};
                    12'h142: scause <= new_value;
                    12'h143: stval <= new_value;
                    12'h144: if (mideleg[1]) sw_pending[1] <= new_value[1];
                    12'h180: begin // ASIDLEN=0; unsupported translation modes leave satp intact.
                        if (XLEN == 32) satp <= XLEN'({new_value[31], 9'b0, new_value[21:0]});
                        else if (new64[63:60] == 0) satp <= 0;
                        else if (new64[63:60] == 8) satp <= XLEN'({4'd8, 16'b0, new64[43:0]});
                    end
                    12'h300: begin
                        status <= new_value & MSTATUS_MASK;
                        if (new_value[12:11] == 2) status[12:11] <= USER;
                    end
                    12'h302: medeleg <= new_value & XLEN'(32'h0000b3ff);
                    12'h303: mideleg <= new_value & S_IRQ_MASK;
                    12'h304: mie <= new_value & IRQ_MASK;
                    12'h305: mtvec <= {new_value[XLEN-1:2], 1'b0, new_value[1:0] == 1};
                    12'h306: mcounteren <= new_value[2:0];
                    12'h320: inhibit <= new_value[2:0] & 3'b101;
                    12'h340: mscratch <= new_value;
                    12'h341: mepc <= {new_value[XLEN-1:2], 2'b00};
                    12'h342: mcause <= new_value;
                    12'h343: mtval <= new_value;
                    12'h344: sw_pending <= new_value & S_IRQ_MASK;
                    12'hb00: cycles <= XLEN == 64 ? new64 : {cycles[63:32], new_value[31:0]};
                    12'hb80: cycles <= {new_value[31:0], cycles[31:0]};
                    12'hb02: instret <= XLEN == 64 ? new64 : {instret[63:32], new_value[31:0]};
                    12'hb82: instret <= {new_value[31:0], instret[31:0]};
                    default: ; // Fixed WARL fields.
                endcase
            end
        end
    end
endmodule
