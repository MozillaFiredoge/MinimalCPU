module rv32_execute (
    input  cpu_types::decoded_t op,
    input  logic [31:0] pc, rs1, rs2,
    output logic [31:0] result, next_pc,
    output logic taken
);
    import cpu_types::*;
    logic [31:0] a, b;
    always_comb begin
        case (op.source_a)
            PC_A: a = pc;
            ZERO_A: a = 0;
            default: a = rs1;
        endcase
        b = op.immediate_b ? op.imm : rs2;
        case (op.alu)
            ADD:    result = a + b;
            SUB:    result = a - b;
            SLL:    result = a << b[4:0];
            SLT:    result = {31'b0, $signed(a) < $signed(b)};
            SLTU:   result = {31'b0, a < b};
            XOR_OP: result = a ^ b;
            SRL:    result = a >> b[4:0];
            SRA:    result = $signed(a) >>> b[4:0];
            OR_OP:  result = a | b;
            AND_OP: result = a & b;
            default: result = 0;
        endcase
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
                next_pc = (rs1 + op.imm) & 32'hffff_fffe;
            else
                next_pc = pc + op.imm;
        end
    end
endmodule
