module rv32_muldiv #(parameter int XLEN = 32) (
    input logic clk, reset, start,
    input logic [2:0] funct,
    input logic [XLEN-1:0] lhs, rhs,
    output logic done,
    output logic [XLEN-1:0] value
);
    logic running, divide, high_half, negate;
    logic [$clog2(XLEN)-1:0] step;
    logic [2*XLEN-1:0] work, next_work;
    logic [XLEN-1:0] operand;
    logic [XLEN:0] sum, partial, difference;
    logic lhs_neg, rhs_neg;
    logic [XLEN-1:0] magnitude_a, magnitude_b, selected;

    assign lhs_neg = lhs[XLEN-1] && (funct inside {1, 2, 4, 6});
    assign rhs_neg = rhs[XLEN-1] && (funct inside {1, 4, 6});
    assign magnitude_a = lhs_neg ? -lhs : lhs;
    assign magnitude_b = rhs_neg ? -rhs : rhs;
    assign sum = {1'b0, work[2*XLEN-1:XLEN]} + (work[0] ? {1'b0, operand} : 0);
    assign partial = work[2*XLEN-1:XLEN-1];
    assign difference = partial - {1'b0, operand};

    always_comb begin
        if (!divide)
            next_work = {sum, work[XLEN-1:1]};
        else if (partial >= {1'b0, operand})
            next_work = {difference[XLEN-1:0], work[XLEN-2:0], 1'b1};
        else
            next_work = {work[2*XLEN-2:0], 1'b0};
        selected = high_half ? next_work[2*XLEN-1:XLEN] : next_work[XLEN-1:0];
        if (negate) begin
            // A negative high product also borrows from a nonzero low half.
            selected = -selected;
            if (!divide && high_half && next_work[XLEN-1:0] != 0)
                selected = selected - 1;
        end
    end

    always_ff @(posedge clk) begin
        done <= 0;
        if (reset) begin
            running <= 0;
            value <= 0;
        end else if (start) begin
            work <= {XLEN'(0), magnitude_a};
            operand <= magnitude_b;
            divide <= funct[2];
            high_half <= funct[2] ? funct[1] : funct != 0;
            negate <= (funct[2] && funct[1]) ? lhs_neg : lhs_neg ^ rhs_neg;
            step <= 0;
            running <= 1;
            if (funct[2] && rhs == 0) begin
                value <= funct[1] ? lhs : '1;
                running <= 0;
                done <= 1;
            end
        end else if (running) begin
            work <= next_work;
            step <= step + 1'b1;
            if (step == $clog2(XLEN)'(XLEN-1)) begin
                value <= selected;
                running <= 0;
                done <= 1;
            end
        end
    end
endmodule
