#!/usr/bin/env bash
# Decode the hart-0 pcs that k9r5-sim prints with +PROGRESS=<n>
# ("[K9R5] cycle <c>: pc=0x... ") into function names, to see where a long
# Linux run spends its time or hangs (CVA6 has no instruction trace under
# Verilator).
#
# Usage: k9r5-pc2sym.sh <k9r5-sim log> <variant dir, e.g. build/linux/min> [addr2line]
# Kernel addresses (0xffff...) are looked up in vmlinux, M-mode addresses
# below the kernel's load address in OpenSBI's fw_payload.elf, everything
# else is reported as user space or unknown.
set -eu

if [ $# -lt 2 ]; then
    echo "Usage: $0 <k9r5-sim log> <variant dir> [addr2line]" >&2
    exit 2
fi
log=$1 dir=$2
a2l=${3:-$(ls "$dir"/../buildroot/host/bin/riscv64-buildroot-linux-gnu-addr2line 2>/dev/null || echo riscv64-unknown-elf-addr2line)}
kernel_base=$((0x82200000))

grep -oE 'cycle [0-9]+: pc=0x[0-9a-f]+' "$log" | sed -E 's/cycle ([0-9]+): pc=(0x[0-9a-f]+)/\1 \2/' |
while read -r cycle pc; do
    if [ "${pc:0:6}" = "0xffff" ]; then
        sym=$("$a2l" -f -s -e "$dir/vmlinux" "$pc" | head -1)
    elif [ $((pc)) -ge $((0x80000000)) ] && [ $((pc)) -lt $kernel_base ]; then
        sym="opensbi:$("$a2l" -f -s -e "$dir/fw_payload.elf" "$pc" | head -1)"
    elif [ $((pc)) -lt $((0x80000000)) ] && [ $((pc)) -ge $((0x10000)) ]; then
        sym="(user or boot ROM)"
    else
        sym="(unknown)"
    fi
    printf '%12s %s %s\n' "$cycle" "$pc" "$sym"
done
