#
# SPDX-License-Identifier: BSD-2-Clause
#
# K9R5 simulation platform for OpenSBI (PLATFORM_DIR), from the
# pulp-platform/opensbi fork's platform/fpga/cheshire (Copyright (C) 2019
# FORTH-ICS/CARV). Built by `make k9r5-linux` as fw_payload with the Linux
# Image as payload and sw/linux/k9r5-sim.dts embedded (FW_FDT_PATH).
#

PLATFORM_RISCV_XLEN = 64

FW_TEXT_START=0x80000000
FW_JUMP=n

# Firmware with payload. Cheshire's defaults put the kernel at 0x8020_0000 and
# the device tree at 0x8080_0000. Here the kernel (with its built-in
# initramfs) goes above the Spatz cluster's DRAM window (0x8100_0000, 16 MiB)
# and the device tree near the top of the simulated 128 MiB, where neither
# overlaps the kernel. The kernel must be 2 MiB aligned.
FW_PAYLOAD=y
FW_PAYLOAD_OFFSET=0x2200000
FW_PAYLOAD_FDT_ADDR=0x87E00000
FW_PAYLOAD_ALIGN=0x1000
