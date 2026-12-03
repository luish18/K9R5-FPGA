# K9R5: Cheshire SoC (CVA6 + Ara) on FPGA.
#
# Includes Cheshire's build system with Bender rooted at this repo, so the
# overrides in Bender.local apply. Every Cheshire target is available, e.g.
# `make chs-hw-all` or `make chs-sw-all`. The k9r5-* targets below replace
# Ara's cheshire/Makefile, which assumes Ara is checked out inside Cheshire.
#
# All targets but k9r5-deps (see K9R5_HOST_GOALS) run in the k9r5-fpga
# container, including simulation (Verilator). Run the container with the repo
# mounted at the same path as on the host, since generated scripts contain
# absolute paths.

K9R5_ROOT := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))

BENDER      ?= bender -d $(K9R5_ROOT)
BENDER_ROOT := $(K9R5_ROOT)/.bender
CHS_ROOT    := $(K9R5_ROOT)/cheshire
ARA_ROOT    := $(K9R5_ROOT)/ara
VIVADO      ?= vivado

# Host goals skip the includes below, which need Bender and the container.
K9R5_HOST_GOALS := k9r5-deps
ifneq ($(MAKECMDGOALS),)
ifeq ($(filter-out $(K9R5_HOST_GOALS),$(MAKECMDGOALS)),)
K9R5_HOST_ONLY := 1
endif
endif

#################
# Host: sources #
#################

# Fetch submodules, including the CVA6 submodule its Bender sources need, the
# printf library in Cheshire's software, and Ara's cva6-sdk with the buildroot
# and OpenSBI it pins (Linux in simulation; U-Boot and the rest are not used).
.PHONY: k9r5-deps
k9r5-deps:
	git -C $(K9R5_ROOT) submodule update --init
	git -C $(K9R5_ROOT)/cva6 submodule update --init core/cache_subsystem/hpdcache
	git -C $(K9R5_ROOT)/cheshire submodule update --init sw/deps/printf
	git -C $(K9R5_ROOT)/ara submodule update --init cheshire/sw/cva6-sdk
	git -C $(K9R5_ROOT)/ara/cheshire/sw/cva6-sdk submodule update --init buildroot opensbi

ifndef K9R5_HOST_ONLY

# Ara configuration (see ara/config/); only 2_lanes is tested in Cheshire
ARA_CONFIGURATION ?= 2_lanes
include $(ARA_ROOT)/config/$(ARA_CONFIGURATION).mk

# CVA6 with the V extension and Ara attached to its accelerator port. Spatz is
# in the dependency tree, so its sources are always compiled: `-t spatz` makes
# Snitch use Spatz as its vector unit (TARGET_SPATZ) instead of its own.
CHS_BENDER_RTL_FLAGS := -t rtl -t cva6 -t cv64a6_imafdcv_sv39 -t exclude_first_pass_decoder -t spatz \
                        --define ARA --define NR_LANES=$(nr_lanes) --define VLEN=$(vlen)

all: chs-hw-all

include $(CHS_ROOT)/cheshire.mk

# iDMA 0.6.5 (newer than Cheshire's pin, for Spatz) changes Cheshire's
# generated sw/include/regs/idma.h, which Cheshire tracks. Generate it into
# sw/build/include instead, searched first, and do not regenerate the tracked
# copy (make warns about the overridden recipe).
K9R5_SW_INC     := $(K9R5_ROOT)/sw/build/include
CHS_SW_INCLUDES := -I$(K9R5_SW_INC) $(CHS_SW_INCLUDES)
$(K9R5_SW_INC)/regs/idma.h: $(IDMA_ROOT)/target/rtl/idma_reg64_2d.hjson
	mkdir -p $(dir $@)
	$(REGTOOL) --cdefines $< > $@
$(CHS_SW_DIR)/include/regs/idma.h: $(K9R5_SW_INC)/regs/idma.h
	@:

# Cheshire only regenerates its source scripts when its own Bender.yml changes,
# so these targets force a rebuild to pick up ARA_CONFIGURATION and overrides.
K9R5_BOARD ?= vcu128

.PHONY: k9r5-xilinx k9r5-xilinx-program k9r5-xilinx-flash

########################
# Spatz cluster (gen)  #
########################

# Generated from hw/spatz/k9r5.spatz_cluster.hjson into build/hw/spatz, leaving
# the spatz submodule untouched; the generated wrapper and bootrom replace the
# committed defaults via K9R5_SRC_SWAPS. Plan step 4.2.
SPATZ_ROOT          := $(K9R5_ROOT)/spatz
SPATZ_CLUSTER_DIR   := $(SPATZ_ROOT)/hw/system/spatz_cluster
K9R5_SPATZ_CFG      ?= $(K9R5_ROOT)/hw/spatz/k9r5.spatz_cluster.hjson
K9R5_HW_BUILD       := $(K9R5_ROOT)/build/hw
K9R5_SPATZ_GEN      := $(K9R5_HW_BUILD)/spatz/generated
K9R5_SPATZ_WRAPPER  := $(K9R5_SPATZ_GEN)/spatz_cluster_wrapper.sv
K9R5_SPATZ_BOOTROM  := $(K9R5_SPATZ_GEN)/bootrom.sv
K9R5_SPATZ_GCC      ?= $(SPATZ_ROOT)/install/riscv-gcc/bin/riscv32-unknown-elf-
PYTHON              ?= python3

# Spatz's tools call plain `bender`; this wrapper roots it at this repo, so they
# see the same spatz_vpu checkout as the build.
K9R5_BENDER_WRAP := $(K9R5_HW_BUILD)/bin/bender
$(K9R5_BENDER_WRAP):
	mkdir -p $(dir $@)
	printf '#!/bin/sh\nexec %s -d %s "$$@"\n' "$$(which bender)" "$(K9R5_ROOT)" > $@
	chmod +x $@

# encoding.h (used by the bootrom) from riscv-opcodes at Spatz's pinned version,
# with Spatz's extension list read from its Makefile (lazily: parsing is slow)
K9R5_OPCODES_COMMIT := $(shell cat $(SPATZ_ROOT)/sw/toolchain/riscv-opcodes.version)
K9R5_OPCODES_DIR    := $(K9R5_HW_BUILD)/riscv-opcodes-$(K9R5_OPCODES_COMMIT)
K9R5_SPATZ_OPCODES   = $(shell $(MAKE) -s -C $(SPATZ_ROOT) \
                       --eval='k9r5-print-opcodes: ; @echo $$(OPCODES)' k9r5-print-opcodes 2>/dev/null)
$(K9R5_OPCODES_DIR):
	git init -q $@
	git -C $@ remote add origin https://github.com/pulp-platform/riscv-opcodes.git
	git -C $@ fetch -q --depth 1 origin $(K9R5_OPCODES_COMMIT)
	git -C $@ checkout -q FETCH_HEAD
$(K9R5_HW_BUILD)/spatz/encoding.h: | $(K9R5_OPCODES_DIR)
	$(MAKE) -C $(K9R5_OPCODES_DIR) encoding.out.h EXTENSIONS='$(K9R5_SPATZ_OPCODES)'
	mkdir -p $(dir $@)
	cp $(K9R5_OPCODES_DIR)/encoding.out.h $@

# clustergen renders the wrapper, link.ld, bootdata and spatz_pkg.sv (inside
# the spatz_vpu checkout). It passes spatz_vpu only the config's file name,
# resolved from spatz_vpu/hw, hence the symlink there.
$(K9R5_SPATZ_WRAPPER): $(K9R5_SPATZ_CFG) $(K9R5_BENDER_WRAP)
	mkdir -p $(K9R5_HW_BUILD)/spatz
	ln -sf $(K9R5_SPATZ_CFG) $$($(K9R5_BENDER_WRAP) path spatz_vpu)/hw/$(notdir $(K9R5_SPATZ_CFG))
	PATH=$(dir $(K9R5_BENDER_WRAP)):$$PATH $(PYTHON) $(SPATZ_ROOT)/util/clustergen.py \
		-c $(K9R5_SPATZ_CFG) -o $(K9R5_HW_BUILD)/spatz

# Cluster bootrom: built from Spatz's bootrom.S with this config's bootdata
$(K9R5_SPATZ_BOOTROM): $(K9R5_SPATZ_WRAPPER) $(K9R5_HW_BUILD)/spatz/encoding.h \
		$(SPATZ_CLUSTER_DIR)/test/bootrom.S $(SPATZ_CLUSTER_DIR)/test/bootrom.ld
	$(K9R5_SPATZ_GCC)gcc -mabi=ilp32 -march=rv32imaf -static -nostartfiles \
		-T$(SPATZ_CLUSTER_DIR)/test/bootrom.ld $(SPATZ_CLUSTER_DIR)/test/bootrom.S \
		$(K9R5_SPATZ_GEN)/bootdata_bootrom.cc -I$(SPATZ_ROOT)/hw/ip/snitch_test/src \
		-I$(SPATZ_ROOT)/sw/snRuntime/include -I$(K9R5_HW_BUILD)/spatz -o $(K9R5_SPATZ_GEN)/bootrom.elf
	$(K9R5_SPATZ_GCC)objcopy -O binary $(K9R5_SPATZ_GEN)/bootrom.elf $(K9R5_SPATZ_GEN)/bootrom.bin
	$(PYTHON) $(SPATZ_ROOT)/util/generate_bootrom.py $(K9R5_SPATZ_GEN)/bootrom.bin \
		-c $(K9R5_SPATZ_CFG) --output $@

# Ara and spatz_vpu both define a package named rvv_pkg, with different
# contents, and SystemVerilog packages share one global namespace. Spatz's
# copies of the files that use it are renamed to spatz_rvv_pkg into build/hw
# and swapped into the generated source scripts (works for Vivado as well).
K9R5_SPATZ_VPU     := $(shell $(BENDER) path spatz_vpu 2>/dev/null)
K9R5_RVV_RENAME    := $(K9R5_HW_BUILD)/spatz_vpu
K9R5_RVV_SRCS      := $(shell grep -rlw rvv_pkg $(K9R5_SPATZ_VPU)/hw/src --include=*.sv 2>/dev/null)
K9R5_RVV_COPIES    := $(patsubst $(K9R5_SPATZ_VPU)/%,$(K9R5_RVV_RENAME)/%,$(K9R5_RVV_SRCS))
# spatz_pkg.sv is (re)generated by clustergen
$(K9R5_SPATZ_VPU)/hw/src/generated/spatz_pkg.sv: $(K9R5_SPATZ_WRAPPER)
$(K9R5_RVV_RENAME)/%: $(K9R5_SPATZ_VPU)/%
	mkdir -p $(dir $@)
	sed -E 's/\<rvv_pkg\>/spatz_rvv_pkg/g' $< > $@

.PHONY: k9r5-spatz-gen
k9r5-spatz-gen: $(K9R5_SPATZ_WRAPPER) $(K9R5_SPATZ_BOOTROM) $(K9R5_RVV_COPIES)

#########################################
# Source swaps in generated scripts     #
#########################################

# Tracked submodule files replaced by K9R5-built copies in Bender-generated
# source lists, as <path relative to this repo>=<replacement>.
K9R5_SRC_SWAPS = spatz/hw/system/spatz_cluster/src/generated/spatz_cluster_wrapper.sv=$(K9R5_SPATZ_WRAPPER) \
                 spatz/hw/system/spatz_cluster/src/generated/bootrom.sv=$(K9R5_SPATZ_BOOTROM) \
                 $(foreach f,$(K9R5_RVV_SRCS),$(patsubst $(K9R5_ROOT)/%,%,$(f))=$(patsubst $(K9R5_SPATZ_VPU)/%,$(K9R5_RVV_RENAME)/%,$(f)))
K9R5_SRC_SWAP_DEPS = $(foreach s,$(K9R5_SRC_SWAPS),$(lastword $(subst =, ,$(s))))
k9r5_swap_from = $(K9R5_ROOT)/$(firstword $(subst =, ,$(1)))
k9r5_swap_to   = $(lastword $(subst =, ,$(1)))
# Fails if a swapped file is missing from the list (e.g. renamed upstream)
k9r5_swap_check = $(foreach s,$(K9R5_SRC_SWAPS),grep -qxF '$(call k9r5_swap_from,$(s))' $(1) || \
                  { echo "$(call k9r5_swap_from,$(s)) not in $(1)"; exit 1; };)
k9r5_swap_sed   = $(foreach s,$(K9R5_SRC_SWAPS),-e 's|^$(call k9r5_swap_from,$(s))$$|$(call k9r5_swap_to,$(s))|')

k9r5-xilinx:
	rm -f $(CHS_XILINX_DIR)/scripts/add_sources.$(K9R5_BOARD).tcl
	$(MAKE) $(CHS_XILINX_DIR)/scripts/add_sources.$(K9R5_BOARD).tcl
	$(MAKE) chs-xilinx-$(K9R5_BOARD)

k9r5-xilinx-program:
	$(MAKE) chs-xilinx-program-$(K9R5_BOARD)

k9r5-xilinx-flash:
	$(MAKE) chs-xilinx-flash-$(K9R5_BOARD)

####################################
# K9R5 SoC simulation (Verilator)  #
####################################

# The full K9R5 system (Cheshire with Ara and the Spatz cluster) with the
# testbench in target/sim/verilator. Programs are preloaded and started from
# idle boot like Cheshire's testbench with serial link preload: segments in
# DRAM directly into the testbench's memory, all others over the serial link.
# Uses Spatz's pinned Verilator (5.050): built with Ara's (5.047-devel, see
# Ara's testbench below), a Spatz core's memory accesses never complete when
# all eight cluster cores run.
K9R5_VLT_DIR     := $(K9R5_ROOT)/target/sim/verilator
K9R5_VLT_PATH    ?= $(SPATZ_ROOT)/install/verilator/bin
K9R5_VLT_THREADS ?= 4
K9R5_VLT_JOBS    ?= $(shell nproc)
# 1: build with FST tracing (in its own directory, so both models can exist),
# enabled per run with K9R5_SIM_TRACE=<file.fst>
K9R5_VLT_TRACE   ?= 0
# Extra Verilator arguments
K9R5_VLT_ARGS    ?=
K9R5_VLT_BUILD   := $(K9R5_VLT_DIR)/build$(if $(filter 1,$(K9R5_VLT_TRACE)),-trace)
K9R5_VLT_FLIST   := $(K9R5_VLT_BUILD)/k9r5.f
K9R5_VLT_MODEL   := $(K9R5_VLT_BUILD)/Vtb_k9r5_vlt

# --timing for Spatz's instruction tracers (logs/trace_hart_*.dasm). Some IPs
# convert integers to enums implicitly (ENUMVALUE), which Verilator rejects.
# -fno-dfg: with Verilator's DFG optimizer, CVA6 hangs in the boot ROM (only
# in models built without tracing). -O2 instead of Verilator's default -Os
# runs ~15% faster. --hierarchical verilates Spatz's execution unit once for
# all cluster cores (hier_block in config.vlt): flattened, eight cores need
# more than 32 GB. Like Ara's flow, traced models are flattened.
K9R5_VLT_FLAGS := --cc --exe --build -j $(K9R5_VLT_JOBS) --top-module tb_k9r5_vlt \
                  --Mdir $(K9R5_VLT_BUILD)/obj -o $(K9R5_VLT_MODEL) \
                  --timing -O3 -fno-dfg --x-assign fast --x-initial fast --noassert \
                  -DASSERTS_OFF -DCOMMON_CELLS_ASSERTS_OFF \
                  --threads $(K9R5_VLT_THREADS) -MAKEFLAGS OPT_FAST=-O2 \
                  -Wno-fatal -Wno-lint -Wno-style -Wno-ENUMVALUE \
                  $(if $(filter 1,$(K9R5_VLT_TRACE)),--trace-fst --trace-structs,--hierarchical) $(K9R5_VLT_ARGS)

# Simulated-time limit per run (0 for none). A program that traps sits in
# Cheshire's trap handler forever, so without a limit a failing run never ends.
BINARY           ?=
K9R5_SIM_TIMEOUT ?= 100ms
K9R5_SIM_TRACE   ?=
# Extra plusargs, e.g. +PROGRESS=100000 (print hart 0's pc every 100k cycles)
K9R5_SIM_ARGS    ?=
K9R5_SIM_LOG      = $(K9R5_VLT_BUILD)/k9r5-sim.$(notdir $(BINARY)).log

.PHONY: k9r5-sim-build k9r5-sim

# Regenerates the file list (rewritten only when it changes); Verilator then
# rebuilds the model only if a source changed. DRAMSys (dram_rtl_sim) is left
# out: unused, and its DPI imports would need its C++ library.
k9r5-sim-build: $(K9R5_SRC_SWAP_DEPS)
	@test -x $(K9R5_VLT_PATH)/verilator || \
		{ echo "No Verilator in $(K9R5_VLT_PATH); rebuild the image or set K9R5_VLT_PATH."; exit 1; }
	mkdir -p $(K9R5_VLT_BUILD)
	$(BENDER) script verilator $(CHS_BENDER_RTL_FLAGS) -e dram_rtl_sim > $(K9R5_VLT_FLIST).tmp
	@$(call k9r5_swap_check,$(K9R5_VLT_FLIST).tmp)
	sed -i $(k9r5_swap_sed) $(K9R5_VLT_FLIST).tmp
	cmp -s $(K9R5_VLT_FLIST).tmp $(K9R5_VLT_FLIST) && rm $(K9R5_VLT_FLIST).tmp || mv $(K9R5_VLT_FLIST).tmp $(K9R5_VLT_FLIST)
	$(K9R5_VLT_PATH)/verilator $(K9R5_VLT_FLAGS) -f $(K9R5_VLT_FLIST) \
		$(K9R5_VLT_DIR)/config.vlt $(K9R5_VLT_DIR)/tb_k9r5_vlt.cpp

# Runs BINARY on the model built by k9r5-sim-build (not rebuilt here, so runs
# can go in parallel); fails unless the program returns 0. Snitch traces go to
# logs/ next to the log.
k9r5-sim:
	@test -n "$(BINARY)" || { echo "Usage: make k9r5-sim BINARY=<elf>"; exit 1; }
	@test -x $(K9R5_VLT_MODEL) || { echo "Run 'make k9r5-sim-build' first."; exit 1; }
	cd $(K9R5_VLT_BUILD) && $(K9R5_VLT_MODEL) +BINARY=$(abspath $(BINARY)) \
		+TIMEOUT=$(K9R5_SIM_TIMEOUT) $(if $(K9R5_SIM_TRACE),+TRACE=$(abspath $(K9R5_SIM_TRACE))) $(K9R5_SIM_ARGS) \
		| tee $(K9R5_SIM_LOG)
	@grep -q '^\[K9R5\] SUCCESS' $(K9R5_SIM_LOG)

###########################
# Ara bare-metal software #
###########################

# Ara's vector tests for Cheshire (ara/cheshire/sw), built with Cheshire's
# rules into sw/build/ara. Sources are copied flat, as Ara's own flow does,
# because the tests include their .body files and headers by bare name.
ARA_CHS_SW       := $(ARA_ROOT)/cheshire/sw
K9R5_SW_ARA_DIR  := $(K9R5_ROOT)/sw/build/ara
K9R5_SW_ARA_LINK ?= spm dram

K9R5_SW_ARA_C    := $(addprefix $(K9R5_SW_ARA_DIR)/,$(notdir \
                    $(wildcard $(ARA_CHS_SW)/src/*.c $(ARA_CHS_SW)/src/tests/*.c)))
K9R5_SW_ARA_DEPS := $(addprefix $(K9R5_SW_ARA_DIR)/,$(notdir \
                    $(wildcard $(ARA_CHS_SW)/include/*.h $(ARA_CHS_SW)/src/tests/body/*.body)))
K9R5_SW_ARA_ELF  := $(foreach l,$(K9R5_SW_ARA_LINK),$(K9R5_SW_ARA_C:.c=.$(l).elf))
K9R5_SW_ARA_ALL  := $(K9R5_SW_ARA_ELF) $(K9R5_SW_ARA_ELF:.elf=.dump)

# Cheshire's flags with the V extension. EEW and PRINTF default in
# rvv_test.h; pass ARA_EEW / ARA_PRINTF to override them. The rvv_test_*
# sources predate GCC 14, which made int-conversion and return-mismatch
# errors by default; keep them as warnings instead of patching Ara.
K9R5_SW_ARA_FLAGS := $(subst rv64gc,rv64gcv,$(CHS_SW_FLAGS)) -DCHESHIRE \
                     -Wno-error=int-conversion -Wno-error=return-mismatch \
                     -DNR_LANES=$(nr_lanes) -DVLEN=$(vlen) -DARA_NR_LANES=$(nr_lanes) \
                     $(if $(ARA_EEW),-DEEW=$(ARA_EEW)) $(if $(ARA_PRINTF),-DPRINTF=$(ARA_PRINTF))

# `private` keeps these flags off shared prerequisites such as libcheshire.a
$(K9R5_SW_ARA_ALL) $(K9R5_SW_ARA_C:.c=.o): private CHS_SW_FLAGS := $(K9R5_SW_ARA_FLAGS)
$(K9R5_SW_ARA_C:.c=.o): $(K9R5_SW_ARA_DEPS)
.SECONDARY: $(K9R5_SW_ARA_C)

# Copies get sw/patches/ara/<file>.patch applied when one exists (K9R5 fixes
# to Ara's sources, which stay untouched). Secondary expansion is enabled by
# Cheshire's xilinx.mk.
K9R5_SW_ARA_PATCHES := $(K9R5_ROOT)/sw/patches/ara
k9r5_sw_ara_copy = cp $< $@ && if [ -f $(K9R5_SW_ARA_PATCHES)/$(notdir $@).patch ]; then \
                   patch -s $@ < $(K9R5_SW_ARA_PATCHES)/$(notdir $@).patch; fi
k9r5_sw_ara_patch = $$(wildcard $(K9R5_SW_ARA_PATCHES)/$$(notdir $$@).patch)

$(K9R5_SW_ARA_DIR)/%.c: $(ARA_CHS_SW)/src/%.c $(k9r5_sw_ara_patch) | $(K9R5_SW_ARA_DIR)
	$(k9r5_sw_ara_copy)
$(K9R5_SW_ARA_DIR)/%.c: $(ARA_CHS_SW)/src/tests/%.c $(k9r5_sw_ara_patch) | $(K9R5_SW_ARA_DIR)
	$(k9r5_sw_ara_copy)
$(K9R5_SW_ARA_DIR)/%.h: $(ARA_CHS_SW)/include/%.h $(k9r5_sw_ara_patch) | $(K9R5_SW_ARA_DIR)
	$(k9r5_sw_ara_copy)
$(K9R5_SW_ARA_DIR)/%.body: $(ARA_CHS_SW)/src/tests/body/%.body $(k9r5_sw_ara_patch) | $(K9R5_SW_ARA_DIR)
	$(k9r5_sw_ara_copy)
$(K9R5_SW_ARA_DIR):
	mkdir -p $@

.PHONY: k9r5-sw-ara
k9r5-sw-ara: $(K9R5_SW_ARA_ALL)

#########################
# K9R5 CVA6 software    #
#########################

# K9R5's own programs for CVA6 (sw/k9r5), built with Cheshire's rules into
# sw/build/k9r5, with Spatz's runtime headers (cluster peripheral registers).
K9R5_SW_SRC   := $(K9R5_ROOT)/sw/k9r5
K9R5_SW_BUILD := $(K9R5_ROOT)/sw/build/k9r5
K9R5_SW_C     := $(addprefix $(K9R5_SW_BUILD)/,$(notdir $(wildcard $(K9R5_SW_SRC)/*.c)))
K9R5_SW_ELF   := $(foreach l,spm dram,$(K9R5_SW_C:.c=.$(l).elf))

$(K9R5_SW_BUILD)/%.c: $(K9R5_SW_SRC)/%.c
	mkdir -p $(dir $@)
	cp $< $@
.SECONDARY: $(K9R5_SW_C)
$(K9R5_SW_ELF) $(K9R5_SW_ELF:.elf=.dump) $(K9R5_SW_C:.c=.o): \
	private CHS_SW_INCLUDES := $(CHS_SW_INCLUDES) -I$(SPATZ_ROOT)/sw/snRuntime/include

.PHONY: k9r5-sw
k9r5-sw: $(K9R5_SW_ELF) $(K9R5_SW_ELF:.elf=.dump)

##########################
# Spatz cluster software #
##########################

# Programs for the Spatz cluster (sw/spatz/*.c), built with Spatz's runtime
# and LLVM by CMake into sw/build/spatz/cluster. Each is embedded in a CVA6
# launcher (sw/spatz/launch) as sw/build/spatz/<prog>.{spm,dram}.elf, ready for
# k9r5-sim: the image is linked at the cluster's DRAM window, CVA6 wakes all
# cores and returns the cluster program's exit code.
K9R5_SPATZ_SW_SRC     := $(K9R5_ROOT)/sw/spatz
K9R5_SPATZ_SW_BUILD   := $(K9R5_ROOT)/sw/build/spatz
K9R5_SPATZ_SW_CLUSTER := $(K9R5_SPATZ_SW_BUILD)/cluster
K9R5_SPATZ_LLVM       ?= $(SPATZ_ROOT)/install/llvm
K9R5_SPATZ_PROGS      := $(basename $(notdir $(wildcard $(K9R5_SPATZ_SW_SRC)/*.c)))
K9R5_SPATZ_ELF        := $(foreach p,$(K9R5_SPATZ_PROGS),$(foreach l,spm dram,$(K9R5_SPATZ_SW_BUILD)/$(p).$(l).elf))

# Cluster parameters from K9R5_SPATZ_CFG, read once and only when needed:
# DRAM window origin and size, cores, base hart ID, TCDM base and size, and
# the derived peripheral base and mailbox (last 256 B of the DRAM window)
K9R5_SPATZ_PARAMS = $(eval K9R5_SPATZ_PARAMS := $(shell $(PYTHON) -c "import jstyleson; \
    c = jstyleson.load(open('$(K9R5_SPATZ_CFG)')); k = c['cluster']; d = c['dram']; \
    t = k['tcdm']['size'] * 1024; \
    print(*map(hex, [d['address'], d['length'], len(k['cores']), k['cluster_base_hartid'], \
        k['cluster_base_addr'], t, k['cluster_base_addr'] + t, d['address'] + d['length'] - 256]))"))$(K9R5_SPATZ_PARAMS)
k9r5_spatz_param = $(word $(1),$(K9R5_SPATZ_PARAMS))

.PHONY: k9r5-sw-spatz k9r5-sw-spatz-cluster
k9r5-sw-spatz: $(K9R5_SPATZ_ELF) $(K9R5_SPATZ_ELF:.elf=.dump)

# CMake rebuilds only what changed; every image below depends on this step
k9r5-sw-spatz-cluster: $(K9R5_HW_BUILD)/spatz/encoding.h
	cmake -S $(K9R5_SPATZ_SW_SRC) -B $(K9R5_SPATZ_SW_CLUSTER) \
		-DLLVM_PATH=$(K9R5_SPATZ_LLVM) -DELEN=64 \
		-DSPATZ_CLUSTER_CFG=$(notdir $(K9R5_SPATZ_CFG)) -DSPATZ_CLUSTER_PLATFORM=cheshire \
		-DSPATZ_CLUSTER_MEMORY_ORIGIN=$(call k9r5_spatz_param,1) \
		-DSPATZ_CLUSTER_MEMORY_SIZE=$(call k9r5_spatz_param,2) \
		-DSNRT_CLUSTER_CORE_NUM=$(call k9r5_spatz_param,3) \
		-DSNRT_BASE_HARTID=$(call k9r5_spatz_param,4) \
		-DSNRT_TCDM_START_ADDR=$(call k9r5_spatz_param,5) \
		-DSNRT_TCDM_SIZE=$(call k9r5_spatz_param,6) -DSNRT_CLUSTER_OFFSET=0 \
		-DK9R5_SPATZ_MAILBOX=$(call k9r5_spatz_param,8) \
		-DK9R5_ENCODING_DIR=$(K9R5_HW_BUILD)/spatz
	cmake --build $(K9R5_SPATZ_SW_CLUSTER) -j $(shell nproc)

# The cluster program's flat image and entry point, as an object for CVA6
$(K9R5_SPATZ_SW_BUILD)/%.image.o: $(K9R5_SPATZ_SW_SRC)/launch/spatz_image.S k9r5-sw-spatz-cluster
	$(K9R5_SPATZ_LLVM)/bin/llvm-objcopy -O binary $(K9R5_SPATZ_SW_CLUSTER)/$*.elf $(@:.o=.bin)
	$(CHS_SW_CC) $(CHS_SW_CCFLAGS) -c $< -o $@ -DSPATZ_BIN='"$(@:.o=.bin)"' \
		-DSPATZ_ENTRY=$$($(K9R5_SPATZ_LLVM)/bin/llvm-readelf -h $(K9R5_SPATZ_SW_CLUSTER)/$*.elf | awk '/Entry/ {print $$4}')

$(K9R5_SPATZ_SW_BUILD)/%.c: $(K9R5_SPATZ_SW_SRC)/launch/spatz_launch.c
	mkdir -p $(dir $@)
	cp $< $@
.SECONDARY: $(K9R5_SPATZ_PROGS:%=$(K9R5_SPATZ_SW_BUILD)/%.c)

$(K9R5_SPATZ_ELF) $(K9R5_SPATZ_ELF:.elf=.dump) $(K9R5_SPATZ_PROGS:%=$(K9R5_SPATZ_SW_BUILD)/%.o): \
	private CHS_SW_INCLUDES += -I$(K9R5_SPATZ_SW_SRC)/include -I$(SPATZ_ROOT)/sw/snRuntime/include
$(K9R5_SPATZ_ELF) $(K9R5_SPATZ_PROGS:%=$(K9R5_SPATZ_SW_BUILD)/%.o): \
	private CHS_SW_CCFLAGS += -DK9R5_SPATZ_CORES=$(call k9r5_spatz_param,3) \
		-DK9R5_SPATZ_PERIPH_BASE=$(call k9r5_spatz_param,7) -DK9R5_SPATZ_MAILBOX=$(call k9r5_spatz_param,8)
$(K9R5_SPATZ_ELF): private CHS_SW_LDFLAGS += -Wl,--section-start=.spatz_image=$(call k9r5_spatz_param,1)
define k9r5_spatz_prog
$(K9R5_SPATZ_SW_BUILD)/$(1).spm.elf $(K9R5_SPATZ_SW_BUILD)/$(1).dram.elf: $(K9R5_SPATZ_SW_BUILD)/$(1).image.o
$(K9R5_SPATZ_SW_BUILD)/$(1).spm.elf $(K9R5_SPATZ_SW_BUILD)/$(1).dram.elf: \
	private CHS_SW_LIBS += $(K9R5_SPATZ_SW_BUILD)/$(1).image.o
endef
$(foreach p,$(K9R5_SPATZ_PROGS),$(eval $(call k9r5_spatz_prog,$(p))))

#########################
# Linux in simulation   #
#########################

# Linux on the K9R5 Verilator model (k9r5-sim). The testbench has no SD or
# flash models, so instead of Cheshire's boot ROM -> ZSL -> OpenSBI + U-Boot ->
# uImage chain, k9r5-sim preloads one ELF into DRAM: OpenSBI's fw_payload
# (platform sw/linux/opensbi/k9r5) with the Linux Image as payload, the device
# tree sw/linux/k9r5-sim.dts embedded, and the initramfs built into the kernel.
#
# The stack is the one of Ara's Cheshire Linux flow (ara/cheshire/sw/cva6-sdk):
# its buildroot (glibc toolchain, busybox), Linux 6.5 with its kernel config,
# and its OpenSBI fork. Everything is built out of tree into K9R5_LINUX_DIR,
# one directory per variant:
#   min      kernel and a static /init (sw/linux/init) that prints the boot's
#            cycle and instruction counts
#   busybox  buildroot's busybox userland, /init = sw/linux/rootfs/k9r5-init.sh
#   rvv      busybox plus Ara's RVV apps (K9R5_LINUX_RVV_APPS), V in the DT
# /init prints K9R5_LINUX_PASS, which ends k9r5-linux-sim with SUCCESS.
K9R5_CVA6_SDK         := $(ARA_ROOT)/cheshire/sw/cva6-sdk
K9R5_LINUX_SW         := $(K9R5_ROOT)/sw/linux
K9R5_LINUX_DIR        ?= $(K9R5_ROOT)/build/linux
K9R5_LINUX_VARIANT    ?= min
# UART baud rate of OpenSBI, Linux and the testbench: divisor 4 at 200 MHz,
# 640 cycles per character instead of ~17k at 115200
K9R5_LINUX_BAUD       ?= 3125000
# Simulated-time limit of k9r5-linux-sim (0 for none) and its end markers
K9R5_LINUX_TIMEOUT    ?= 0
K9R5_LINUX_PASS       ?= K9R5_LINUX_PASS
K9R5_LINUX_FAIL       ?= Kernel panic
# 1: stop the idle Spatz cluster's clock while Linux runs (testbench
# +SPATZ_CLK_GATE, the RTL is unchanged); 0 for the strict ungated run
K9R5_LINUX_SPATZ_GATE ?= 1
# Print hart 0's pc every this many cycles (util/k9r5-pc2sym.sh decodes it)
K9R5_LINUX_PROGRESS   ?= 10000000
# Extra testbench plusargs
K9R5_LINUX_SIM_ARGS   ?=
# Ara apps (ara/apps) in the rvv variant, and their problem size
K9R5_LINUX_RVV_APPS   ?= fdotproduct
K9R5_LINUX_RVV_ARGS   ?= 64
# Spike pre-check (k9r5-linux-spike): wall-clock seconds and Spike arguments.
# The image's Spike gates vector FP16 (fdotproduct's e16 part) on Zfh and
# does not know Zvfh. -m gives Spike the simulated 128 MiB at 0x8000_0000
# (its default 2 GiB costs ~20M instructions of memmap setup).
K9R5_LINUX_SPIKE_TIMEOUT ?= 1800
k9r5_comma := ,
K9R5_LINUX_SPIKE_ARGS    ?= --isa=$(K9R5_LINUX_ISA)$(if $(filter rvv,$(K9R5_LINUX_VARIANT)),_zfh --varch=vlen:$(vlen)$(k9r5_comma)elen:64$(k9r5_comma)slen:$(vlen)) \
                            -m0x80000000:0x8000000
# The device tree's /chosen/rng-seed (32 bytes, hex): neither the model nor
# Spike has an entropy source, and an unseeded crng costs ~30M cycles of
# reseeding during boot. Fixed, as befits a simulation.
K9R5_LINUX_RNG_SEED ?= 4b 39 52 35 2d 73 69 6d 2d 72 6e 67 2d 73 65 65 64 2d 30 31 32 33 34 35 36 37 38 39 61 62 63 64

# Linux 6.5, as cva6-sdk's buildroot64_V_defconfig, from the release tarball
K9R5_LINUX_VERSION := 6.5
K9R5_LINUX_SHA256  := 7a574bbc20802ea76b52ca7faf07267f72045e861b18915c5272a98c27abf884
K9R5_LINUX_URL     := https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$(K9R5_LINUX_VERSION).tar.xz
K9R5_LINUX_SRC     := $(K9R5_LINUX_DIR)/linux-$(K9R5_LINUX_VERSION)
K9R5_LINUX_DL      := $(K9R5_LINUX_DIR)/dl

K9R5_BR_OUT    := $(K9R5_LINUX_DIR)/buildroot
K9R5_BR_PREFIX := $(K9R5_BR_OUT)/host/bin/riscv64-buildroot-linux-gnu-
# Buildroot runs as its own top-level make (it does not support being part of
# another make's jobserver), with downloads and ccache under K9R5_LINUX_DIR
# (the container's HOME is /tmp)
k9r5_br = env -u MAKEFLAGS -u MFLAGS -u MAKEOVERRIDES -u MAKELEVEL \
          BR2_DL_DIR=$(K9R5_LINUX_DL) BR2_CCACHE_DIR=$(K9R5_LINUX_DIR)/ccache make -C $(K9R5_BR_OUT)

K9R5_LINUX_OUT  := $(K9R5_LINUX_DIR)/$(K9R5_LINUX_VARIANT)
K9R5_LINUX_KOUT := $(K9R5_LINUX_OUT)/kernel
K9R5_LINUX_FW   := $(K9R5_LINUX_OUT)/fw_payload.elf
K9R5_LINUX_ISA  := rv64imafdc$(if $(filter rvv,$(K9R5_LINUX_VARIANT)),v)
K9R5_LINUX_BOOTARGS := earlycon=sbi console=ttyS0,$(K9R5_LINUX_BAUD) rdinit=/init
k9r5_kmake = $(MAKE) -C $(K9R5_LINUX_SRC) O=$(K9R5_LINUX_KOUT) ARCH=riscv \
             CROSS_COMPILE=$(K9R5_BR_PREFIX) -j $(shell nproc)
# OpenSBI's ISA string as cva6-sdk's, with Zicsr spelled out for GCC 13
k9r5_sbi = $(MAKE) -C $(K9R5_CVA6_SDK)/opensbi CROSS_COMPILE=$(K9R5_BR_PREFIX) \
           PLATFORM_RISCV_XLEN=64 PLATFORM_RISCV_ISA=rv64imafdc_zicsr_zifencei \
           FW_PAYLOAD_PATH=$(K9R5_LINUX_KOUT)/arch/riscv/boot/Image
# Device tree addresses the kernel must stay below (sw/linux/opensbi/k9r5/config.mk)
K9R5_LINUX_KERNEL_ADDR := 0x82200000
K9R5_LINUX_FDT_ADDR    := 0x87E00000

# Contents of the variant's initramfs: every variant gets the entries in
# sw/linux/initramfs.list and its own list (written by k9r5-linux), busybox and
# rvv also buildroot's target directory (a cpio archive could not be merged
# with the lists). Owned by the building user, mapped to root.
K9R5_LINUX_RVV_BINS := $(K9R5_LINUX_RVV_APPS:%=$(K9R5_LINUX_DIR)/rvv/apps/%)
K9R5_LINUX_INITRAMFS = $(K9R5_LINUX_SW)/initramfs.list $(K9R5_LINUX_OUT)/initramfs.list \
                       $(if $(filter min,$(K9R5_LINUX_VARIANT)),,$(K9R5_BR_OUT)/target)
k9r5_linux_list_min     = file /init $(K9R5_LINUX_OUT)/init 0755 0 0
k9r5_linux_list_busybox = file /init $(K9R5_LINUX_SW)/rootfs/k9r5-init.sh 0755 0 0
k9r5_linux_list_rvv     = $(k9r5_linux_list_busybox)\ndir /k9r5 0755 0 0\ndir /k9r5/rvv 0755 0 0\
                          $(foreach a,$(K9R5_LINUX_RVV_APPS),\nfile /k9r5/rvv/$(a) $(K9R5_LINUX_DIR)/rvv/apps/$(a) 0755 0 0)
# Files the variant needs before the kernel is built
k9r5_linux_needs_min     = $(K9R5_LINUX_OUT)/init
k9r5_linux_needs_busybox = $(K9R5_BR_OUT)/target/bin/busybox
k9r5_linux_needs_rvv     = $(k9r5_linux_needs_busybox) $(K9R5_LINUX_RVV_BINS)

# Write $(2) (printf format) to $(1) only if it changed, so that the kernel
# and OpenSBI are not rebuilt for nothing
k9r5_write_if_changed = printf '$(2)\n' > $(1).tmp && \
                        { cmp -s $(1).tmp $(1) && rm $(1).tmp || mv $(1).tmp $(1); }

.PHONY: k9r5-linux-buildroot k9r5-linux k9r5-linux-sim k9r5-linux-spike

# Buildroot's configuration, out of tree (the cva6-sdk checkout stays clean)
$(K9R5_BR_OUT)/.config: $(K9R5_LINUX_SW)/buildroot_defconfig
	mkdir -p $(K9R5_BR_OUT)
	env -u MAKEFLAGS -u MFLAGS -u MAKEOVERRIDES -u MAKELEVEL \
		make -C $(K9R5_CVA6_SDK)/buildroot O=$(K9R5_BR_OUT) BR2_DEFCONFIG=$< defconfig

# The glibc toolchain (about an hour the first time), then the userland
$(K9R5_BR_PREFIX)gcc: $(K9R5_BR_OUT)/.config
	$(k9r5_br) toolchain
	touch $@
$(K9R5_BR_OUT)/target/bin/busybox: $(K9R5_BR_OUT)/.config
	$(k9r5_br)
k9r5-linux-buildroot: $(K9R5_BR_OUT)/.config
	$(k9r5_br)

# Kernel sources, checked against the release checksum
$(K9R5_LINUX_SRC)/Makefile:
	mkdir -p $(K9R5_LINUX_DL)
	test -f $(K9R5_LINUX_DL)/$(notdir $(K9R5_LINUX_URL)) || \
		{ wget -q -O $(K9R5_LINUX_DL)/$(notdir $(K9R5_LINUX_URL)).part $(K9R5_LINUX_URL) && \
		  mv $(K9R5_LINUX_DL)/$(notdir $(K9R5_LINUX_URL)).part $(K9R5_LINUX_DL)/$(notdir $(K9R5_LINUX_URL)); }
	echo "$(K9R5_LINUX_SHA256)  $(K9R5_LINUX_DL)/$(notdir $(K9R5_LINUX_URL))" | sha256sum -c -
	tar -C $(K9R5_LINUX_DIR) -xf $(K9R5_LINUX_DL)/$(notdir $(K9R5_LINUX_URL))
	touch $@

# min: the static /init
$(K9R5_LINUX_DIR)/min/init: $(K9R5_LINUX_SW)/init/k9r5_init.c $(K9R5_BR_PREFIX)gcc
	mkdir -p $(dir $@)
	$(K9R5_BR_PREFIX)gcc -O2 -Wall -static -o $@ $<

# rvv: Ara's apps built for Linux with the buildroot GCC, as Ara's
# cheshire/sw/cva6-sdk.mk does (-B: the objects are shared with bare-metal
# builds). The generated data.S is removed to keep the submodule clean.
# ARA_DIR is given because Ara finds it with git, which fails in the container
# when the repository is a git worktree (its .git points outside the mount).
$(K9R5_LINUX_DIR)/rvv/apps/%: $(K9R5_BR_PREFIX)gcc
	$(MAKE) -C $(ARA_ROOT)/apps -B bin/$*-linux LINUX=1 config=$(ARA_CONFIGURATION) ARA_DIR=$(ARA_ROOT) \
		RISCV_PREFIX=$(K9R5_BR_PREFIX) $(if $(K9R5_LINUX_RVV_ARGS),def_args_$*="$(K9R5_LINUX_RVV_ARGS)")
	rm -f $(ARA_ROOT)/apps/$*/data.S
	mkdir -p $(dir $@)
	cp $(ARA_ROOT)/apps/bin/$*-linux $@

# The kernel's configuration: cva6-sdk's FPGA kernel, the simulation fragment,
# the variant's fragment and the generated initramfs source
$(K9R5_LINUX_KOUT)/.config: $(K9R5_CVA6_SDK)/configs/linux64_V_defconfig $(K9R5_LINUX_SW)/linux.fragment \
		$(wildcard $(K9R5_LINUX_SW)/$(K9R5_LINUX_VARIANT).fragment) $(K9R5_LINUX_OUT)/initramfs.fragment \
		| $(K9R5_LINUX_SRC)/Makefile
	mkdir -p $(K9R5_LINUX_KOUT)
	cd $(K9R5_LINUX_SRC) && ARCH=riscv CROSS_COMPILE=$(K9R5_BR_PREFIX) \
		./scripts/kconfig/merge_config.sh -O $(K9R5_LINUX_KOUT) $^

# Image, device tree and fw_payload for K9R5_LINUX_VARIANT
k9r5-linux:
	@case "$(K9R5_LINUX_VARIANT)" in min|busybox|rvv) ;; \
		*) echo "K9R5_LINUX_VARIANT must be min, busybox or rvv"; exit 1;; esac
	@test -f $(K9R5_CVA6_SDK)/Makefile || { echo "No cva6-sdk in $(K9R5_CVA6_SDK): run 'make k9r5-deps' on the host."; exit 1; }
	$(MAKE) $(K9R5_BR_PREFIX)gcc $(K9R5_LINUX_SRC)/Makefile $(k9r5_linux_needs_$(K9R5_LINUX_VARIANT))
	mkdir -p $(K9R5_LINUX_OUT)
	@$(call k9r5_write_if_changed,$(K9R5_LINUX_OUT)/initramfs.list,$(k9r5_linux_list_$(K9R5_LINUX_VARIANT)))
	@$(call k9r5_write_if_changed,$(K9R5_LINUX_OUT)/initramfs.fragment,CONFIG_INITRAMFS_SOURCE=\"$(K9R5_LINUX_INITRAMFS)\"\nCONFIG_INITRAMFS_ROOT_UID=$(shell id -u)\nCONFIG_INITRAMFS_ROOT_GID=$(shell id -g))
	$(MAKE) $(K9R5_LINUX_KOUT)/.config
	$(k9r5_kmake) Image
	cp $(K9R5_LINUX_KOUT)/vmlinux $(K9R5_LINUX_KOUT)/System.map $(K9R5_LINUX_OUT)/
	@# The kernel's image_size header field covers its .bss as well
	@end=$$(( $(K9R5_LINUX_KERNEL_ADDR) + $$(od -An -t u8 -j 16 -N 8 $(K9R5_LINUX_KOUT)/arch/riscv/boot/Image) )); \
		printf 'Kernel at $(K9R5_LINUX_KERNEL_ADDR)-0x%x, device tree at $(K9R5_LINUX_FDT_ADDR)\n' $$end; \
		test $$end -le $$(( $(K9R5_LINUX_FDT_ADDR) )) || { echo "Kernel overlaps the device tree"; exit 1; }
	cpp -P -nostdinc -undef -x assembler-with-cpp -DK9R5_ISA='"$(K9R5_LINUX_ISA)"' \
		-DK9R5_BAUD=$(K9R5_LINUX_BAUD) -DK9R5_BOOTARGS='"$(K9R5_LINUX_BOOTARGS)"' \
		-DK9R5_RNG_SEED='$(K9R5_LINUX_RNG_SEED)' \
		$(K9R5_LINUX_SW)/k9r5-sim.dts > $(K9R5_LINUX_OUT)/k9r5-sim.dts
	dtc -I dts -O dtb -i $(CHS_ROOT)/sw/boot -o $(K9R5_LINUX_OUT)/k9r5-sim.dtb $(K9R5_LINUX_OUT)/k9r5-sim.dts
	@# OpenSBI does not track its payload and device tree: relink the firmware
	rm -rf $(K9R5_LINUX_OUT)/opensbi/platform/k9r5/firmware
	$(k9r5_sbi) O=$(K9R5_LINUX_OUT)/opensbi PLATFORM_DIR=$(K9R5_LINUX_SW)/opensbi/k9r5 \
		FW_FDT_PATH=$(K9R5_LINUX_OUT)/k9r5-sim.dtb
	cp $(K9R5_LINUX_OUT)/opensbi/platform/k9r5/firmware/fw_payload.elf $(K9R5_LINUX_FW)
	@echo "Built $(K9R5_LINUX_FW)"

# Boot it on the K9R5 model (built by k9r5-sim-build): the testbench decodes
# the UART at K9R5_LINUX_BAUD and ends the run at the first line containing
# K9R5_LINUX_PASS or K9R5_LINUX_FAIL. Runs take hours: start them in the
# background and follow the log (target/sim/verilator/build/k9r5-linux-sim.<variant>.log).
k9r5-linux-sim: BINARY = $(K9R5_LINUX_FW)
# Every variant's payload is called fw_payload.elf: one log per variant, so
# that runs of several variants can go in parallel
k9r5-linux-sim: K9R5_SIM_LOG = $(K9R5_VLT_BUILD)/k9r5-linux-sim.$(K9R5_LINUX_VARIANT).log
k9r5-linux-sim: K9R5_SIM_TIMEOUT = $(K9R5_LINUX_TIMEOUT)
k9r5-linux-sim: K9R5_SIM_ARGS = +UART_BAUD=$(K9R5_LINUX_BAUD) '+UART_PASS=$(K9R5_LINUX_PASS)' \
                '+UART_FAIL=$(K9R5_LINUX_FAIL)' +UART_CYCLES=1 +PROGRESS=$(K9R5_LINUX_PROGRESS) \
                $(if $(filter 1,$(K9R5_LINUX_SPATZ_GATE)),+SPATZ_CLK_GATE=1) $(K9R5_LINUX_SIM_ARGS)
k9r5-linux-sim: k9r5-linux-sim-check k9r5-sim
.PHONY: k9r5-linux-sim-check
k9r5-linux-sim-check:
	@test -f $(K9R5_LINUX_FW) || { echo "No $(K9R5_LINUX_FW): run 'make k9r5-linux' first."; exit 1; }

# Functional pre-check on Spike (minutes instead of hours): the same kernel
# and initramfs with OpenSBI's generic platform and Spike's own device tree
# (HTIF console) plus the rng-seed, embedded in OpenSBI since this Spike has no
# --dtb. Spike does not model Cheshire, so this checks the software, not the
# SoC. Stops at the first pass or fail marker.
k9r5-linux-spike:
	@test -f $(K9R5_LINUX_KOUT)/arch/riscv/boot/Image || { echo "Run 'make k9r5-linux' first."; exit 1; }
	spike $(K9R5_LINUX_SPIKE_ARGS) --dump-dts $(K9R5_LINUX_KOUT)/vmlinux \
		| sed 's|^\( *\)chosen {|&\n\1  rng-seed = [$(K9R5_LINUX_RNG_SEED)];|' > $(K9R5_LINUX_OUT)/spike.dts
	dtc -I dts -O dtb -o $(K9R5_LINUX_OUT)/spike.dtb $(K9R5_LINUX_OUT)/spike.dts
	rm -rf $(K9R5_LINUX_OUT)/opensbi-spike/platform/generic/firmware
	$(k9r5_sbi) O=$(K9R5_LINUX_OUT)/opensbi-spike PLATFORM=generic FW_PAYLOAD_FDT_ADDR=$(K9R5_LINUX_FDT_ADDR) \
		FW_FDT_PATH=$(K9R5_LINUX_OUT)/spike.dtb
	$(K9R5_ROOT)/util/k9r5-run-until.sh $(K9R5_LINUX_SPIKE_TIMEOUT) $(K9R5_LINUX_OUT)/spike.log \
		'$(K9R5_LINUX_PASS)' '$(K9R5_LINUX_FAIL)|K9R5_LINUX_FAIL' -- \
		spike $(K9R5_LINUX_SPIKE_ARGS) $(K9R5_LINUX_OUT)/opensbi-spike/platform/generic/firmware/fw_payload.elf

##################################
# Ara standalone testbench (Verilator)
##################################

# Ara's own testbench: CVA6 + Ara with an ideal memory, verilated. It uses
# Ara's pinned dependencies (CVA6 alpha.1; Ara's crt0 enables the FPU itself,
# so the mstatus.FS bug does not affect it) and Ara's pinned Verilator, which
# the image installs in ara/install/verilator: with Verilator 5.050 about 30 of
# Ara's riscv-tests hang. Much faster than the full SoC (k9r5-sim).
K9R5_ARA_HW         := $(ARA_ROOT)/hardware
K9R5_ARA_APPS       := $(ARA_ROOT)/apps
K9R5_ARA_VERIL_PATH ?= $(ARA_ROOT)/install/verilator/bin
K9R5_ARA_MODEL_DIR  := $(K9R5_ARA_HW)/build/verilator
K9R5_ARA_MODEL      := $(K9R5_ARA_MODEL_DIR)/Vara_tb_verilator
K9R5_ARA_ARGS       := config=$(ARA_CONFIGURATION)
K9R5_ARA_JOBS       ?= $(shell nproc)
# Seconds per riscv-test (the slowest passing one takes ~1 min on 2 lanes)
K9R5_ARA_TIMEOUT    ?= 300

.PHONY: k9r5-ara-verilate k9r5-ara-app k9r5-ara-sim k9r5-ara-riscv-tests

# Ara's own flow: check out its dependencies, apply its RAM-model patch (adds
# the DPI functions that load programs), then verilate. A model built with a
# different Verilator is rebuilt.
k9r5-ara-verilate:
	@test -x $(K9R5_ARA_VERIL_PATH)/verilator || \
		{ echo "No Verilator in $(K9R5_ARA_VERIL_PATH); rebuild the image or set K9R5_ARA_VERIL_PATH."; exit 1; }
	$(MAKE) -C $(K9R5_ARA_HW) checkout
	grep -q simutil_memload $(K9R5_ARA_HW)/deps/tech_cells_generic/src/rtl/tc_sram.sv || \
		$(MAKE) -C $(K9R5_ARA_HW) apply-patches
	v="$$($(K9R5_ARA_VERIL_PATH)/verilator --version)"; \
	if [ "$$(cat $(K9R5_ARA_MODEL_DIR)/k9r5-verilator-version 2>/dev/null)" != "$$v" ]; then \
		rm -rf $(K9R5_ARA_MODEL_DIR); fi
	$(MAKE) -C $(K9R5_ARA_HW) verilate $(K9R5_ARA_ARGS) veril_path=$(K9R5_ARA_VERIL_PATH)
	$(K9R5_ARA_VERIL_PATH)/verilator --version > $(K9R5_ARA_MODEL_DIR)/k9r5-verilator-version

# Build one of Ara's apps, e.g. `make k9r5-ara-app APP=fmatmul ARGS="32 32 32"`
# (ARGS defaults to ara/apps/common/default_args.mk). The input data is always
# regenerated, and the generated data.S is removed to keep the submodule clean.
APP  ?=
ARGS ?=
k9r5-ara-app:
	@test -n "$(APP)" || { echo "Usage: make k9r5-ara-app APP=<app> [ARGS=\"...\"]"; exit 1; }
	rm -f $(K9R5_ARA_APPS)/bin/$(APP) $(K9R5_ARA_APPS)/$(APP)/data.S $(K9R5_ARA_APPS)/$(APP)/data.S.o
	$(MAKE) -C $(K9R5_ARA_APPS) bin/$(APP) $(K9R5_ARA_ARGS) $(if $(ARGS),def_args_$(APP)="$(ARGS)")
	rm -f $(K9R5_ARA_APPS)/$(APP)/data.S

# Run an app built by k9r5-ara-app on the Verilator model. The model writes
# CVA6's instruction trace (trace_hart_0.dasm) to its working directory.
k9r5-ara-sim:
	@test -n "$(APP)" || { echo "Usage: make k9r5-ara-sim APP=<app>"; exit 1; }
	@test -x $(K9R5_ARA_MODEL) || { echo "Run 'make k9r5-ara-verilate' first."; exit 1; }
	cd $(K9R5_ARA_HW)/build && $(K9R5_ARA_MODEL) -l ram,$(K9R5_ARA_APPS)/bin/$(APP),elf

# Build and run all of Ara's riscv-tests in parallel (K9R5_ARA_TESTS="..." for
# a subset); fails unless all pass.
k9r5-ara-riscv-tests:
	@test -x $(K9R5_ARA_MODEL) || { echo "Run 'make k9r5-ara-verilate' first."; exit 1; }
	$(MAKE) -C $(K9R5_ARA_APPS) riscv_tests $(K9R5_ARA_ARGS)
	$(K9R5_ROOT)/util/ara-riscv-tests.sh $(K9R5_ARA_MODEL) $(K9R5_ARA_APPS)/bin \
		$(K9R5_ARA_HW)/build/riscv-tests $(K9R5_ARA_JOBS) $(K9R5_ARA_TIMEOUT)

endif # K9R5_HOST_ONLY
