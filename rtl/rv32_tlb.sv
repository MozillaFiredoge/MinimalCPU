// Fully associative, shared by instruction and data translations. ASIDLEN=0.
module rv32_tlb (
    input logic clk, reset, flush,
    input logic [31:0] va,
    input logic touch, fill, fill_megapage,
    input logic [31:0] fill_pte,
    output logic hit,
    output logic [33:0] pa,
    output logic [5:0] flags   // D A U X W R
);
    typedef struct packed {
        logic [19:0] vpn;
        logic [21:0] ppn;
        logic [5:0] flags;
        logic megapage;
    } entry_t;
    entry_t entries[2];
    logic [1:0] valid, matches_vpn;
    logic lru, hit_way, fill_way;
    entry_t selected;

    if ($bits(entries) + $bits(valid) + $bits(lru) > 128) begin : g_over_budget
        initial $fatal(1, "Unified TLB exceeds 16 bytes");
    end

    for (genvar i = 0; i < 2; i++) begin : g_match
        assign matches_vpn[i] = valid[i] && entries[i].vpn[19:10] == va[31:22] &&
                                (entries[i].megapage || entries[i].vpn[9:0] == va[21:12]);
    end
    assign hit = |matches_vpn;
    assign hit_way = matches_vpn[1];
    assign selected = entries[hit_way];
    assign flags = selected.flags;
    assign pa = selected.megapage ? {selected.ppn[21:10], va[21:0]} : {selected.ppn, va[11:0]};
    // A/D slow-path refill refreshes the matching way without evicting its neighbour.
    assign fill_way = hit ? hit_way : lru;

    always_ff @(posedge clk) begin
        if (reset || flush) begin
            valid <= 0;
            lru <= 0;
        end else if (fill) begin
            entries[fill_way] <= {va[31:12], fill_pte[31:10], fill_pte[7:6], fill_pte[4:1], fill_megapage};
            valid[fill_way] <= 1;
            lru <= !fill_way;
        end else if (touch)
            lru <= !hit_way;
    end
endmodule
