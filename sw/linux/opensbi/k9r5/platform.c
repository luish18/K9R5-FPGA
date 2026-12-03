/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * K9R5 simulation platform for OpenSBI: Cheshire in the K9R5 Verilator
 * testbench (target/sim/verilator).
 *
 * From the pulp-platform/opensbi fork's platform/fpga/cheshire/platform.c
 * (Copyright (C) 2019 FORTH-ICS/CARV, Panagiotis Peristerakis
 * <perister@ics.forth.gr>), with two changes for simulation:
 * - No VGA: the FPGA platform writes a 640x480 test pattern (300k stores) and
 *   then leaves the VGA controller reading DRAM forever.
 * - The ACLINT timer frequency comes from the device tree's
 *   timebase-frequency (the testbench's RTC is 32.768 kHz) instead of a fixed
 *   1 MHz. The UART's clock and baud rate already came from the device tree.
 */

#include <sbi/riscv_asm.h>
#include <sbi/riscv_encoding.h>
#include <sbi/riscv_io.h>
#include <sbi/sbi_console.h>
#include <sbi/sbi_const.h>
#include <sbi/sbi_hart.h>
#include <sbi/sbi_platform.h>
#include <sbi_utils/fdt/fdt_helper.h>
#include <sbi_utils/fdt/fdt_fixup.h>
#include <sbi_utils/ipi/aclint_mswi.h>
#include <sbi_utils/irqchip/plic.h>
#include <sbi_utils/serial/uart8250.h>
#include <sbi_utils/timer/aclint_mtimer.h>

/* Fallbacks if the device tree does not say otherwise */
#define K9R5_UART_ADDR		      0x03002000
#define K9R5_UART_FREQ		      200000000
#define K9R5_UART_BAUDRATE	      115200
#define K9R5_UART_REG_SHIFT	      2
#define K9R5_UART_REG_WIDTH	      4
#define K9R5_PLIC_ADDR		      0x04000000
#define K9R5_PLIC_NUM_SOURCES	      20
#define K9R5_HART_COUNT		      1
#define K9R5_CLINT_ADDR		      0x02040000
#define K9R5_ACLINT_MTIMER_FREQ	      32768
#define K9R5_ACLINT_MSWI_ADDR	      (K9R5_CLINT_ADDR + 0x0)
#define K9R5_ACLINT_MTIMER_ADDR	      (K9R5_CLINT_ADDR + 0xbff8)
#define K9R5_ACLINT_MTIMECMP_ADDR     (K9R5_CLINT_ADDR + 0x4000)

static struct platform_uart_data uart = {
	K9R5_UART_ADDR,
	K9R5_UART_FREQ,
	K9R5_UART_BAUDRATE,
};

static struct plic_data plic = {
	.addr = K9R5_PLIC_ADDR,
	.num_src = K9R5_PLIC_NUM_SOURCES,
};

static struct aclint_mswi_data mswi = {
	.addr = K9R5_ACLINT_MSWI_ADDR,
	.size = ACLINT_MSWI_SIZE,
	.first_hartid = 0,
	.hart_count = K9R5_HART_COUNT,
};

static struct aclint_mtimer_data mtimer = {
	.mtime_freq = K9R5_ACLINT_MTIMER_FREQ,
	.mtime_addr = K9R5_ACLINT_MTIMER_ADDR,
	.mtime_size = 8,
	.mtimecmp_addr = K9R5_ACLINT_MTIMECMP_ADDR,
	.mtimecmp_size = 16,
	.first_hartid = 0,
	.hart_count = K9R5_HART_COUNT,
	.has_64bit_mmio = FALSE,
};

static int k9r5_early_init(bool cold_boot)
{
	void *fdt;
	struct platform_uart_data uart_data;
	unsigned long timebase;

	if (!cold_boot)
		return 0;
	fdt = fdt_get_address();

	if (!fdt_parse_uart8250(fdt, &uart_data, "ns16550a"))
		uart = uart_data;
	if (!fdt_parse_timebase_frequency(fdt, &timebase) && timebase)
		mtimer.mtime_freq = timebase;

	return 0;
}

static int k9r5_final_init(bool cold_boot)
{
	if (!cold_boot)
		return 0;

	fdt_fixups(fdt_get_address());
	return 0;
}

static int k9r5_console_init(void)
{
	return uart8250_init(uart.addr, uart.freq, uart.baud,
			     K9R5_UART_REG_SHIFT, K9R5_UART_REG_WIDTH);
}

static int k9r5_irqchip_init(bool cold_boot)
{
	u32 hartid = current_hartid();
	int ret;

	if (cold_boot) {
		ret = plic_cold_irqchip_init(&plic);
		if (ret)
			return ret;
	}
	return plic_warm_irqchip_init(&plic, 2 * hartid, 2 * hartid + 1);
}

static int k9r5_ipi_init(bool cold_boot)
{
	int ret;

	if (cold_boot) {
		ret = aclint_mswi_cold_init(&mswi);
		if (ret)
			return ret;
	}
	return aclint_mswi_warm_init();
}

static int k9r5_timer_init(bool cold_boot)
{
	int ret;

	if (cold_boot) {
		ret = aclint_mtimer_cold_init(&mtimer, NULL);
		if (ret)
			return ret;
	}
	return aclint_mtimer_warm_init();
}

const struct sbi_platform_operations platform_ops = {
	.early_init = k9r5_early_init,
	.final_init = k9r5_final_init,
	.console_init = k9r5_console_init,
	.irqchip_init = k9r5_irqchip_init,
	.ipi_init = k9r5_ipi_init,
	.timer_init = k9r5_timer_init,
};

const struct sbi_platform platform = {
	.opensbi_version = OPENSBI_VERSION,
	.platform_version = SBI_PLATFORM_VERSION(0x0, 0x01),
	.name = "K9R5 (Cheshire, simulation)",
	.features = SBI_PLATFORM_DEFAULT_FEATURES,
	.hart_count = K9R5_HART_COUNT,
	.hart_stack_size = SBI_PLATFORM_DEFAULT_HART_STACK_SIZE,
	.platform_ops_addr = (unsigned long)&platform_ops
};
