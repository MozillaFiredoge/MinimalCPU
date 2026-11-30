module rv32_muldiv (
    input logic clk, reset, start,
    input logic [2:0] funct,
    input logic [31:0] lhs, rhs,
    output logic done,
    output logic [31:0] value
);
    logic running, divide, high_half, negate;
    logic [4:0] step;
    logic [63:0] work, next_work;
    logic [31:0] operand;
    logic [32:0] sum, partial, difference;
    logic lhs_neg, rhs_neg;
    logic [31:0] magnitude_a, magnitude_b, selected;

    assign lhs_neg = lhs[31] && (funct inside {1, 2, 4, 6});
    assign rhs_neg = rhs[31] && (funct inside {1, 4, 6});
    assign magnitude_a = lhs_neg ? -lhs : lhs;
    assign magnitude_b = rhs_neg ? -rhs : rhs;
    assign sum = {1'b0, work[63:32]} + (work[0] ? {1'b0, operand} : 0);
    assign partial = work[63:31];
    assign difference = partial - {1'b0, operand};

    always_comb begin
        if (!divide)
            next_work = {sum, work[31:1]};
        else if (partial >= {1'b0, operand})
            next_work = {difference[31:0], work[30:0], 1'b1};
        else
            next_work = {work[62:0], 1'b0};
        selected = high_half ? next_work[63:32] : next_work[31:0];
        if (negate) begin
            // A negative high product also borrows from a nonzero low half.
            selected = -selected;
            if (!divide && high_half && next_work[31:0] != 0)
                selected = selected - 1;
        end
    end

    always_ff @(posedge clk) begin
        done <= 0;
        if (reset) begin
            running <= 0;
            value <= 0;
        end else if (start) begin
            work <= {32'b0, magnitude_a};
            operand <= magnitude_b;
            divide <= funct[2];
            high_half <= funct[2] ? funct[1] : funct != 0;
            negate <= (funct[2] && funct[1]) ? lhs_neg : lhs_neg ^ rhs_neg;
            step <= 0;
            running <= 1;
            if (funct[2] && rhs == 0) begin
                value <= funct[1] ? lhs : 32'hffff_ffff;
                running <= 0;
                done <= 1;
            end
        end else if (running) begin
            work <= next_work;
            step <= step + 1'b1;
            if (step == 31) begin
                value <= selected;
                running <= 0;
                done <= 1;
            end
        end
    end
endmodule
