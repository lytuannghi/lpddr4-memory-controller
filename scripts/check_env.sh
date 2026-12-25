#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/oss-cad-suite/bin:$HOME/eda_venv/bin:$PATH"

echo "=== TIMESTAMP_UTC ==="
date -u +"%Y-%m-%dT%H:%M:%SZ"

echo "=== OS_HARDWARE ==="
lsb_release -ds 2>/dev/null || cat /etc/os-release | grep PRETTY_NAME
uname -r
nproc
free -h | grep Mem
df -h / | tail -n 1

echo "=== OSS_CAD_SUITE ==="
for t in verilator yosys sby eqy z3 boolector bitwuzla; do
  if command -v "$t" >/dev/null 2>&1; then
    echo -n "$t: "
    ("$t" --version 2>&1 || "$t" -V 2>&1 || true) | sed -n '1p'
  else
    echo "$t: NOT_FOUND"
  fi
done
echo -n "iverilog: "
("$HOME/oss-cad-suite/bin/iverilog" -V 2>&1 || true) | sed -n '1p'

echo "=== IVERILOG_SDF_FLAGS ==="
("$HOME/oss-cad-suite/bin/iverilog" -h 2>&1 || true) | grep -iE 'specify|interconnect|gspecify' || echo "No specify/interconnect flags listed in -h"
TEST_V=$(mktemp /tmp/ivl_flag_test_XXXX.v)
cat > "$TEST_V" <<'EOF'
`timescale 1ns/1ps
module t(input a, output b); assign b = a; endmodule
EOF
for fl in "-gspecify" "-ginterconnect" "-gno-specify"; do
  if "$HOME/oss-cad-suite/bin/iverilog" "$fl" -o /tmp/ivl_flag_test.vvp "$TEST_V" >/tmp/ivl_flag_err.txt 2>&1; then
    echo "FLAG $fl: SUPPORTED"
  else
    echo "FLAG $fl: UNSUPPORTED ($(tr '\n' ' ' < /tmp/ivl_flag_err.txt))"
  fi
done
rm -f "$TEST_V" /tmp/ivl_flag_test.vvp /tmp/ivl_flag_err.txt

echo "=== PYTHON_VENV ==="
"$HOME/eda_venv/bin/python" --version
"$HOME/eda_venv/bin/python" -c "
for m in ['cocotb', 'pytest', 'openlane', 'volare']:
    try:
        mod = __import__(m)
        print(f'{m}: {getattr(mod, \"__version__\", \"unknown\")}')
    except Exception as e:
        print(f'{m}: ERROR {e}')
"

echo "=== DOCKER_AND_OPENLANE2 ==="
docker --version
docker image inspect ghcr.io/efabless/openlane2:2.3.10 --format 'image={{.RepoTags}} digest={{.RepoDigests}}'
docker run --rm ghcr.io/efabless/openlane2:2.3.10 bash -c '
  echo "openlane: $(openlane --version 2>&1 || true)"
  echo "openroad: $(openroad -version 2>&1 || true)"
  echo "sta: $(sta -version 2>&1 || true)"
  echo "yosys_ol2: $(yosys -V 2>&1 || true)"
  echo "magic: $(magic --version 2>&1 || true)"
  echo "klayout: $(klayout -v 2>&1 || true)"
  echo "netgen: $(netgen -batch quit 2>&1 || true)"
' | grep -E '^(openlane|openroad|sta|yosys_ol2|magic|klayout|netgen|Netgen):' || true

echo "=== SKY130A_PDK ==="
echo "volare_open_pdks_rev: $(cat "$HOME/eda_venv/lib/python3.10/site-packages/openlane/open_pdks_rev" | tr -d '[:space:]')"
echo "sky130A_target: $(readlink -f "$HOME/.volare/sky130A")"
echo "--- LIBERTY_CORNERS ---"
ls "$HOME/.volare/sky130A/libs.ref/sky130_fd_sc_hd/lib/"
echo "--- VERILOG_FILES ---"
ls "$HOME/.volare/sky130A/libs.ref/sky130_fd_sc_hd/verilog/"

echo "=== HOST_MAGIC_NETGEN ==="
echo -n "host_magic: "; (magic --version 2>&1 || true) | sed -n '1p'
echo -n "host_netgen: "; (netgen -batch quit 2>&1 || true) | grep -i netgen | sed -n '1p'
echo "=== CHECK_ENV_COMPLETE ==="
