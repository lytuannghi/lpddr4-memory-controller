TOPLEVEL_LANG = verilog
SIM ?= verilator
VERILOG_SOURCES = $(CURDIR)/tiny_pipe.v
TOPLEVEL = tiny_pipe
COCOTB_TEST_MODULES = test_tiny_pipe
EXTRA_ARGS += --timing -Wall
export RANDOM_SEED ?= 12345

include $(shell cocotb-config --makefiles)/Makefile.sim
