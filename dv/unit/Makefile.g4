TOPLEVEL_LANG = verilog
SIM ?= verilator
RTL_DIR = $(CURDIR)/../../rtl
MOD_DIR = $(CURDIR)/../../models
POOL_LINES ?= 4
CQ_DEPTH ?= 4
EXTRA_DEFINES ?=

VERILOG_SOURCES = \
  $(RTL_DIR)/lpddr4_addr_mapper.v \
  $(RTL_DIR)/lpddr4_apb_csr.v \
  $(RTL_DIR)/lpddr4_axi_v1_if.v \
  $(RTL_DIR)/lpddr4_data_pool.v \
  $(RTL_DIR)/lpddr4_bank_queue.v \
  $(RTL_DIR)/lpddr4_timing_guard.v \
  $(RTL_DIR)/lpddr4_refresh_ctrl.v \
  $(RTL_DIR)/lpddr4_scheduler.v \
  $(RTL_DIR)/lpddr4_dfi_v1_if.v \
  $(RTL_DIR)/lpddr4_mc_top.v \
  $(MOD_DIR)/lpddr4_dram_model.v \
  $(CURDIR)/g2a_sim_top.v

TOPLEVEL = g2a_sim_top
COCOTB_TEST_MODULES = test_g4_workloads
EXTRA_ARGS += -I$(RTL_DIR) --timing -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND -GPOOL_LINES=$(POOL_LINES) -GCQ_DEPTH=$(CQ_DEPTH) $(EXTRA_DEFINES)
export PYTHONPATH := $(MOD_DIR):$(CURDIR):$(PYTHONPATH)
export RANDOM_SEED ?= 202604

include $(shell cocotb-config --makefiles)/Makefile.sim
