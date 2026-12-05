package cpu_types;
    // Origin of one physical bus transaction. Page-table A/D writes use PAGE_TABLE too.
    typedef enum logic [1:0] {
        FETCH, DATA, PAGE_TABLE
    } access_kind_t /* verilator public */;

    typedef enum logic [1:0] { MMU_UNCACHED, MMU_ROOT3, MMU_TLB2 } mmu_policy_t;

    typedef enum logic [3:0] {
        ADD, SUB, SLL, SLT, SLTU, XOR_OP, SRL, SRA, OR_OP, AND_OP
    } alu_t;
    typedef enum logic [3:0] {
        SEQUENTIAL, JUMP, JUMP_REG, EQ, NE, LT, GE, LTU, GEU
    } flow_t;
    typedef enum logic [1:0] { REG_A, PC_A, ZERO_A } source_a_t;
    typedef enum logic [2:0] { NO_MEM, LOAD, STORE, LR, SC, AMO } mem_op_t;
    typedef enum logic [3:0] {
        ORDINARY, CSR, ECALL, EBREAK, MRET, SRET, WFI, SFENCE, FENCE_I
    } system_t;
    typedef enum logic [1:0] { USER = 0, SUPERVISOR = 1, MACHINE = 3 } priv_t;

    // Architectural register numbers are preserved up to the execution boundary.
    typedef struct packed {
        logic legal;
        logic [4:0] rs1, rs2, rd;
        logic [31:0] imm;
        alu_t alu;
        source_a_t source_a;
        logic immediate_b;
        flow_t flow;
        mem_op_t mem;
        logic [1:0] size_log2;
        logic load_unsigned;
        logic muldiv;
        logic word_op;
        system_t sys;
    } decoded_t;
endpackage
