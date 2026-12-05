module rv32_decode #(parameter int XLEN = 32) (
    input  logic [31:0] insn,
    output cpu_types::decoded_t op
);
    import cpu_types::*;
    logic [2:0] funct3;
    logic [6:0] funct7;
    assign funct3 = insn[14:12];
    assign funct7 = insn[31:25];

    always_comb begin
        op = '0;
        op.legal = 1;
        case (insn[6:0])
            7'b0110111, 7'b0010111: begin // LUI, AUIPC
                op.rd = insn[11:7];
                op.imm = {insn[31:12], 12'b0};
                op.source_a = insn[5] ? ZERO_A : PC_A;
                op.immediate_b = 1;
            end
            7'b1101111: begin // JAL
                op.rd = insn[11:7];
                op.imm = {{12{insn[31]}}, insn[19:12], insn[20], insn[30:21], 1'b0};
                op.flow = JUMP;
            end
            7'b1100111: begin // JALR
                op.rs1 = insn[19:15];
                op.rd = insn[11:7];
                op.imm = {{20{insn[31]}}, insn[31:20]};
                op.flow = JUMP_REG;
                op.legal = funct3 == 0;
            end
            7'b1100011: begin
                op.rs1 = insn[19:15];
                op.rs2 = insn[24:20];
                op.imm = {{20{insn[31]}}, insn[7], insn[30:25], insn[11:8], 1'b0};
                case (funct3)
                    0: op.flow = EQ;
                    1: op.flow = NE;
                    4: op.flow = LT;
                    5: op.flow = GE;
                    6: op.flow = LTU;
                    7: op.flow = GEU;
                    default: op.legal = 0;
                endcase
            end
            7'b0000011, 7'b0100011: begin
                op.rs1 = insn[19:15];
                op.immediate_b = 1;
                op.size_log2 = funct3[1:0];
                if (insn[5]) begin
                    op.mem = STORE;
                    op.rs2 = insn[24:20];
                    op.imm = {{20{insn[31]}}, insn[31:25], insn[11:7]};
                    op.legal = funct3 <= (XLEN == 64 ? 3 : 2);
                end else begin
                    op.mem = LOAD;
                    op.rd = insn[11:7];
                    op.imm = {{20{insn[31]}}, insn[31:20]};
                    op.load_unsigned = funct3[2];
                    op.legal = (funct3 inside {0, 1, 2, 4, 5}) ||
                               (XLEN == 64 && (funct3 inside {3, 6}));
                end
            end
            7'b0010011, 7'b0110011, 7'b0011011, 7'b0111011: begin
                op.rs1 = insn[19:15];
                op.rd = insn[11:7];
                op.word_op = insn[3];
                op.immediate_b = !insn[5];
                if (op.immediate_b)
                    op.imm = {{20{insn[31]}}, insn[31:20]};
                else begin
                    op.rs2 = insn[24:20];
                    op.legal = funct7 == 0;
                end
                case (funct3)
                    0: if (!op.immediate_b && funct7 == 7'h20) begin
                        op.alu = SUB;
                        op.legal = 1;
                    end
                    1: begin
                        op.alu = SLL;
                        op.legal = funct7 == 0 || (XLEN == 64 && !op.word_op && op.immediate_b && funct7 == 1);
                    end
                    2: op.alu = SLT;
                    3: op.alu = SLTU;
                    4: op.alu = XOR_OP;
                    5: begin
                        op.alu = insn[30] ? SRA : SRL;
                        op.legal = (funct7 inside {0, 7'h20}) ||
                                   (XLEN == 64 && !op.word_op && op.immediate_b && (funct7 inside {1, 7'h21}));
                    end
                    6: op.alu = OR_OP;
                    7: op.alu = AND_OP;
                endcase
                if (!op.immediate_b && funct7 == 7'h01) begin
                    op.legal = 1;
                    op.muldiv = 1;
                end
                if (op.word_op)
                    op.legal = op.legal && XLEN == 64 &&
                               (op.muldiv ? (funct3 == 0 || funct3 >= 4) : (funct3 inside {0, 1, 5}));
            end
            7'b0101111: begin // Word/doubleword atomics are ordered on the single blocking port.
                op.rs1 = insn[19:15];
                op.rs2 = insn[24:20];
                op.rd = insn[11:7];
                op.immediate_b = 1;
                op.size_log2 = funct3[1:0];
                op.legal = funct3 == 2 || (XLEN == 64 && funct3 == 3);
                case (insn[31:27])
                    5'b00010: begin op.mem = LR; op.legal = op.legal && op.rs2 == 0; end
                    5'b00011: op.mem = SC;
                    0, 1, 4, 8, 12, 16, 20, 24, 28: op.mem = AMO;
                    default: op.legal = 0;
                endcase
            end
            7'b1110011: begin
                if (funct3 inside {1, 2, 3, 5, 6, 7}) begin
                    op.sys = CSR;
                    op.rd = insn[11:7];
                    if (!funct3[2]) op.rs1 = insn[19:15];
                end else begin
                    case (insn)
                        32'h00000073: op.sys = ECALL;
                        32'h00100073: op.sys = EBREAK;
                        32'h30200073: op.sys = MRET;
                        32'h10200073: op.sys = SRET;
                        32'h10500073: op.sys = WFI;
                        default: begin
                            op.sys = SFENCE;
                            op.legal = funct7 == 7'b0001001 && insn[14:7] == 0;
                        end
                    endcase
                end
            end
            // With one blocking port, all earlier transfers have already completed.
            7'b0001111: begin
                op.legal = (funct3 == 0 || funct3 == 1);
                if (funct3 == 1) op.sys = FENCE_I;
            end
            default: op.legal = 0;
        endcase
    end
endmodule
