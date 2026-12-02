module rv32_sv32 #(
    parameter bit ROOT_CACHE = 1'b0
) (
    input logic clk, reset, request, finish, flush,
    input logic [31:0] va, satp,
    input cpu_types::priv_t effective_mode,
    input logic execute, write_access, read_access, sum, mxr,
    input logic conditional_store, reservation_valid,
    input logic [33:2] reserved_word,
    output logic translated, page_fault, access_fault,
    output logic [33:0] pa,
    output logic walk_valid, walk_write,
    output logic [33:0] walk_addr,
    output logic [31:0] walk_wdata,
    input logic ready, error,
    input logic [31:0] pte
);
    import cpu_types::*;
    typedef enum logic [2:0] { ROOT, CHILD, SET_AD, MAPPED, BAD_PAGE, BAD_ACCESS } state_t;
    state_t state;
    logic [21:0] child_ppn;
    logic [33:0] leaf_pa, saved_pa, saved_pte_addr;
    logic [31:0] updated_pte;
    logic enabled, leaf, permitted, dirty_needed, root_hit, reading_root, valid_pte, descend;
    logic [21:0] cached_ppn;
    assign enabled = satp[31] && effective_mode != MACHINE;
    assign leaf = pte[1] || pte[3];
    assign valid_pte = pte[0] && (!pte[2] || pte[1]);
    // On a hit ROOT issues the child PTE immediately; decode it at the child level.
    assign reading_root = state == ROOT && !root_hit;
    assign descend = reading_root && valid_pte && !leaf && !(pte[7] || pte[6] || pte[4]);
    assign leaf_pa = reading_root ? {pte[31:20], va[21:0]} : {pte[31:10], va[11:0]};
    assign dirty_needed = write_access &&
        (!conditional_store || (reservation_valid && reserved_word == leaf_pa[33:2]));
    assign permitted =
        (!execute || pte[3]) && (!write_access || pte[2]) &&
        (!read_access || pte[1] || (mxr && pte[3])) &&
        (effective_mode == USER ? pte[4] : (!pte[4] || (!execute && sum)));

    assign translated = !enabled || state == MAPPED;
    assign page_fault = state == BAD_PAGE;
    assign access_fault = state == BAD_ACCESS;
    assign pa = enabled ? saved_pa : {2'b0, va};
    assign walk_valid = request && enabled && (state inside {ROOT, CHILD, SET_AD});
    assign walk_write = state == SET_AD;
    assign walk_wdata = updated_pte;
    always_comb begin
        case (state)
            ROOT: walk_addr = root_hit ? {cached_ppn, va[21:12], 2'b00} : {satp[21:0], va[31:22], 2'b00};
            CHILD: walk_addr = {child_ppn, va[21:12], 2'b00};
            default: walk_addr = saved_pte_addr;
        endcase
    end

    if (ROOT_CACHE) begin : g_root_cache
        typedef struct packed {
            logic [9:0] vpn1;
            logic [21:0] ppn;
        } entry_t;
        entry_t entries[3];
        logic [2:0] valid;
        logic [1:0] victim;
        // Cross-translation state: 3 x (10 tag + 22 child PPN + 1 valid) + 2 FIFO bits.
        if ($bits(entries) + $bits(valid) + $bits(victim) > 128) begin : g_over_budget
            initial $fatal(1, "Root page-table cache exceeds 16 bytes");
        end

        always_comb begin
            root_hit = 0;
            cached_ppn = 0;
            for (int i = 0; i < 3; i++) begin
                if (valid[i] && entries[i].vpn1 == va[31:22]) begin
                    root_hit = 1;
                    cached_ppn = entries[i].ppn;
                end
            end
        end

        always_ff @(posedge clk) begin
            if (reset || flush) begin
                valid <= 0;
                victim <= 0;
            end else if (walk_valid && ready && !error && descend) begin
                entries[victim] <= {va[31:22], pte[31:10]};
                valid[victim] <= 1;
                victim <= victim == 2 ? 0 : victim + 1'b1;
            end
        end
    end else begin : g_uncached
        assign root_hit = 0;
        assign cached_ppn = 0;
    end

    // The hart owns the only memory port throughout the PTE read/modify/write sequence.
    always_ff @(posedge clk) begin
        if (reset || finish)
            state <= ROOT;
        else if (walk_valid && ready) begin
            if (error)
                state <= BAD_ACCESS;
            else if (state == SET_AD)
                state <= MAPPED;
            else if (descend) begin
                child_ppn <= pte[31:10];
                state <= CHILD;
            end else if (!valid_pte || !leaf || !permitted || (reading_root && pte[19:10] != 0))
                state <= BAD_PAGE;
            else begin
                saved_pa <= leaf_pa;
                if (!pte[6] || (dirty_needed && !pte[7])) begin
                    saved_pte_addr <= walk_addr;
                    updated_pte <= pte | 32'h40 | (dirty_needed ? 32'h80 : 0);
                    state <= SET_AD;
                end else
                    state <= MAPPED;
            end
        end
    end
endmodule
