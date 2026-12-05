module rv32_execute #(parameter int XLEN = 32) (
    input  cpu_types::decoded_t op,
    input  logic [XLEN-1:0] pc, rs1, rs2,
    output logic [XLEN-1:0] result, next_pc,
    output logic taken
);
    import cpu_types::*;
    logic [XLEN-1:0] a, b;
    logic [XLEN-1:0] imm, shift_input;
    logic [$clog2(XLEN)-1:0] shift;
    assign imm = XLEN'($signed(op.imm));
    always_comb begin
        case (op.source_a)
            PC_A: a = pc;
            ZERO_A: a = 0;
            default: a = rs1;
        endcase
        b = op.immediate_b ? imm : rs2;
        shift = op.word_op ? $clog2(XLEN)'(b[4:0]) : b[$clog2(XLEN)-1:0];
        shift_input = op.word_op && op.alu == SRA ? XLEN'($signed(a[31:0])) :
                      (op.word_op ? XLEN'(a[31:0]) : a);
        case (op.alu)
            ADD:    result = a + b;
            SUB:    result = a - b;
            SLL:    result = a << shift;
            SLT:    result = {(XLEN-1)'(0), $signed(a) < $signed(b)};
            SLTU:   result = {(XLEN-1)'(0), a < b};
            XOR_OP: result = a ^ b;
            SRL:    result = shift_input >> shift;
            SRA:    result = $signed(shift_input) >>> shift;
            OR_OP:  result = a | b;
            AND_OP: result = a & b;
            default: result = 0;
        endcase
        if (op.word_op) result = XLEN'($signed(result[31:0]));
        case (op.flow)
            EQ:  taken = rs1 == rs2;
            NE:  taken = rs1 != rs2;
            LT:  taken = $signed(rs1) < $signed(rs2);
            GE:  taken = $signed(rs1) >= $signed(rs2);
            LTU: taken = rs1 < rs2;
            GEU: taken = rs1 >= rs2;
            JUMP, JUMP_REG: taken = 1;
            default: taken = 0;
        endcase
        next_pc = pc + 4;
        if (op.flow == JUMP || op.flow == JUMP_REG)
            result = pc + 4;
        if (taken) begin
            if (op.flow == JUMP_REG)
                next_pc = (rs1 + imm) & ~XLEN'(1);
            else
                next_pc = pc + imm;
        end
    end
endmodule
