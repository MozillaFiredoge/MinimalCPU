.DEFAULT_GOAL := rtl-smoke
.DELETE_ON_ERROR:

BUILD ?= build
CORE_TOP ?= rv32_core
CORE_RTL ?= rtl/cpu_types.sv rtl/rv32_decode.sv rtl/rv32_execute.sv rtl/rv32_muldiv.sv rtl/rv32_priv.sv rtl/rv32_tlb.sv rtl/rv32_sv32.sv rtl/rv64_sv39.sv rtl/rv64_fetch_stage.sv rtl/rv32_core.sv
CROSS ?= riscv64-unknown-elf-
VERILATOR ?= verilator
YOSYS ?= yosys
SV2V ?= $(BUILD)/tools/sv2v
SV2V_SHA := 552799a1d76cd177b9b4cc63a3e77823a3d2a6eb4ec006569288abeff28e1ff8
PYTHON ?= python3
WAIT ?= 0
OBJ := $(BUILD)/$(CORE_TOP)
SIM := $(OBJ)/Vdut
ROOT3_SIM := $(OBJ)/root3/Vdut
TLB2_SIM := $(OBJ)/tlb2/Vdut
RV64_SIM := $(BUILD)/rv64_core/tlb2/Vdut
RV64_BASE_SIM := $(BUILD)/rv64_core/uncached/Vdut
RV64_PIPE_SIM := $(BUILD)/rv64_core/pipeline/Vdut
RV64_FETCH_SIM := $(BUILD)/rv64_core/fetch-buffer/Vdut
RV64_IMAGES ?= $(BUILD)/linux64
SMOKE := $(BUILD)/smoke.bin
IMAGE ?= $(SMOKE)
MAX_CYCLES ?= 100000
QEMU_IMAGES = $(if $(LINUX_IMAGES),--images "$(LINUX_IMAGES)",--cache "$(BUILD)/linux")
VFLAGS := --top-module $(CORE_TOP) --prefix Vdut --assert -Wall -Wno-UNUSEDSIGNAL

.PHONY: check rtl-smoke rtl-run traffic-test lint qemu-smoke qemu linux-images synth synth-root-cache synth-tlb stage2 isa-test priv-test sv32-test mmu-baseline mmu-compare stage2-reference
check: rtl-smoke traffic-test qemu-smoke stage2 stage2-reference $(if $(filter rv32_core,$(CORE_TOP)),mmu-compare rtl-linux-earlycon rv64-test rv64-fetch-buffer-test)

$(BUILD):
	mkdir -p "$@"

$(BUILD)/smoke.o: sw/smoke.S | $(BUILD)
	$(CROSS)as -march=rv32i -mabi=ilp32 -mno-relax -o "$@" "$<"

$(BUILD)/smoke.elf: $(BUILD)/smoke.o sw/link.ld
	$(CROSS)ld -m elf32lriscv --no-relax -T sw/link.ld -o "$@" "$<"

$(SMOKE): $(BUILD)/smoke.elf
	$(CROSS)objcopy -O binary "$<" "$@"

STAGE_TESTS := isa priv sv32 page_retry seq16 alt2
REFERENCE_TESTS := isa priv-ref sv32-ref page_retry seq16 alt2 same1 tlb_pages
stage_images = $(foreach name,$(1),$(BUILD)/$(name).elf $(BUILD)/$(name).bin)
$(BUILD)/muldiv_vectors.inc: tests/muldiv_vectors.py | $(BUILD)
	$(PYTHON) "$<" > "$@"

$(BUILD)/isa.o: $(BUILD)/muldiv_vectors.inc
$(BUILD)/%.o: sw/%.S sw/test.inc | $(BUILD)
	$(CROSS)as -march=rv32ima_zicsr_zifencei -mabi=ilp32 -mno-relax -I sw -I "$(BUILD)" -o "$@" "$<"
$(BUILD)/seq16.o: private PAGE_MASK := 15
$(BUILD)/alt2.o: private PAGE_MASK := 1
$(BUILD)/same1.o: private PAGE_MASK := 0
$(BUILD)/seq16.o $(BUILD)/alt2.o $(BUILD)/same1.o: sw/sv32_bench.S sw/test.inc | $(BUILD)
	$(CROSS)as -march=rv32ima_zicsr_zifencei -mabi=ilp32 -mno-relax -I sw \
	    --defsym PAGE_MASK=$(PAGE_MASK) -o "$@" "$<"
$(BUILD)/%-ref.o: sw/%.S sw/test.inc | $(BUILD)
	$(CROSS)as -march=rv32ima_zicsr_zifencei -mabi=ilp32 -mno-relax -I sw \
	    --defsym ARCH_REFERENCE=1 -o "$@" "$<"
$(BUILD)/%.elf: $(BUILD)/%.o sw/link.ld
	$(CROSS)ld -m elf32lriscv --no-relax -T sw/link.ld -o "$@" "$<"
$(BUILD)/%.bin: $(BUILD)/%.elf
	$(CROSS)objcopy -O binary "$<" "$@"

STAGE_RUN = $(PYTHON) tests/stage2.py --sim "$(SIM)" --build "$(BUILD)" --output "$(OBJ)/stage2" --nm "$(CROSS)nm"
stage2: $(SIM) $(call stage_images,$(STAGE_TESTS))
	$(STAGE_RUN) $(STAGE_TESTS)
isa-test: $(SIM) $(call stage_images,isa)
	$(STAGE_RUN) isa
priv-test: $(SIM) $(call stage_images,priv)
	$(STAGE_RUN) priv
sv32-test: $(SIM) $(call stage_images,sv32 page_retry)
	$(STAGE_RUN) sv32 page_retry
mmu-baseline: $(SIM) $(call stage_images,seq16 alt2)
	$(STAGE_RUN) seq16 alt2
mmu-compare: $(SIM) $(ROOT3_SIM) $(TLB2_SIM) $(call stage_images,seq16 alt2 same1 root_cache sv32 page_retry tlb_pages)
	$(PYTHON) tests/root_cache.py --uncached "$(SIM)" --cached "$(ROOT3_SIM)" --tlb "$(TLB2_SIM)" \
	    --build "$(BUILD)" --output "$(OBJ)/mmu-compare" --nm "$(CROSS)nm"
stage2-reference: $(SIM) $(call stage_images,$(REFERENCE_TESTS))
	$(STAGE_RUN) --reference $(REFERENCE_TESTS)

$(ROOT3_SIM): private CACHE_PARAM := "-GMMU_POLICY=2'd1"
$(TLB2_SIM): private CACHE_PARAM := "-GMMU_POLICY=2'd2"
$(RV64_SIM): private CACHE_PARAM := -GXLEN=64 "-GMMU_POLICY=2'd2"
$(RV64_BASE_SIM): private CACHE_PARAM := -GXLEN=64
RV64_PIPE_FLAGS := -GXLEN=64 "-GMMU_POLICY=2'd2" "-GPIPELINED=1'b1"
RV64_FETCH_FLAGS := $(RV64_PIPE_FLAGS) "-GFETCH_BUFFER=1'b1"
$(RV64_PIPE_SIM): private CACHE_PARAM := $(RV64_PIPE_FLAGS)
$(RV64_FETCH_SIM): private CACHE_PARAM := $(RV64_FETCH_FLAGS)
$(SIM) $(ROOT3_SIM) $(TLB2_SIM) $(RV64_SIM) $(RV64_BASE_SIM) $(RV64_PIPE_SIM) $(RV64_FETCH_SIM): $(CORE_RTL) sim/main.cpp sim/platform.hpp sim/uart.hpp sim/traffic.hpp Makefile | $(BUILD)
	mkdir -p "$(@D)"
	+$(VERILATOR) $(VFLAGS) $(CACHE_PARAM) --cc --exe --build -j 2 --Mdir "$(@D)" \
	    -CFLAGS "-std=c++17" $(CORE_RTL) "$(abspath sim/main.cpp)"

lint:
	$(VERILATOR) $(VFLAGS) --lint-only $(CORE_RTL)
	$(VERILATOR) $(VFLAGS) -GXLEN=64 "-GMMU_POLICY=2'd2" --lint-only $(CORE_RTL)
	$(VERILATOR) $(VFLAGS) $(RV64_PIPE_FLAGS) --lint-only $(CORE_RTL)
	$(VERILATOR) $(VFLAGS) $(RV64_FETCH_FLAGS) --lint-only $(CORE_RTL)

rtl-run: $(SIM) $(IMAGE)
	"$(SIM)" "$(IMAGE)" --wait "$(WAIT)" --max-cycles "$(MAX_CYCLES)" --stats "$(OBJ)/stats.json" --trace "$(OBJ)/retire.csv"

rtl-smoke: $(SIM) $(SMOKE)
	$(PYTHON) tests/rtl_smoke.py "$(SIM)" "$(SMOKE)" "$(OBJ)/smoke" \
	    $(if $(filter rv32_core,$(CORE_TOP)),--inorder-baseline)

$(BUILD)/traffic_test: tests/traffic_test.cpp sim/traffic.hpp | $(BUILD)
	$(CXX) -std=c++17 -Wall -Wextra -Isim "$<" -o "$@"

traffic-test: $(BUILD)/traffic_test
	"$<"

linux-images:
	$(PYTHON) tools/linux_images.py "$(BUILD)/linux"

qemu-smoke:
	$(PYTHON) tools/qemu_linux.py $(QEMU_IMAGES) --smoke --log "$(BUILD)/qemu-serial.log"

qemu:
	$(PYTHON) tools/qemu_linux.py $(QEMU_IMAGES)

.PHONY: rtl-linux-earlycon
rtl-linux-earlycon: $(TLB2_SIM)
	$(PYTHON) tools/rtl_linux.py --sim "$(TLB2_SIM)" --output "$(OBJ)/linux-earlycon" \
	    --cross "$(CROSS)" $(QEMU_IMAGES)

.PHONY: rv64-test rv64-linux-images rv64-linux-earlycon rv64-linux rv64-linux-smoke rv64-qemu-smoke
$(BUILD)/rv64_isa.elf: sw/rv64_isa.S
$(BUILD)/rv64_pipeline_bench.elf: sw/rv64_pipeline_bench.S
$(BUILD)/rv64_fetch_redirect.elf: sw/rv64_fetch_redirect.S
$(BUILD)/rv64_fetch_buffer.elf: sw/rv64_fetch_buffer.S
$(BUILD)/rv64_sv39.elf $(BUILD)/rv64_sv39-ref.elf: sw/rv64_sv39.S
$(BUILD)/rv64_sv39-ref.elf: private RV64_ASFLAGS := --defsym ARCH_REFERENCE=1
RV64_PIPE_GUESTS := rv64_isa rv64_sv39 rv64_pipeline_bench rv64_fetch_redirect
RV64_GUESTS := $(RV64_PIPE_GUESTS) rv64_sv39-ref rv64_fetch_buffer
$(addprefix $(BUILD)/,$(addsuffix .elf,$(RV64_GUESTS))): sw/test.inc sw/link.ld | $(BUILD)
	$(CROSS)as -march=rv64ima_zicsr_zifencei -mabi=lp64 -mno-relax -I sw $(RV64_ASFLAGS) -o "$(@:.elf=.o)" "$(filter %.S,$^)"
	$(CROSS)ld -m elf64lriscv --no-relax -T sw/link.ld -o "$@" "$(@:.elf=.o)"
rv64-test: $(RV64_SIM) $(RV64_BASE_SIM) $(call stage_images,rv64_isa rv64_sv39) $(BUILD)/rv64_sv39-ref.elf
	$(PYTHON) tests/rv64.py --build "$(BUILD)" --cached "$(RV64_SIM)" --uncached "$(RV64_BASE_SIM)" --nm "$(CROSS)nm"
.PHONY: rv64-pipeline-baseline rv64-pipeline-test rv64-pipeline-linux-smoke rv64-pipeline-linux
rv64-pipeline-baseline: $(RV64_SIM) $(call stage_images,rv64_pipeline_bench)
	$(PYTHON) tests/pipeline.py --build "$(BUILD)" --output "$(BUILD)/rv64_core/pipeline-reference" \
	    --reference "$(RV64_SIM)" --nm "$(CROSS)nm"
rv64-pipeline-test: $(RV64_SIM) $(RV64_PIPE_SIM) $(call stage_images,$(RV64_PIPE_GUESTS))
	$(PYTHON) tests/pipeline.py --build "$(BUILD)" --output "$(BUILD)/rv64_core/pipeline-tests" \
	    --reference "$(RV64_SIM)" --pipeline "$(RV64_PIPE_SIM)" --nm "$(CROSS)nm"
.PHONY: rv64-fetch-buffer-test rv64-fetch-buffer-linux-smoke rv64-fetch-buffer-linux
rv64-fetch-buffer-test: $(RV64_SIM) $(RV64_PIPE_SIM) $(RV64_FETCH_SIM) $(call stage_images,$(RV64_PIPE_GUESTS) rv64_fetch_buffer)
	$(PYTHON) tests/pipeline.py --build "$(BUILD)" --output "$(BUILD)/rv64_core/fetch-buffer-tests" \
	    --reference "$(RV64_SIM)" --pipeline "$(RV64_PIPE_SIM)" --fetch-buffer "$(RV64_FETCH_SIM)" --nm "$(CROSS)nm"
RV64_BOOT = $(PYTHON) tools/rtl_linux.py --xlen 64 --sim "$<" --images "$(RV64_IMAGES)" --cross "$(CROSS)" --wait "$(WAIT)"
RV64_WAIT_SUFFIX = $(if $(filter-out 0,$(WAIT)),-wait$(WAIT))
rv64-linux-images:
	bash tools/build_rv64_linux.sh "$(RV64_IMAGES)" "$(BUILD)/rv64-downloads"
rv64-qemu-smoke:
	$(PYTHON) tools/qemu_linux.py --xlen 64 --images "$(RV64_IMAGES)" --smoke --log "$(BUILD)/rv64_core/qemu.log"
rv64-linux-earlycon: $(RV64_SIM)
	$(RV64_BOOT) --output "$(BUILD)/rv64_core/linux-earlycon$(RV64_WAIT_SUFFIX)"
rv64-linux-smoke: $(RV64_SIM)
	$(RV64_BOOT) --output "$(BUILD)/rv64_core/linux-shell$(RV64_WAIT_SUFFIX)" --smoke
rv64-linux: $(RV64_SIM)
	$(RV64_BOOT) --output "$(BUILD)/rv64_core/linux$(RV64_WAIT_SUFFIX)" --interactive
rv64-pipeline-linux-smoke: $(RV64_PIPE_SIM)
	$(RV64_BOOT) --output "$(BUILD)/rv64_core/pipeline/linux-shell$(RV64_WAIT_SUFFIX)" --smoke
rv64-pipeline-linux: $(RV64_PIPE_SIM)
	$(RV64_BOOT) --output "$(BUILD)/rv64_core/pipeline/linux$(RV64_WAIT_SUFFIX)" --interactive
rv64-fetch-buffer-linux-smoke: $(RV64_FETCH_SIM)
	$(RV64_BOOT) --output "$(BUILD)/rv64_core/fetch-buffer/linux-shell$(RV64_WAIT_SUFFIX)" --smoke
rv64-fetch-buffer-linux: $(RV64_FETCH_SIM)
	$(RV64_BOOT) --output "$(BUILD)/rv64_core/fetch-buffer/linux$(RV64_WAIT_SUFFIX)" --interactive

# Optional generic LUT4 baseline. Other hosts may set SV2V to an installed executable.
$(BUILD)/tools/sv2v-Linux.zip:
	mkdir -p "$(@D)"
	@set -eu; archive=$$(mktemp "$(@D)/sv2v-zip.XXXXXX"); trap 'rm -f "$$archive"' EXIT; \
	  curl -fsSL --retry 2 --retry-all-errors --connect-timeout 15 --max-time 90 \
	    https://github.com/zachjs/sv2v/releases/download/v0.0.13/sv2v-Linux.zip -o "$$archive"; \
	  echo "$(SV2V_SHA)  $$archive" | sha256sum -c -; mv "$$archive" "$@"

$(BUILD)/tools/sv2v: $(BUILD)/tools/sv2v-Linux.zip
	@set -eu; frontend=$$(mktemp "$(@D)/sv2v.XXXXXX"); trap 'rm -f "$$frontend"' EXIT; \
	  echo "$(SV2V_SHA)  $<" | sha256sum -c -; \
	  unzip -p "$<" sv2v-Linux/sv2v > "$$frontend"; chmod +x "$$frontend"; mv "$$frontend" "$@"

synth: private SYNTH_DIR := $(OBJ)/synth
synth-root-cache: private SYNTH_DIR := $(OBJ)/root3/synth
synth-root-cache: private SET_CACHE := chparam -set MMU_POLICY 1 $(CORE_TOP);
synth-tlb: private SYNTH_DIR := $(OBJ)/tlb2/synth
synth-tlb: private SET_CACHE := chparam -set MMU_POLICY 2 $(CORE_TOP);
.PHONY: synth-rv64 synth-rv64-pipeline synth-rv64-fetch-buffer
synth-rv64: private SYNTH_DIR := $(BUILD)/rv64_core/tlb2/synth
synth-rv64: private SET_CACHE := chparam -set XLEN 64 -set MMU_POLICY 2 $(CORE_TOP);
synth-rv64-pipeline: private SYNTH_DIR := $(BUILD)/rv64_core/pipeline/synth
synth-rv64-pipeline: private SET_CACHE := chparam -set XLEN 64 -set MMU_POLICY 2 -set PIPELINED 1 $(CORE_TOP);
synth-rv64-fetch-buffer: private SYNTH_DIR := $(BUILD)/rv64_core/fetch-buffer/synth
synth-rv64-fetch-buffer: private SET_CACHE := chparam -set XLEN 64 -set MMU_POLICY 2 -set PIPELINED 1 -set FETCH_BUFFER 1 $(CORE_TOP);
synth synth-root-cache synth-tlb synth-rv64 synth-rv64-pipeline synth-rv64-fetch-buffer: $(if $(filter $(BUILD)/tools/sv2v,$(SV2V)),$(SV2V))
	mkdir -p "$(SYNTH_DIR)"
	"$(SV2V)" $(CORE_RTL) > "$(SYNTH_DIR)/core.v"
	cd "$(SYNTH_DIR)" && $(YOSYS) -Q -q -l yosys.log -p 'read_verilog core.v; $(SET_CACHE) synth -top $(CORE_TOP) -flatten -lut 4; tee -o area.json stat -json'
