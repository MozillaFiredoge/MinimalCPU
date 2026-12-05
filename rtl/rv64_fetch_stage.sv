// One sequential fetch can precede retirement. The shared walker and bus keep
// their owner until its response, including when EX redirects in the meantime.
module rv64_fetch_stage (
    input  logic clk, reset, demand, lookahead, retire, serialize, trap,
    input  logic [63:0] pc, next_pc,
    output logic request, busy,
    output logic [63:0] address,
    input  logic reply, reply_page_fault, reply_access_fault,
    input  logic [31:0] reply_insn,
    output logic dispatch, demand_fault, demand_page_fault,
    output logic [31:0] dispatch_insn
);
    logic buffered, saved_page_fault, saved_access_fault;
    logic [63:0] saved_pc, response_pc;
    logic [31:0] saved_insn;
    logic available, response_page_fault, response_access_fault, next_matches;

    assign request = busy || (!buffered && (demand || lookahead));
    assign address = busy ? saved_pc : (demand ? pc : pc + 4);
    assign available = buffered || (request && reply);
    assign response_pc = buffered ? saved_pc : address;
    assign response_page_fault = buffered ? saved_page_fault : reply_page_fault;
    assign response_access_fault = buffered ? saved_access_fault : reply_access_fault;
    assign dispatch_insn = buffered ? saved_insn : reply_insn;
    assign next_matches = !serialize && next_pc == response_pc;
    assign dispatch = available && !response_page_fault && !response_access_fault &&
                      ((demand && pc == response_pc) || (retire && next_matches));
    // A younger fetch fault becomes architectural only when its PC is demanded.
    assign demand_page_fault = response_page_fault;
    assign demand_fault = demand && available && response_pc == pc &&
                          (response_page_fault || response_access_fault);

    always_ff @(posedge clk) begin
        if (reset) begin
            busy <= 0;
            buffered <= 0;
        end else begin
            busy <= request && !reply;
            if (request && !busy) saved_pc <= address;
            if (request && reply) begin
                saved_insn <= reply_insn;
                saved_page_fault <= reply_page_fault;
                saved_access_fault <= reply_access_fault;
            end
            if (trap || demand || dispatch || (retire && !next_matches))
                buffered <= 0;
            else if (request && reply)
                buffered <= 1;
        end
    end
`ifdef VERILATOR
    always_ff @(posedge clk) if (!reset) begin
        assert (!(busy && buffered));
        assert (!(busy && !reply && (trap || (retire && serialize))));
    end
`endif
endmodule
