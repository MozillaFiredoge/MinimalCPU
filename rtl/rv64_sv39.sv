// Sv39 with a 34-bit physical bus, ASIDLEN=0 and optional two-way translation cache.
module rv64_sv39 #(parameter bit CACHE = 1'b0) (
    input logic clk, reset, request, finish, flush,
    input logic [63:0] va, satp,
    input cpu_types::priv_t effective_mode,
    input logic execute, write_access, read_access, sum, mxr,
    input logic conditional_store, reservation_valid,
    input logic [33:2] reserved_word,
    output logic translated, page_fault, access_fault,
    output logic [33:0] pa,
    output logic walk_valid, walk_write,
    output logic [33:0] walk_addr,
    output logic [63:0] walk_wdata,
    input logic ready, error,
    input logic [63:0] pte
);
    import cpu_types::*;
    typedef enum logic [2:0] {ROOT, MIDDLE, LAST, SET_AD, MAPPED, BAD_PAGE, BAD_ACCESS} state_t;
    state_t state;
    logic [21:0] child_ppn;
    logic [33:0] saved_pa, saved_pte_addr, leaf_pa, cached_pa;
    logic [63:0] updated_pte;
    logic [1:0] level, saved_level;
    logic [5:0] cached_flags;
    logic enabled, canonical, hit, lookup, usable, denied, valid_pte, leaf, permitted;
    logic dirty, needs_ad, misaligned_leaf, valid_leaf, valid_pointer, fill;

    function automatic logic permits(input logic [3:0] uxwr);
        return (!execute || uxwr[2]) && (!write_access || uxwr[1]) &&
               (!read_access || uxwr[0] || (mxr && uxwr[2])) &&
               (effective_mode == USER ? uxwr[3] : (!uxwr[3] || (!execute && sum)));
    endfunction
    function automatic logic needs_dirty(input logic [33:0] address);
        return write_access && (!conditional_store || (reservation_valid && reserved_word == address[33:2]));
    endfunction
    function automatic logic [33:0] physical(input logic [21:0] ppn, input logic [1:0] page_level,
                                              input logic [29:0] offset);
        case (page_level)
            2: return {ppn[21:18], offset};
            1: return {ppn[21:9], offset[20:0]};
            default: return {ppn, offset[11:0]};
        endcase
    endfunction
    assign enabled = satp[63:60] == 8 && effective_mode != MACHINE;
    assign canonical = va[63:39] == {25{va[38]}};
    assign level = state == ROOT ? 2 : (state == MIDDLE ? 1 : 0);
    assign leaf_pa = physical(pte[31:10], level, va[29:0]);
    assign valid_pte = pte[0] && !(pte[2] && !pte[1]) && pte[63:54] == 0;
    assign leaf = pte[1] || pte[3];
    assign permitted = permits(pte[4:1]);
    assign misaligned_leaf = (level >= 1 && pte[18:10] != 0) || (level == 2 && pte[27:19] != 0);
    assign valid_leaf = valid_pte && leaf && permitted && !misaligned_leaf;
    assign valid_pointer = valid_pte && !leaf && level != 0 && !(pte[7] || pte[6] || pte[4]);
    assign dirty = needs_dirty(leaf_pa);
    assign needs_ad = !pte[6] || (dirty && !pte[7]);
    assign lookup = request && enabled && canonical && state == ROOT && hit;
    assign denied = lookup && !permits(cached_flags[3:0]);
    assign usable = lookup && !denied && cached_flags[4] && (cached_flags[5] || !needs_dirty(cached_pa));
    assign page_fault = state == BAD_PAGE || (request && enabled && !canonical) || denied;
    assign access_fault = state == BAD_ACCESS || (request && !enabled && va[63:34] != 0) ||
                          (request && enabled && canonical && state == ROOT && satp[43:22] != 0);
    assign translated = (!enabled && va[63:34] == 0) || state == MAPPED || usable;
    assign pa = !enabled ? va[33:0] : (usable ? cached_pa : saved_pa);
    assign walk_write = state == SET_AD;
    assign walk_valid = request && enabled && canonical && !denied && !usable && !access_fault &&
                        (state inside {ROOT, MIDDLE, LAST, SET_AD});
    assign walk_wdata = updated_pte;
    always_comb begin
        case (state)
            ROOT:   walk_addr = {satp[21:0], va[38:30], 3'b0};
            MIDDLE: walk_addr = {child_ppn, va[29:21], 3'b0};
            LAST:   walk_addr = {child_ppn, va[20:12], 3'b0};
            default: walk_addr = saved_pte_addr;
        endcase
    end
    assign fill = walk_valid && ready && !error && (walk_write || (valid_leaf && pte[53:32] == 0 && !needs_ad));

    if (CACHE) begin : g_tlb
        typedef struct packed {
            logic [26:0] vpn;
            logic [21:0] ppn;
            logic [5:0] flags;
            logic [1:0] page_level;
        } entry_t;
        entry_t entries[2];
        logic [1:0] valid, matches_vpn;
        logic lru, way;
        logic [63:0] fill_pte;
        if ($bits(entries) + $bits(valid) + $bits(lru) > 128) begin : g_over_budget
            initial $fatal(1, "Sv39 TLB exceeds 16 bytes");
        end
        for (genvar i = 0; i < 2; i++) begin : g_match
            assign matches_vpn[i] = valid[i] && entries[i].vpn[26:18] == va[38:30] &&
                (entries[i].page_level == 2 || entries[i].vpn[17:9] == va[29:21]) &&
                (entries[i].page_level != 0 || entries[i].vpn[8:0] == va[20:12]);
        end
        assign hit = |matches_vpn;
        assign way = hit ? matches_vpn[1] : lru;
        assign cached_flags = entries[way].flags;
        assign cached_pa = physical(entries[way].ppn, entries[way].page_level, va[29:0]);
        assign fill_pte = walk_write ? updated_pte : pte;
        always_ff @(posedge clk) begin
            if (reset || flush) begin
                valid <= 0;
                lru <= 0;
            end else if (fill) begin
                entries[way] <= {va[38:12], fill_pte[31:10], fill_pte[7:6], fill_pte[4:1],
                                 walk_write ? saved_level : level};
                valid[way] <= 1;
                lru <= !way;
            end else if (usable && finish) lru <= !way;
        end
    end else begin : g_uncached
        assign hit = 0;
        assign cached_pa = 0;
        assign cached_flags = 0;
    end
    always_ff @(posedge clk) begin
        if (reset || finish) state <= ROOT;
        else if (walk_valid && ready) begin
            if (error) state <= BAD_ACCESS;
            else if (walk_write) state <= MAPPED;
            else if (!(valid_leaf || valid_pointer)) state <= BAD_PAGE;
            else if (pte[53:32] != 0) state <= BAD_ACCESS;
            else if (valid_pointer) begin
                child_ppn <= pte[31:10];
                state <= state == ROOT ? MIDDLE : LAST;
            end else begin
                saved_pa <= leaf_pa;
                if (needs_ad) begin
                    saved_pte_addr <= walk_addr;
                    saved_level <= level;
                    updated_pte <= pte | 64'h40 | (dirty ? 64'h80 : 0);
                    state <= SET_AD;
                end else state <= MAPPED;
            end
        end
    end
endmodule
