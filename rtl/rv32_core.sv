module rv32_core #(
    parameter logic [31:0] RESET_PC = 32'h8000_0000,
    parameter bit ROOT_CACHE = 1'b0,
    parameter logic [1:0] MMU_POLICY = cpu_types::MMU_UNCACHED,
    parameter int XLEN = 32,
    parameter bit PIPELINED = 1'b0,
    parameter bit FETCH_BUFFER = 1'b0
) (
    input logic clk, reset, msip, mtip, meip, seip,
    input logic [63:0] time_value,
    output logic bus_valid, bus_atomic,
    input logic bus_ready, bus_error,
    output cpu_types::access_kind_t bus_kind,
    output logic [33:0] bus_addr,
    output logic [XLEN-1:0] bus_wdata,
    output logic [XLEN/8-1:0] bus_wstrb, bus_rstrb,
    input logic [XLEN-1:0] bus_rdata,
    output logic retire_valid,
    output logic [XLEN-1:0] retire_pc, retire_next_pc, retire_wdata,
    output logic [31:0] retire_insn,
    output logic [4:0] retire_rd,
    output logic retire_branch, retire_taken,
    output logic [XLEN/8-1:0] retire_store_mask,
    output logic [XLEN-1:0] retire_store_addr, retire_store_data,
    output logic trap_valid, fault, trap_to_s,
    output logic [XLEN-1:0] trap_cause, trap_tval
);
    import cpu_types::*;
    typedef enum logic [2:0] { S_FETCH, S_EXEC, S_MEM, S_AMO_WRITE, S_MULDIV, S_SLEEP } state_t;
    state_t state;
    logic [XLEN-1:0] pc, regs[1:31];
    logic [31:0] insn;
    decoded_t op;
    logic [XLEN-1:0] rs1, rs2, result, next_pc, return_pc, vector_pc, csr_data, satp;
    logic [XLEN-1:0] load_shifted, load_result, muldiv_value, amo_old, amo_value;
    logic [33:0] pa, walk_addr, amo_pa;
    logic [XLEN-1:0] va, walk_wdata;
    logic [33:2] reserved_word;
    priv_t mode, data_mode, effective_mode;
    localparam int LANES = XLEN/8, OFFSET = $clog2(LANES);
    logic [$clog2(XLEN)-1:0] lane_shift;
    logic [4:0] irq_code;
    logic [LANES-1:0] store_mask;
    logic [XLEN-1:0] md_lhs, md_rhs, amo_rhs;
    logic [OFFSET-1:0] amo_lane;
    logic reserved_double, reservation_matches_size;
    logic flow_taken, sum, mxr, sys_illegal, irq_valid, wake, muldiv_done;
    logic fetch_inflight, boundary_irq, translation_flush;
    logic fetch_port, data_port, fetch_demand, fetch_reply, fetch_bus_fault;
    logic dispatch, fetch_fault, fetch_page_fault, fetch_buffer_hit;
    logic [XLEN-1:0] fetch_va;
    logic [31:0] bus_fetch_word, fetch_word, dispatch_insn;
    logic request, translated, page_fault, walk_fault, walk_valid, walk_write, walk_finish;
    logic memory_write, sc_failed, reservation_valid, bad_alignment, actual_transfer;

    rv32_decode #(.XLEN(XLEN)) decode(.insn(insn), .op(op));
    assign rs1 = op.rs1 == 0 ? 0 : regs[op.rs1];
    assign rs2 = op.rs2 == 0 ? 0 : regs[op.rs2];
    rv32_execute #(.XLEN(XLEN)) execute(.op(op), .pc(pc), .rs1(rs1), .rs2(rs2),
                         .result(result), .next_pc(next_pc), .taken(flow_taken));
    // DIVW/REMW operate on signed words; DIVUW/REMUW use unsigned words.
    assign md_lhs = !op.word_op ? rs1 : (insn[12] ? XLEN'(rs1[31:0]) : XLEN'($signed(rs1[31:0])));
    assign md_rhs = !op.word_op ? rs2 : (insn[12] ? XLEN'(rs2[31:0]) : XLEN'($signed(rs2[31:0])));
    rv32_muldiv #(.XLEN(XLEN)) muldiv(.clk, .reset, .start(state == S_EXEC && op.muldiv && !trap_valid),
                       .funct(insn[14:12]), .lhs(md_lhs), .rhs(md_rhs), .done(muldiv_done), .value(muldiv_value));
    rv32_priv #(.XLEN(XLEN)) privs(.clk, .reset, .retire(retire_valid), .sys(op.sys), .insn, .rs1,
                    .time_value, .msip, .mtip, .meip, .seip,
                    .trap(trap_valid), .cause(trap_cause), .epc(pc), .tval(trap_tval),
                    .mode, .data_mode, .satp, .csr_data, .return_pc, .vector_pc,
                    .sum, .mxr, .illegal(sys_illegal), .irq_valid, .wake, .irq_code, .translation_flush,
                    .to_supervisor(trap_to_s));

    assign boundary_irq = state == S_FETCH && !fetch_inflight && irq_valid;
    assign fetch_demand = state == S_FETCH && !boundary_irq;
    assign fetch_bus_fault = walk_fault || (translated && !fetch_buffer_hit && bus_ready && bus_error);
    assign fetch_reply = page_fault || walk_fault || fetch_buffer_hit || (translated && bus_ready);
    assign bus_fetch_word = 32'(bus_rdata >> {pa[OFFSET-1:0], 3'b0});
    if (FETCH_BUFFER) begin : g_fetch_buffer
        if (!PIPELINED || XLEN != 64) begin : g_invalid_config
            initial $fatal(1, "The fetch buffer requires the two-stage RV64 core");
        end
        logic valid;
        logic [33:3] tag;
        logic [63:0] beat;
        // Sv39 must authorize every fetch, even if a virtual alias maps to this beat.
        assign fetch_buffer_hit = fetch_port && translated && valid && tag == pa[33:3];
        assign fetch_word = fetch_buffer_hit ? (pa[2] ? beat[63:32] : beat[31:0]) : bus_fetch_word;
        always_ff @(posedge clk) begin
            if (reset || translation_flush || (retire_valid && op.sys == FENCE_I))
                valid <= 0;
            // Only RAM accepts FETCH on this platform. Faults and PTW/data responses never fill.
            else if (bus_valid && bus_ready && bus_kind == FETCH && !bus_error) begin
                valid <= 1;
                tag <= pa[33:3];
                beat <= bus_rdata;
            end
        end
    end else begin : g_no_fetch_buffer
        assign fetch_buffer_hit = 0;
        assign fetch_word = bus_fetch_word;
    end
    if (PIPELINED) begin : g_pipeline
        if (XLEN != 64) begin : g_invalid_xlen
            initial $fatal(1, "The two-stage configuration requires RV64");
        end
        // CSR, trap return, WFI, SFENCE.VMA and FENCE.I serialize fetch. No
        // translation can outlive the context which issued it on this port.
        logic lookahead;
        assign lookahead = state == S_EXEC && op.legal && op.sys == ORDINARY && !irq_valid &&
                           next_pc[1:0] == 0 && (op.mem == NO_MEM || !bad_alignment);
        rv64_fetch_stage frontend(.clk, .reset, .demand(fetch_demand), .lookahead,
            .retire(retire_valid), .serialize(op.sys != ORDINARY), .trap(trap_valid),
            .pc, .next_pc(retire_next_pc), .request(fetch_port), .busy(fetch_inflight), .address(fetch_va),
            .reply(fetch_reply), .reply_insn(fetch_word), .reply_page_fault(page_fault),
            .reply_access_fault(fetch_bus_fault), .dispatch, .dispatch_insn,
            .demand_fault(fetch_fault), .demand_page_fault(fetch_page_fault));
    end else begin : g_multicycle
        assign fetch_port = fetch_demand;
        assign fetch_va = pc;
        assign dispatch = fetch_demand && translated && bus_ready;
        assign dispatch_insn = fetch_word;
        assign fetch_fault = fetch_demand && (page_fault || fetch_bus_fault);
        assign fetch_page_fault = page_fault;
        always_ff @(posedge clk)
            fetch_inflight <= !reset && state == S_FETCH && !trap_valid && !(translated && bus_ready);
    end
    // An outstanding fetch (including its entire PTW) has the port first.
    // Once it finishes, the older load/store or AMO owns the port until completion.
    assign data_port = state == S_MEM && !(PIPELINED && fetch_inflight);
    assign request = !reset && (fetch_port || data_port);
    assign va = fetch_port ? fetch_va : result;
    assign effective_mode = fetch_port ? mode : data_mode;
    assign memory_write = op.mem inside {STORE, SC, AMO};
    assign reservation_matches_size = reservation_valid && (XLEN == 32 || reserved_double == (op.size_log2 == 3));
    if (XLEN == 32) begin : g_sv32
        rv32_sv32 #(.ROOT_CACHE(ROOT_CACHE), .MMU_POLICY(MMU_POLICY)) mmu(.clk, .reset, .request, .finish(walk_finish),
                  .flush(translation_flush), .va, .satp, .effective_mode,
                  .execute(fetch_port), .write_access(data_port && memory_write),
                  .read_access(data_port && (op.mem inside {LOAD, LR, AMO})), .sum, .mxr,
                  .conditional_store(op.mem == SC), .reservation_valid(reservation_matches_size), .reserved_word,
                  .translated, .page_fault, .access_fault(walk_fault), .pa,
                  .walk_valid, .walk_write, .walk_addr, .walk_wdata,
                  .ready(bus_ready), .error(bus_error), .pte(bus_rdata));
    end else begin : g_sv39
        if (XLEN != 64 || ROOT_CACHE || !(MMU_POLICY inside {MMU_UNCACHED, MMU_TLB2})) begin : g_invalid
            initial $fatal(1, "Select RV64 with an uncached or two-entry Sv39 walker");
        end
        rv64_sv39 #(.CACHE(MMU_POLICY == MMU_TLB2)) mmu(.clk, .reset, .request, .finish(walk_finish),
                  .flush(translation_flush), .va, .satp, .effective_mode,
                  .execute(fetch_port), .write_access(data_port && memory_write),
                  .read_access(data_port && (op.mem inside {LOAD, LR, AMO})), .sum, .mxr,
                  .conditional_store(op.mem == SC), .reservation_valid(reservation_matches_size), .reserved_word,
                  .translated, .page_fault, .access_fault(walk_fault), .pa,
                  .walk_valid, .walk_write, .walk_addr, .walk_wdata,
                  .ready(bus_ready), .error(bus_error), .pte(bus_rdata));
    end
    assign sc_failed = data_port && op.mem == SC && translated &&
                       (!reservation_matches_size || reserved_word != pa[33:2]);
    assign actual_transfer = (request && translated && !fetch_buffer_hit && !sc_failed) || state == S_AMO_WRITE;
    assign walk_finish = request && (page_fault || walk_fault || sc_failed || fetch_buffer_hit ||
                                     (translated && bus_ready));

    assign lane_shift = {result[OFFSET-1:0], 3'b0};
    assign load_shifted = bus_rdata >> lane_shift;
    always_comb begin
        case (op.size_log2)
            0: begin
                store_mask = LANES'(1);
                load_result = {{(XLEN-8){!op.load_unsigned && load_shifted[7]}}, load_shifted[7:0]};
            end
            1: begin
                store_mask = LANES'(3);
                load_result = {{(XLEN-16){!op.load_unsigned && load_shifted[15]}}, load_shifted[15:0]};
            end
            2: begin
                store_mask = LANES'(15);
                load_result = op.load_unsigned ? XLEN'(load_shifted[31:0]) : XLEN'($signed(load_shifted[31:0]));
            end
            default: begin
                store_mask = '1;
                load_result = load_shifted;
            end
        endcase
        amo_rhs = op.size_log2 == 2 ? XLEN'($signed(rs2[31:0])) : rs2;
        case (insn[31:27])
            0:  amo_value = amo_old + amo_rhs;
            1:  amo_value = amo_rhs;
            4:  amo_value = amo_old ^ amo_rhs;
            8:  amo_value = amo_old | amo_rhs;
            12: amo_value = amo_old & amo_rhs;
            16: amo_value = $signed(amo_old) < $signed(amo_rhs) ? amo_old : amo_rhs;
            20: amo_value = $signed(amo_old) > $signed(amo_rhs) ? amo_old : amo_rhs;
            24: amo_value = amo_old < amo_rhs ? amo_old : amo_rhs;
            default: amo_value = amo_old > amo_rhs ? amo_old : amo_rhs;
        endcase
    end
    assign amo_lane = amo_pa[OFFSET-1:0];
    assign bad_alignment = (op.size_log2 == 1 && result[0]) ||
                           (op.size_log2 == 2 && result[1:0] != 0) ||
                           (op.size_log2 == 3 && result[2:0] != 0);
    assign bus_valid = !reset && (walk_valid || actual_transfer);
    // MMIO reads can have side effects on individual byte registers.
    assign bus_rstrb = bus_wstrb != 0 ? 0 :
                       (walk_valid || fetch_port ? {LANES{1'b1}} : store_mask << result[OFFSET-1:0]);
    assign bus_atomic = !walk_valid && ((data_port && (op.mem inside {LR, SC, AMO})) ||
                                       state == S_AMO_WRITE);
    always_comb begin
        bus_kind = fetch_port ? FETCH : DATA;
        bus_addr = {pa[33:OFFSET], {OFFSET{1'b0}}};
        bus_wstrb = 0;
        bus_wdata = rs2 << lane_shift;
        if (walk_valid) begin
            bus_kind = PAGE_TABLE;
            bus_addr = walk_addr;
            bus_wstrb = walk_write ? {LANES{1'b1}} : 0;
            bus_wdata = walk_wdata;
        end else if (state == S_AMO_WRITE) begin
            bus_addr = {amo_pa[33:OFFSET], {OFFSET{1'b0}}};
            bus_wdata = amo_value << {amo_lane, 3'b0};
            bus_wstrb = store_mask << amo_lane;
        end else if (data_port && (op.mem inside {STORE, SC}))
            bus_wstrb = store_mask << result[OFFSET-1:0];
    end

    // Interrupts are taken before execution, never between halves of a bus transfer or AMO.
    always_comb begin
        trap_valid = 0;
        trap_cause = 0;
        trap_tval = 0;
        if (!reset && boundary_irq) begin
            trap_valid = 1;
            trap_cause = {1'b1, {(XLEN-6){1'b0}}, irq_code};
        end else if (!reset && state == S_EXEC) begin
            trap_valid = 1;
            if (irq_valid)
                trap_cause = {1'b1, {(XLEN-6){1'b0}}, irq_code};
            else if (!op.legal || sys_illegal) begin
                trap_cause = 2;
                trap_tval = XLEN'(insn);
            end else if (op.sys == ECALL)
                trap_cause = XLEN'(8) + XLEN'(mode);
            else if (op.sys == EBREAK) begin
                trap_cause = 3;
                trap_tval = pc;
            end else if (next_pc[1:0] != 0) begin
                trap_cause = 0;
                trap_tval = next_pc;
            end else if (op.mem != NO_MEM && bad_alignment) begin
                trap_cause = memory_write ? 6 : 4;
                trap_tval = result;
            end else
                trap_valid = 0;
        end else if (!reset && fetch_fault) begin
            trap_valid = 1;
            trap_cause = fetch_page_fault ? 12 : 1;
            trap_tval = pc;
        end else if (!reset && ((data_port && (page_fault || walk_fault)) ||
                                ((data_port || state == S_AMO_WRITE) && actual_transfer && bus_ready && bus_error))) begin
            trap_valid = 1;
            trap_tval = va;
            if (memory_write)
                trap_cause = page_fault ? 15 : 7;
            else
                trap_cause = page_fault ? 13 : 5;
        end
    end
    assign fault = trap_valid && !trap_cause[XLEN-1];
    assign retire_valid = !reset && !trap_valid &&
        ((state == S_EXEC && op.mem == NO_MEM && !op.muldiv) ||
         (data_port && (sc_failed || (translated && bus_ready && op.mem != AMO))) ||
         (state == S_AMO_WRITE && bus_ready) || (state == S_MULDIV && muldiv_done));
    assign retire_pc = pc;
    assign retire_insn = insn;
    assign retire_rd = op.rd;
    assign retire_next_pc = (op.sys inside {MRET, SRET}) ? return_pc : next_pc;
    always_comb begin
        if (op.rd == 0) retire_wdata = 0;
        else if (op.sys == CSR) retire_wdata = csr_data;
        else if (op.muldiv) retire_wdata = op.word_op ? XLEN'($signed(muldiv_value[31:0])) : muldiv_value;
        else case (op.mem)
            LOAD, LR: retire_wdata = load_result;
            SC: retire_wdata = XLEN'(sc_failed);
            AMO: retire_wdata = amo_old;
            default: retire_wdata = result;
        endcase
    end
    assign retire_branch = op.flow inside {EQ, NE, LT, GE, LTU, GEU};
    assign retire_taken = retire_branch && flow_taken;
    assign retire_store_mask = (memory_write && !sc_failed && !walk_valid) ? bus_wstrb : 0;
    assign retire_store_addr = retire_store_mask != 0 ? {result[XLEN-1:OFFSET], {OFFSET{1'b0}}} : 0;
    for (genvar lane = 0; lane < LANES; lane++) begin : g_store_byte
        assign retire_store_data[8*lane +: 8] =
            retire_store_mask[lane] ? bus_wdata[8*lane +: 8] : 8'h00;
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            state <= S_FETCH;
            pc <= XLEN'(RESET_PC);
            insn <= 0;
            reservation_valid <= 0;
        end else begin
            if (bus_valid && bus_ready && !bus_error && bus_wstrb != 0 && bus_addr[33:OFFSET] == reserved_word[33:OFFSET])
                reservation_valid <= 0;
            if (trap_valid) begin
                pc <= vector_pc;
                state <= S_FETCH;
                reservation_valid <= 0;
            end else if (retire_valid) begin
                pc <= retire_next_pc;
                state <= dispatch ? S_EXEC : (op.sys == WFI ? S_SLEEP : S_FETCH);
                if (dispatch) insn <= dispatch_insn;
                if (op.rd != 0) regs[op.rd] <= retire_wdata;
                if (op.mem == LR) begin
                    reservation_valid <= 1;
                    reserved_word <= pa[33:2];
                    reserved_double <= op.size_log2 == 3;
                end
                if (op.mem == SC || (op.sys inside {MRET, SRET})) reservation_valid <= 0;
            end else case (state)
                S_FETCH: if (dispatch) begin
                    insn <= dispatch_insn;
                    state <= S_EXEC;
                end
                S_EXEC: state <= op.muldiv ? S_MULDIV : S_MEM;
                S_MEM: if (data_port && translated && bus_ready && op.mem == AMO) begin
                    amo_pa <= pa;
                    amo_old <= load_result;
                    state <= S_AMO_WRITE;
                end
                S_SLEEP: if (wake) state <= S_FETCH;
                default: ;
            endcase
        end
    end
endmodule
