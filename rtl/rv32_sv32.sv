module rv32_sv32 #(
    parameter bit ROOT_CACHE = 1'b0,
    parameter logic [1:0] MMU_POLICY = cpu_types::MMU_UNCACHED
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
    if (!(MMU_POLICY inside {MMU_UNCACHED, MMU_ROOT3, MMU_TLB2})) begin : g_unknown_policy
        initial $fatal(1, "Unsupported Sv32 MMU_POLICY");
    end
    // SET_MEGA_AD retains the leaf size while the A/D write waits for memory.
    typedef enum logic [2:0] { ROOT, CHILD, SET_AD, MAPPED, BAD_PAGE, BAD_ACCESS, SET_MEGA_AD } state_t;
    state_t state;
    logic [21:0] child_ppn;
    logic [33:0] leaf_pa, saved_pa, saved_pte_addr;
    logic [31:0] updated_pte;
    logic enabled, leaf, permitted, dirty_needed, root_hit, reading_root, valid_pte, descend;
    logic [21:0] cached_ppn;
    logic valid_leaf, needs_ad, tlb_usable, tlb_denied;
    logic [33:0] tlb_pa;

    function automatic logic permits(input logic [3:0] uxwr);
        return (!execute || uxwr[2]) && (!write_access || uxwr[1]) &&
               (!read_access || uxwr[0] || (mxr && uxwr[2])) &&
               (effective_mode == USER ? uxwr[3] : (!uxwr[3] || (!execute && sum)));
    endfunction
    function automatic logic needs_dirty(input logic [33:0] address);
        return write_access && (!conditional_store || (reservation_valid && reserved_word == address[33:2]));
    endfunction
    assign enabled = satp[31] && effective_mode != MACHINE;
    assign leaf = pte[1] || pte[3];
    assign valid_pte = pte[0] && (!pte[2] || pte[1]);
    // A root-cache hit issues the child PTE directly from ROOT.
    assign reading_root = state == ROOT && !root_hit;
    assign descend = reading_root && valid_pte && !leaf && !(pte[7] || pte[6] || pte[4]);
    assign leaf_pa = reading_root ? {pte[31:20], va[21:0]} : {pte[31:10], va[11:0]};
    assign dirty_needed = needs_dirty(leaf_pa);
    assign permitted = permits(pte[4:1]);
    assign valid_leaf = valid_pte && leaf && permitted && !(reading_root && pte[19:10] != 0);
    assign needs_ad = !pte[6] || (dirty_needed && !pte[7]);

    assign translated = !enabled || state == MAPPED || tlb_usable;
    assign page_fault = state == BAD_PAGE || tlb_denied;
    assign access_fault = state == BAD_ACCESS;
    assign pa = !enabled ? {2'b0, va} : (tlb_usable ? tlb_pa : saved_pa);
    assign walk_write = state == SET_AD || (MMU_POLICY == MMU_TLB2 && state == SET_MEGA_AD);
    assign walk_valid = request && enabled && !tlb_usable && !tlb_denied &&
                        ((state inside {ROOT, CHILD}) || walk_write);
    assign walk_wdata = updated_pte;
    always_comb begin
        case (state)
            ROOT: walk_addr = root_hit ? {cached_ppn, va[21:12], 2'b00} : {satp[21:0], va[31:22], 2'b00};
            CHILD: walk_addr = {child_ppn, va[21:12], 2'b00};
            default: walk_addr = saved_pte_addr;
        endcase
    end

    if (MMU_POLICY == MMU_ROOT3 || (MMU_POLICY == MMU_UNCACHED && ROOT_CACHE)) begin : g_root_cache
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

    if (MMU_POLICY == MMU_TLB2) begin : g_tlb
        logic hit, lookup_hit, fill;
        logic [5:0] flags;
        assign lookup_hit = request && enabled && state == ROOT && hit;
        assign tlb_denied = lookup_hit && !permits(flags[3:0]);
        // A clean hit on a real store walks again to locate and update the in-memory PTE.
        assign tlb_usable = lookup_hit && !tlb_denied && flags[4] && (flags[5] || !needs_dirty(tlb_pa));
        assign fill = walk_valid && ready && !error && (walk_write || (valid_leaf && !needs_ad));
        rv32_tlb tlb(.clk, .reset, .flush, .va, .hit, .pa(tlb_pa), .flags,
                     .touch(tlb_usable && finish), .fill, .fill_megapage(reading_root || state == SET_MEGA_AD),
                     .fill_pte(walk_write ? updated_pte : pte));
    end else begin : g_no_tlb
        assign tlb_usable = 0;
        assign tlb_denied = 0;
        assign tlb_pa = 0;
    end

    // The hart owns the only memory port throughout the PTE read/modify/write sequence.
    always_ff @(posedge clk) begin
        if (reset || finish)
            state <= ROOT;
        else if (walk_valid && ready) begin
            if (error)
                state <= BAD_ACCESS;
            else if (walk_write)
                state <= MAPPED;
            else if (descend) begin
                child_ppn <= pte[31:10];
                state <= CHILD;
            end else if (!valid_leaf)
                state <= BAD_PAGE;
            else begin
                saved_pa <= leaf_pa;
                if (needs_ad) begin
                    saved_pte_addr <= walk_addr;
                    updated_pte <= pte | 32'h40 | (dirty_needed ? 32'h80 : 0);
                    state <= MMU_POLICY == MMU_TLB2 && reading_root ? SET_MEGA_AD : SET_AD;
                end else
                    state <= MAPPED;
            end
        end
    end
endmodule
