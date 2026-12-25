TOPLEVEL_LANG = verilog
SIM ?= verilator
RTL_DIR = $(CURDIR)/../../rtl
MOD_DIR = $(CURDIR)/../../models
VERILOG_SOURCES = \
  $(RTL_DIR)/lpddr4_addr_mapper.v \
  $(RTL_DIR)/lpddr4_apb_csr.v \
  $(RTL_DIR)/lpddr4_axi_if.v \
  $(RTL_DIR)/lpddr4_dfi_if.v \
  $(RTL_DIR)/lpddr4_mc_g1_top.v \
  $(MOD_DIR)/lpddr4_dram_model.v \
  $(CURDIR)/g1_sim_top.v
TOPLEVEL = g1_sim_top
COCOTB_TEST_MODULES = test_g1_e2e
EXTRA_ARGS += -I$(RTL_DIR) --timing -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND
export RANDOM_SEED ?= 202601

include $(shell cocotb-config --makefiles)/Makefile.sim
