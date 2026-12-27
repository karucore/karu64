#	Makefile
#	Markku-Juhani O. Saarinen <mjos@iki.fi>.  See LICENSE.

BUILD	=	_build
VFLAGS	=	-Irtl

#	The bare-metal toolchain, by absolute path when $(RISCV) has one. A lookup
#	on PATH can find another compiler under the same name: on the build host
#	a login shell finds ~/.local/bin/riscv64-unknown-elf-gcc first, a link to
#	the Linux-target GCC, which writes unwind tables by default. The image
#	f3493b17 (2026-11-19) got its fu-boot and U-Boot from it, with an
#	.eh_frame section each. `make toolchain-check` prints what is used and
#	fails if the compiler does not target what its name says; packing a boot
#	ROM runs it. A Linux-target toolchain chosen by name (XCHAIN=
#	riscv64-linux-gnu-) still works and is recorded as such.
XCHAIN	?=	$(if $(wildcard $(RISCV)/bin/riscv64-unknown-elf-gcc),$(RISCV)/bin/,)riscv64-unknown-elf-
KARUDEB	?=	../karudeb

#	default: build the freestanding hello firmware and run it on spike.
all:	spike

#	==========================================================
#	Spike / HTIF hello firmware (rv64ic, freestanding,
#	no libc/libgcc/crt).
#	==========================================================

HTIF_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/main.c
HTIF_CFLAGS	=	-O2 -Wall -g \
					-mabi=lp64 -march=rv64ic_zicsr -mcmodel=medany \
					-ffreestanding -fno-builtin -nostdlib -static \
					-Itest/fw

HELLO_ELF	=	$(BUILD)/hello.elf
HELLO_BIN	=	$(BUILD)/hello.bin
HELLO_HEX	=	$(BUILD)/hello.hex
HELLO_UART_ELF	=	$(BUILD)/hello_uart.elf
HELLO_UART_BIN	=	$(BUILD)/hello_uart.bin
HELLO_UART_HEX	=	$(BUILD)/hello_uart.hex

.PHONY: hello.elf hello.bin hello.hex hello_uart.elf hello_uart.bin hello_uart.hex
hello.elf:	$(HELLO_ELF)
hello.bin:	$(HELLO_BIN)
hello.hex:	$(HELLO_HEX)
hello_uart.elf:	$(HELLO_UART_ELF)
hello_uart.bin:	$(HELLO_UART_BIN)
hello_uart.hex:	$(HELLO_UART_HEX)

$(HELLO_ELF):	$(HTIF_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -T flow/spike.ld -o $@ $(HTIF_SRCS)
	$(XCHAIN)size $@

spike:	$(HELLO_ELF)
	spike $(HELLO_ELF)

$(HELLO_BIN):	$(HELLO_ELF)
	$(XCHAIN)objcopy -O binary $< $@

$(HELLO_HEX):	$(HELLO_BIN)
	hexdump -v -e '1/8 "%016x\n"' $< > $@

#	NS16550-console hello (test/fw/ns16550.c instead of HTIF console). The same
#	binary prints on spike's builtin ns16550 and on the VCU118 FPGA target.
HELLO_UART_SRCS	=	test/fw/htif_start.S test/fw/ns16550.c test/fw/main.c

$(HELLO_UART_ELF):	$(HELLO_UART_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -T flow/spike.ld -o $@ $(HELLO_UART_SRCS)
	$(XCHAIN)size $@

$(HELLO_UART_BIN):	$(HELLO_UART_ELF)
	$(XCHAIN)objcopy -O binary $< $@

$(HELLO_UART_HEX):	$(HELLO_UART_BIN)
	hexdump -v -e '1/8 "%016x\n"' $< > $@

spike-uart:	$(HELLO_UART_ELF)
	spike $(HELLO_UART_ELF)

DDR_MEMTEST_SRCS =	test/fw/htif_start.S test/fw/ns16550.c test/fw/ddr_memtest.c

$(BUILD)/ddr_memtest.elf:	$(DDR_MEMTEST_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -T flow/spike.ld -o $@ $(DDR_MEMTEST_SRCS)
	$(XCHAIN)size $@

$(BUILD)/ddr_memtest.bin:	$(BUILD)/ddr_memtest.elf
	$(XCHAIN)objcopy -O binary $< $@

ddr-memtest-bin:	$(BUILD)/ddr_memtest.bin

VCU118_FUBOOT_SRCS = flow/boot/vcu118_crt0.S flow/boot/vcu118_fuboot.c flow/boot/fugzip.c
VCU118_FUBOOT_CFLAGS = -O2 -Wall -g \
					-mabi=lp64 -march=rv64imac_zicsr_zifencei -mcmodel=medany \
					-ffreestanding -fno-builtin -nostdlib -static \
					-DFUBOOT_VER='"vcu118-0.1"' \
					-Iflow/boot -Wl,-Bstatic,-T,flow/boot/vcu118_fuboot.ld,--no-relax
VCU118_FUBOOT_HEX = $(BUILD)/vcu118_fuboot.hex

$(BUILD)/vcu118_fuboot.elf:	$(VCU118_FUBOOT_SRCS) flow/boot/fugzip.h flow/boot/vcu118_fuboot.ld | $(BUILD)
	$(XCHAIN)gcc $(VCU118_FUBOOT_CFLAGS) -o $@ $(VCU118_FUBOOT_SRCS)
	$(XCHAIN)size $@

$(BUILD)/vcu118_fuboot.bin:	$(BUILD)/vcu118_fuboot.elf
	$(XCHAIN)objcopy -O binary $< $@

.PHONY: vcu118_fuboot.hex
vcu118_fuboot.hex:	$(VCU118_FUBOOT_HEX)

$(VCU118_FUBOOT_HEX):	$(BUILD)/vcu118_fuboot.bin | $(BUILD)
	hexdump -v -e '1/8 "%016x\n"' $< > $@

vcu118-fuboot-hex:	$(VCU118_FUBOOT_HEX)

#	---- U-Boot-in-ROM: a self-contained 2 MiB boot ROM image ----
#	[ fu-boot | OpenSBI | U-Boot | control-DTB ] baked into the bitstream. fu-boot
#	(built -DFUBOOT_AUTOBOOT) copies each image to DDR and jumps into OpenSBI, which
#	chains to U-Boot, whose baked bootcmd TFTP-netboots Linux -- no JTAG/host stage.
#	Override the blob sources if they live elsewhere. One shared OpenSBI fw_jump
#	(M-mode, ISA-agnostic) serves EVERY ROM profile -- the scalar rv64imac here and the
#	GC/vec ROMs below -- so it has a single source path; build it in karudeb with
#	`make karu-opensbi`. Only the control DTB differs per profile.
KARUDEB_OPENSBI ?= $(KARUDEB)/build/karu64/opensbi/fw_jump.bin
FUBOOT_OPENSBI ?= $(KARUDEB_OPENSBI)
FUBOOT_UBOOT   ?= ../u-boot/u-boot.bin
FUBOOT_ROM_DTB ?= $(KARUDEB)/build/karu64/karu64-rv64imac-ddr.dtb
#	ROM offsets (source of truth -- mirrored into flow/boot/fuboot_blobs.h AND the assembler)
#	The ROM is 2 MiB (rtl/karu_bootmap.vh). Layout, as ROM offsets (core address
#	= offset + 0x1000):
#	  0x000000..0x00efff   fu-boot (60 KiB)
#	  0x00f000..0x022fff   empty: core 0x1_0000..0x2_3fff is the debug
#	                       authentication island, decoded in front of the ROM
#	  0x030000..0x11efff   OpenSBI (956 KiB; v1.9 is 271 KiB)
#	  0x11f000..0x11ffff   empty: core 0x12_0000 is the Debug Module's
#	                       private page
#	  0x120000..0x1fbfff   U-Boot (880 KiB; v2026.10 is 783 KiB)
#	  0x1fc000..0x1fffff   control DTB (16 KiB)
#	build_fuboot_rom.sh checks every region, the empty ones included.
FUBOOT_ROM_BYTES   = 0x200000
FUBOOT_OPENSBI_OFF = 0x30000
FUBOOT_UBOOT_OFF   = 0x120000
FUBOOT_DTB_OFF     = 0x1FC000

#	FORCE-regenerated every build. The prerequisites are the blob FILES, but a caller
#	(e.g. vcu118-ddr-sgmii-rom-vec) repoints FUBOOT_* to a different image; if those
#	files are OLDER than a stale header, plain timestamp logic SKIPS regeneration and
#	fu-boot is compiled with the WRONG sizes -- it then copies FUBOOT_DTB_SIZE bytes of
#	a differently-sized baked DTB and TRUNCATES the device tree (silent boot failure).
#	Regenerating unconditionally keeps the compiled-in sizes in lockstep with the blobs
#	build_fuboot_rom.sh actually bakes into the ROM (the two MUST agree exactly).
flow/boot/fuboot_blobs.h:	$(FUBOOT_OPENSBI) $(FUBOOT_UBOOT) $(FUBOOT_ROM_DTB) FORCE
	@printf '// generated by `make` -- boot ROM blob offsets + sizes (do not edit)\n' > $@
	@printf '#define FUBOOT_OPENSBI_OFF  %sUL\n' $(FUBOOT_OPENSBI_OFF) >> $@
	@printf '#define FUBOOT_OPENSBI_SIZE %sUL\n' $$(stat -c%s $(FUBOOT_OPENSBI)) >> $@
	@printf '#define FUBOOT_UBOOT_OFF    %sUL\n' $(FUBOOT_UBOOT_OFF) >> $@
	@printf '#define FUBOOT_UBOOT_SIZE   %sUL\n' $$(stat -c%s $(FUBOOT_UBOOT)) >> $@
	@printf '#define FUBOOT_DTB_OFF      %sUL\n' $(FUBOOT_DTB_OFF) >> $@
	@printf '#define FUBOOT_DTB_SIZE     %sUL\n' $$(stat -c%s $(FUBOOT_ROM_DTB)) >> $@
	@cat $@

.PHONY: FORCE
FORCE:

$(BUILD)/vcu118_fuboot_rom.elf:	$(VCU118_FUBOOT_SRCS) flow/boot/fugzip.h flow/boot/vcu118_fuboot.ld flow/boot/fuboot_blobs.h | $(BUILD)
	$(XCHAIN)gcc $(VCU118_FUBOOT_CFLAGS) -DFUBOOT_AUTOBOOT -o $@ $(VCU118_FUBOOT_SRCS)
	$(XCHAIN)size $@

$(BUILD)/vcu118_fuboot_rom.bin:	$(BUILD)/vcu118_fuboot_rom.elf
	$(XCHAIN)objcopy -O binary $< $@

#	What compiles the firmware: the path, what `gcc -dumpmachine` says it
#	targets, and its version. The target must be the one in the compiler's
#	name (see XCHAIN): a link named riscv64-unknown-elf-gcc that runs a
#	Linux-target compiler is refused, a compiler named for Linux is noted.
.PHONY: toolchain-check
toolchain-check:
	@p=$$(command -v $(XCHAIN)gcc) || { echo "ERROR: no compiler $(XCHAIN)gcc"; exit 1; }; \
	m=$$($(XCHAIN)gcc -dumpmachine); v=$$($(XCHAIN)gcc --version | head -1); \
	want=$$(basename "$(XCHAIN)gcc" -gcc); \
	echo "toolchain: $$p targets $$m; $$v"; \
	if [ "$$m" != "$$want" ]; then \
		echo "ERROR: $$p is named for $$want but targets $$m."; \
		echo "       Set RISCV to the prefix that has bin/riscv64-unknown-elf-gcc, or XCHAIN to the prefix of the compiler meant."; \
		exit 1; \
	fi; \
	if [ "$$m" != riscv64-unknown-elf ]; then \
		echo "NOTE: not a bare-metal compiler: it writes unwind tables by default, so the firmware carries an .eh_frame section"; \
	fi

#	Assemble the ROM image into _build/vcu118_fuboot.hex. Vivado is launched
#	from _build, so karu_boot_mem reads this file relative to Vivado's cwd.
#	$(VCU118_FUBOOT_TOOLCHAIN) records the compilers of fu-boot (this make)
#	and of U-Boot (flow/build_uboot.sh leaves karu-toolchain.txt beside its
#	binary); the ROM manifest of the programming bundle repeats it.
VCU118_FUBOOT_TOOLCHAIN = $(BUILD)/vcu118_fuboot_toolchain.txt
vcu118-fuboot-rom-hex:	toolchain-check $(BUILD)/vcu118_fuboot_rom.bin flow/boot/fuboot_blobs.h flow/build_fuboot_rom.sh
	flow/build_fuboot_rom.sh $(BUILD)/vcu118_fuboot_rom.bin \
		$(FUBOOT_OPENSBI) $(FUBOOT_OPENSBI_OFF) \
		$(FUBOOT_UBOOT)   $(FUBOOT_UBOOT_OFF) \
		$(FUBOOT_ROM_DTB) $(FUBOOT_DTB_OFF) \
		$(VCU118_FUBOOT_HEX) $(FUBOOT_ROM_BYTES)
	@{ echo "fu-boot: $$(command -v $(XCHAIN)gcc) targets $$($(XCHAIN)gcc -dumpmachine); $$($(XCHAIN)gcc --version | head -1)"; \
	   if [ -r "$(dir $(FUBOOT_UBOOT))karu-toolchain.txt" ] && [ ! "$(FUBOOT_UBOOT)" -nt "$(dir $(FUBOOT_UBOOT))karu-toolchain.txt" ]; then \
	     echo "U-Boot:  $$(cat "$(dir $(FUBOOT_UBOOT))karu-toolchain.txt")"; \
	   else echo "U-Boot:  no compiler record as new as $(FUBOOT_UBOOT)"; fi; } > $(VCU118_FUBOOT_TOOLCHAIN)
	@cat $(VCU118_FUBOOT_TOOLCHAIN)

#	==========================================================
#	karu64 (the core) -- iverilog HTIF simulation
#	==========================================================

HTIF_SRC =	rtl/htif_tb.v rtl/karu_clint.v \
			rtl/karu_ram_prim.v \
			rtl/karu64.v rtl/karu_ifu.v rtl/karu_icache.v rtl/karu_dec.v rtl/karu_rvc64.v \
			rtl/karu_sv39.v \
			rtl/karu_alu.v rtl/karu_bitmanip.v rtl/karu_lsu.v rtl/karu_mem.v rtl/karu_csr.v rtl/karu_regfile.v rtl/karu_trigger.v \
			rtl/karu_m.v \
			rtl/karu_fregfile.v rtl/karu_vrf_bram.v rtl/karu_vrf_bram_wr.v rtl/karu_vlsu_buf.v rtl/karu_vlsu.v rtl/karu_varith.v rtl/karu_vlane.v rtl/karu_vest7.v \
			rtl/zvk/keccak.v rtl/zvk/keccak_round.v \
			rtl/karu_fpu.v rtl/karu_fmul.v rtl/karu_fadd.v \
			rtl/karu_fdiv.v rtl/karu_fsqrt.v rtl/karu_fcvt.v rtl/karu_fmisc.v \
			rtl/karu_ffma.v \
			rtl/karu_fmul_d.v rtl/karu_fadd_d.v rtl/karu_fdiv_d.v \
			rtl/karu_fsqrt_d.v rtl/karu_fcvt_d.v rtl/karu_fcvt_hs.v rtl/karu_fzfa.v rtl/karu_ffma_d.v \
			rtl/karu_assert.sv rtl/karu_vrf_assert.sv
HTIF_IVL_FLAGS ?=	-g2012 $(VFLAGS) -DKARU_NO_V

ZVK_FLAGS ?= -DKARU_ZVK
ZVK_RTL =	rtl/zvk/sboxes.v \
			rtl/zvk/aes_encdec.v rtl/zvk/aes_key_expansion.v \
			rtl/zvk/sha2_compression.v rtl/zvk/sha2_msg_schedule.v rtl/zvk/karu_sha2_iter.v \
			rtl/zvk/sm4_encdec.v rtl/zvk/sm4_key_expansion.v rtl/zvk/karu_sm4_iter.v \
			rtl/zvk/sm3_compression.v rtl/zvk/sm3_msg_expansion.v rtl/zvk/karu_sm3_iter.v \
			rtl/zvk/karu_ghash.v rtl/zvk/karu_vcrypto.v
ZVK_TB_FLAGS =	--binary --timing $(VFLAGS) \
			-Wno-TIMESCALEMOD -Wno-UNOPTFLAT -Wno-WIDTH -Wno-UNUSEDSIGNAL \
			-Wno-DECLFILENAME -Wno-UNUSEDPARAM -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND

$(BUILD)/htif_tb.vvp:	$(HTIF_SRC) | $(BUILD)
	iverilog $(HTIF_IVL_FLAGS) -DSIM_TB -DCORE_COMMIT_LOG -s clk_gen -o $@ $(HTIF_SRC)

htif-sim:	$(BUILD)/htif_tb.vvp $(HELLO_HEX)
	vvp -N $(BUILD)/htif_tb.vvp +hex=$(HELLO_HEX) +commit_log=$(BUILD)/karu.log

#	==========================================================
#	karu64 -- verilator build (~30x faster than iverilog)
#	==========================================================

VERI_DIR	=	$(BUILD)/Vhtif
VERI_BIN	=	$(VERI_DIR)/Vhtif_tb

veri:	$(VERI_BIN) $(HELLO_HEX)
	$(VERI_BIN) +hex=$(HELLO_HEX) +tohost=1000 +commit_log=$(BUILD)/karu.log

$(VERI_BIN): $(VERI_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_DIR) -f Vhtif_tb.mk

$(VERI_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DCORE_COMMIT_LOG \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp

#	==========================================================
#	riscv-tests harness
#	==========================================================

#	NOTE: the riscv-tests targets build the VERILATOR sim (the runner
#	auto-picks it). Iverilog does not elaborate the full-vector core, so
#	htif-sim builds the scalar NO_V core via HTIF_IVL_FLAGS.
test:	$(VERI_BIN)
	flow/run_all_tests.sh

test-one:	$(VERI_BIN)
	@test -n "$(T)" || { echo "usage: make test-one T=<test-name>"; exit 2; }
	flow/run_test.sh $(T)

test-diff:	$(BUILD)/htif_tb.vvp
	@test -n "$(T)" || { echo "usage: make test-diff T=<test-name>"; exit 2; }
	flow/diff_test.sh $(T)

#	==========================================================
#	Berkeley TestFloat-3e harness
#	==========================================================
#	TestFloat/SoftFloat sources live in test/{TestFloat-3e,SoftFloat-3e}
#	but their build/ subdirs are not writable for us. We copy the
#	platform-specific Makefile + platform.h into _build/ and build there.
#
#	The "fp-test" target runs one TestFloat operation through karu64:
#	  testfloat_gen <type> | sim (test/fw/fp_subj.c) | testfloat_ver <op>
#
#	The sim uses a separate, larger-RAM testbench (4 MiB) so a full
#	level-1 vector batch (46464 vectors) fits in one shot.

TF_SRC		=	test/TestFloat-3e/source
SF_SRC		=	test/SoftFloat-3e/source
TF_DIR		=	$(BUILD)/TestFloat-3e
SF_DIR		=	$(BUILD)/SoftFloat-3e
TF_GEN		=	$(TF_DIR)/testfloat_gen
TF_VER		=	$(TF_DIR)/testfloat_ver

$(SF_DIR)/softfloat.a:	| $(BUILD)
	mkdir -p $(SF_DIR)
	cp test/SoftFloat-3e/build/Linux-x86_64-GCC/Makefile   $(SF_DIR)/
	cp test/SoftFloat-3e/build/Linux-x86_64-GCC/platform.h $(SF_DIR)/
	$(MAKE) -C $(SF_DIR) -j SOURCE_DIR=$(CURDIR)/$(SF_SRC)

$(TF_GEN):	$(SF_DIR)/softfloat.a
	mkdir -p $(TF_DIR)
	cp test/TestFloat-3e/build/Linux-x86_64-GCC/Makefile   $(TF_DIR)/
	cp test/TestFloat-3e/build/Linux-x86_64-GCC/platform.h $(TF_DIR)/
	$(MAKE) -C $(TF_DIR) -j \
		SOURCE_DIR=$(CURDIR)/$(TF_SRC) \
		SOFTFLOAT_LIB=$(CURDIR)/$(SF_DIR)/softfloat.a \
		SOFTFLOAT_INCLUDE_DIR=$(CURDIR)/$(SF_SRC)/include

testfloat-build:	$(TF_GEN)

#	------------------------------------------------------------------
#	FP microbench: measures cycles/op via rdcycle.
#	------------------------------------------------------------------
FP_CYC_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/fp_cycles.c

$(BUILD)/fp_cycles.elf:	$(FP_CYC_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc -O2 -Wall -g -mabi=lp64d -march=rv64imfdc -mcmodel=medany \
		-ffreestanding -fno-builtin -nostdlib -static -Itest/fw \
		-T flow/fp_subj.ld -o $@ $(FP_CYC_SRCS)
	$(XCHAIN)size $@

$(BUILD)/fp_cycles.hex:	$(BUILD)/fp_cycles.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/fp_cycles.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/fp_cycles.bin > $@

fp-cycles:	$(BUILD)/htif_tb.vvp $(BUILD)/fp_cycles.hex
	vvp -N $(BUILD)/htif_tb.vvp \
		+hex=$(BUILD)/fp_cycles.hex +tohost=8000 +max_cycles=2000000 \
		+commit_log=$(BUILD)/fp_cycles.karu.log

#	The fp-test firmware: same toolchain options as hello but built with
#	rv64imfc so the FP insns are accepted.
FP_SUBJ_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/fp_subj.c
FP_SUBJ_CFLAGS	=	-O2 -Wall -g \
					-mabi=lp64d -march=rv64imfdc -mcmodel=medany \
					-ffreestanding -fno-builtin -nostdlib -static \
					-Itest/fw

#	Per-rounding-mode firmware variants: rne/rtz/rdn/rup/rmm/dyn.
#	rne is the regression default; the others are built for fp-test-all
#	and the DYN sanity test.
FP_SUBJ_RMS	=	rne rtz rdn rup rmm dyn
FP_SUBJ_ELFS	=	$(FP_SUBJ_RMS:%=$(BUILD)/fp_subj_%.elf)
FP_SUBJ_HEXES	=	$(FP_SUBJ_RMS:%=$(BUILD)/fp_subj_%.hex)

#	Per-target define: dyn variant needs the additional KARU_DYN flag
#	so the firmware writes the frm CSR at startup.
$(BUILD)/fp_subj_dyn.elf: FP_EXTRA_CFLAGS = -DKARU_DYN
$(BUILD)/fp_subj_%.elf: FP_EXTRA_CFLAGS ?=
$(BUILD)/fp_subj_%.elf: $(FP_SUBJ_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(FP_SUBJ_CFLAGS) -DKARU_RM_TOK=$* $(FP_EXTRA_CFLAGS) \
		-T flow/fp_subj.ld -o $@ $(FP_SUBJ_SRCS)
	$(XCHAIN)size $@

$(BUILD)/fp_subj_%.hex: $(BUILD)/fp_subj_%.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/fp_subj_$*.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/fp_subj_$*.bin > $@

#	Default firmware ('fp_subj.elf' without an rm suffix) is the rne
#	variant. flow/run_fp_test.sh resolves the right hex from $RM.
$(BUILD)/fp_subj.elf:	$(BUILD)/fp_subj_rne.elf
	cp $< $@
$(BUILD)/fp_subj.hex:	$(BUILD)/fp_subj_rne.hex
	cp $< $@

#	4 MiB-RAM verilator testbench for the fp-test harness. iverilog's
#	reg-array compile time scales poorly, but verilator handles a
#	multi-megabyte ram[] as a plain C array.
VERI_FP_DIR	=	$(BUILD)/Vhtif_fp
VERI_FP_BIN	=	$(VERI_FP_DIR)/Vhtif_tb

$(VERI_FP_BIN): $(VERI_FP_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_FP_DIR) -f Vhtif_tb.mk

$(VERI_FP_DIR)/Vhtif_tb.mk: $(HTIF_SRC) $(ZVK_RTL) $(wildcard rtl/*.vh) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_FP_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-VARHIDDEN \
		$(HTIF_SRC) $(ZVK_RTL) flow/sim_tb.cpp

#	---- I-cache build (same as the FP sim + KARU_ICACHE) + latency A/B demo ----
#	The I-cache hides imem latency (FPGA/DDR); on the htif_tb 1-cycle RAM it is a
#	small loss, so simulator builds keep it opt-in (KARU_ICACHE). DDR Vivado
#	builds enable it by default in flow/fpga/xcvu9p-ddr-synth.tcl.
#	coremark-icache-demo runs CoreMark on both sims across a sweep of +imem_lat
#	to show where it pays off.
VERI_IC_DIR	=	$(BUILD)/Vhtif_ic
VERI_IC_BIN	=	$(VERI_IC_DIR)/Vhtif_tb
$(VERI_IC_BIN): $(VERI_IC_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_IC_DIR) -f Vhtif_tb.mk
$(VERI_IC_DIR)/Vhtif_tb.mk: $(HTIF_SRC) $(wildcard rtl/*.vh) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_IC_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 -DKARU_ICACHE \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp
.PHONY: veri-icache coremark-icache-demo
veri-icache:	$(VERI_IC_BIN)
coremark-icache-demo:	$(VERI_FP_BIN) $(VERI_IC_BIN) $(COREMARK_HEX)
	@echo "CoreMark timed-region cycles (CRC must stay 0xe714); imem_lat = first-access read latency"
	@printf "%-9s %-14s %-14s %s\n" "imem_lat" "no-cache" "I-cache" "speedup"
	@for lat in 0 10 20 40; do \
		nc=$$($(VERI_FP_BIN) +hex=$(COREMARK_HEX) +tohost=40000 +max_cycles=400000000 +imem_lat=$$lat 2>&1 | grep -oE 'rdcycle_delta : [0-9]+' | grep -oE '[0-9]+'); \
		ic=$$($(VERI_IC_BIN) +hex=$(COREMARK_HEX) +tohost=40000 +max_cycles=400000000 +imem_lat=$$lat 2>&1 | grep -oE 'rdcycle_delta : [0-9]+' | grep -oE '[0-9]+'); \
		printf "%-9s %-14s %-14s %s\n" "$$lat" "$$nc" "$$ic" "$$(awk "BEGIN{printf \"%.2fx\",$$nc/$$ic}")"; \
	done

#	---- 2-stage lane pipeline build (KARU_V_LANE_PIPE) + directed validation ----
#	KARU_V_LANE_PIPE splits the karu_vlane vsew->res_chunk cone into two stages
#	(registered SEW-decoded operands), the lever that closes 75 MHz on the DDR
#	vector bitstream (doc/fpga.md Run 10). It is opt-in and the
#	default build is byte-identical, so it gets its own verilator binary (mirrors
#	the Vhtif_ic precedent) rather than a VFLAGS override. `vpipe-test` runs the
#	directed suites that exercise the is_grp lane writeback path (the one the warm
#	cycle gates) on it; INV19b in karu_assert checks the warm-cycle handshake.
#	The full DDR datapath additionally sets KARU_V_MUL_CYCLES=16 KARU_V_DIV_CYCLES=64.
VERI_VP_DIR	=	$(BUILD)/Vhtif_vpipe
VERI_VP_BIN	=	$(VERI_VP_DIR)/Vhtif_tb
$(VERI_VP_BIN): $(VERI_VP_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_VP_DIR) -f Vhtif_tb.mk
$(VERI_VP_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_VP_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 -DKARU_V_LANE_PIPE \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp
.PHONY: veri-vpipe vpipe-test
veri-vpipe:	$(VERI_VP_BIN)
vpipe-test:	$(VERI_VP_BIN) $(BUILD)/vint_subj.hex $(BUILD)/vfp_subj.hex \
		$(BUILD)/vidx_subj.hex $(BUILD)/vperm_subj.hex $(BUILD)/vsvlenb_subj.hex \
		$(BUILD)/zvbb_subj.hex
	@echo "== KARU_V_LANE_PIPE directed suites (is_grp lane path; INV19b active) =="
	@for s in vint vfp vidx vperm vsvlenb zvbb; do \
		echo "-- $$s --"; \
		$(VERI_VP_BIN) +hex=$(BUILD)/$${s}_subj.hex +tohost=8000 +max_cycles=4000000 || exit 1; \
	done

#	---- cold-funnel writeback stage build (KARU_V_CWB_STAGE) + directed validation ----
#	KARU_V_CWB_STAGE decouples the COLD whole-register assembly (ext_res/wide_res/
#	narrow_merge/red_wdata/perm_res) into a dedicated cwb_asm register + a one-cycle
#	S_CSTAGE hop, breaking the route-bound vsew_q->cwb_buf cone (the full-vector DDR
#	bit's sole core limiter, -2.195 ns @75 MHz). Opt-in, default byte-identical, so
#	it gets its own binary (the Vhtif_vpipe precedent). `vcwb-test` runs the directed
#	suites that exercise the cold funnel: vint (ext/widen/narrow/reduce), vperm
#	(gather/slide), plus vfp/vidx for regression. The full DDR datapath pairs this
#	with KARU_V_LANE_PIPE + KARU_V_MUL_CYCLES=16 KARU_V_DIV_CYCLES=64.
VERI_CWB_DIR	=	$(BUILD)/Vhtif_vcwb
VERI_CWB_BIN	=	$(VERI_CWB_DIR)/Vhtif_tb
$(VERI_CWB_BIN): $(VERI_CWB_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_CWB_DIR) -f Vhtif_tb.mk
$(VERI_CWB_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_CWB_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 -DKARU_V_CWB_STAGE \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp
.PHONY: veri-vcwb vcwb-test
veri-vcwb:	$(VERI_CWB_BIN)
vcwb-test:	$(VERI_CWB_BIN) $(BUILD)/vint_subj.hex $(BUILD)/vfp_subj.hex \
		$(BUILD)/vidx_subj.hex $(BUILD)/vperm_subj.hex $(BUILD)/zvbb_subj.hex
	@echo "== KARU_V_CWB_STAGE directed suites (cold whole-register writeback funnel) =="
	@for s in vint vperm vfp vidx zvbb; do \
		echo "-- $$s --"; \
		$(VERI_CWB_BIN) +hex=$(BUILD)/$${s}_subj.hex +tohost=8000 +max_cycles=4000000 || exit 1; \
	done

#	---- VPERM RAM-backed buffers (now always-on) + directed validation ----
#	The VPERM pram/iram buffers are isolated behind async RAM leaves (~4096
#	fewer flops + no GBUF barrel shifters) and serialize the window to 1
#	elem/cycle -- an area/congestion-relief baked into the full-vector bit.
#	Own binary (Vhtif_vcwb precedent), built with the bit's structural vector
#	knobs (CWB_STAGE + LANE_PIPE) so the validated config matches the synth.
#	`vpermram-test` exercises the VPERM engine.
VERI_PRAM_DIR	=	$(BUILD)/Vhtif_vpermram
VERI_PRAM_BIN	=	$(VERI_PRAM_DIR)/Vhtif_tb
$(VERI_PRAM_BIN): $(VERI_PRAM_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_PRAM_DIR) -f Vhtif_tb.mk
$(VERI_PRAM_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_PRAM_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 \
		-DKARU_V_CWB_STAGE -DKARU_V_LANE_PIPE \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp
.PHONY: veri-vpermram vpermram-test
veri-vpermram:	$(VERI_PRAM_BIN)
vpermram-test:	$(VERI_PRAM_BIN) $(BUILD)/vint_subj.hex $(BUILD)/vidx_subj.hex $(BUILD)/vperm_subj.hex $(BUILD)/zvbb_subj.hex
	@echo "== FPGA structural vector suites (RAM-backed VPERM, CWB_STAGE + LANE_PIPE) =="
	@for s in vperm vidx vint zvbb; do \
		echo "-- $$s --"; \
		$(VERI_PRAM_BIN) +hex=$(BUILD)/$${s}_subj.hex +tohost=8000 +max_cycles=4000000 || exit 1; \
	done

fp-test:	$(VERI_FP_BIN) $(FP_SUBJ_HEXES) $(TF_GEN)
	@test -n "$(OP)" || { echo "usage: make fp-test OP=<f32_add|...> [RM=<rne|rtz|rdn|rup|rmm|dyn>] [FRM=<rne|rtz|rdn|rup|rmm>]"; exit 2; }
	RM=$${RM:-rne} FRM=$${FRM:-rne} flow/run_fp_test.sh $(OP) $(CHUNK)

#	Regression: RNE only, all 17 ops. ~5 min including FMA.
fp-test-regression:	$(VERI_FP_BIN) $(FP_SUBJ_HEXES) $(TF_GEN)
	flow/run_fp_all.sh

#	Comprehensive: 5 static rounding modes x 17 ops, plus DYN sanity.
#	~25 min including FMA across modes. Only run when actually needed.
fp-test-all:	$(VERI_FP_BIN) $(FP_SUBJ_HEXES) $(TF_GEN)
	flow/run_fp_modes.sh
	flow/run_fp_dyn.sh

fp-test-dyn:	$(VERI_FP_BIN) $(FP_SUBJ_HEXES) $(TF_GEN)
	flow/run_fp_dyn.sh

#	==========================================================
#	VPERM directed test (slides / gather / compress / iota).
#	Self-checking against scalar references derived from the RVV
#	spec; the SAME ELF passes on spike (rv64gcv, golden) and karu64,
#	so a karu64 PASS means the VPERM datapath matches spike. Covers
#	e8/m4, e32/m2, e64/m1, fractional LMUL, masking, out-of-range
#	gather indices and the vl-shrink tail. ACT4 would be the formal
#	gate but its act/sail toolchain is not installed on this host.
#	==========================================================
VPERM_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/vperm_subj.c
VPERM_CFLAGS	=	-O2 -Wall -g -fno-tree-vectorize \
					-mabi=lp64d -march=rv64gcv -mcmodel=medany \
					-ffreestanding -fno-builtin -nostdlib -static -Itest/fw

$(BUILD)/vperm_subj.elf: $(VPERM_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(VPERM_SRCS)

$(BUILD)/vperm_subj.hex: $(BUILD)/vperm_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/vperm_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/vperm_subj.bin > $@

#	Run on karu64 (the Vhtif_fp 4 MiB-RAM TB). Exit 0 = all VPERM cases pass.
vperm-test:	$(VERI_FP_BIN) $(BUILD)/vperm_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/vperm_subj.hex +tohost=8000 +max_cycles=4000000

#	Cross-check the same ELF on spike (rv64gcv golden reference).
vperm-test-spike:	$(BUILD)/vperm_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr $(BUILD)/vperm_subj.elf

#	---- standard Zvk decode smoke test (OP-VE encodings only) ----
zvk-decode-test:
	@mkdir -p $(BUILD)/Vzvk_decode
	verilator --binary --top-module tb_zvk_decode -Mdir $(BUILD)/Vzvk_decode $(VFLAGS) \
		-Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-WIDTH -Wno-CASEINCOMPLETE \
		$(ZVK_FLAGS) rtl/karu_dec.v test/zvk/tb_zvk_decode.sv
	$(BUILD)/Vzvk_decode/Vtb_zvk_decode

zvk-decode-leaf-test:
	for cfg in KARU_ZVKNED KARU_ZVKNHA KARU_ZVKNHB KARU_ZVKSED KARU_ZVKSH KARU_ZVKG KARU_ZVKB; do \
		dir="$(BUILD)/Vzvk_decode_$$cfg"; \
		mkdir -p "$$dir"; \
		verilator --binary --top-module tb_zvk_decode -Mdir "$$dir" $(VFLAGS) \
			-Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-WIDTH -Wno-CASEINCOMPLETE \
			-D$$cfg rtl/karu_dec.v test/zvk/tb_zvk_decode.sv && \
		"$$dir"/Vtb_zvk_decode || exit $$?; \
	done

#	Full-Zvbb default plus both supported area-isolation configurations.
.PHONY: zvbb-decode-test
zvbb-decode-test:
	@for mode in full subset off; do \
		dir="$(BUILD)/Vzvbb_decode_$$mode"; defs=""; \
		case "$$mode" in \
			subset) defs="-DKARU_NO_ZVBB -DKARU_ZVKB" ;; \
			off)    defs="-DKARU_NO_ZVBB" ;; \
		esac; \
		mkdir -p "$$dir"; \
		verilator --binary --top-module tb_zvk_decode -Mdir "$$dir" $(VFLAGS) \
			-Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-WIDTH -Wno-CASEINCOMPLETE \
			$$defs rtl/karu_dec.v test/zvk/tb_zvk_decode.sv && \
		"$$dir"/Vtb_zvk_decode || exit $$?; \
	done

#	---- standard Zvk leaf + aggregate known-answer tests ----
zvk-kat:
	@mkdir -p $(BUILD)/Vzvk_aes $(BUILD)/Vzvk_sha2 $(BUILD)/Vzvk_sha2ms \
		$(BUILD)/Vzvk_sm4 $(BUILD)/Vzvk_sm3 $(BUILD)/Vzvk_ghash $(BUILD)/Vzvk_vcrypto
	verilator $(ZVK_TB_FLAGS) -Mdir $(BUILD)/Vzvk_aes \
		rtl/zvk/sboxes.v rtl/zvk/aes_encdec.v rtl/zvk/aes_key_expansion.v \
		test/zvk/tb_aes_kat.sv --top-module tb_aes_kat
	$(BUILD)/Vzvk_aes/Vtb_aes_kat
	verilator $(ZVK_TB_FLAGS) -Mdir $(BUILD)/Vzvk_sha2 \
		rtl/zvk/sha2_compression.v test/zvk/tb_sha2_kat.sv --top-module tb_sha2_kat
	$(BUILD)/Vzvk_sha2/Vtb_sha2_kat
	verilator $(ZVK_TB_FLAGS) -Mdir $(BUILD)/Vzvk_sha2ms \
		rtl/zvk/sha2_msg_schedule.v test/zvk/tb_sha2ms_kat.sv --top-module tb_sha2ms_kat
	$(BUILD)/Vzvk_sha2ms/Vtb_sha2ms_kat
	verilator $(ZVK_TB_FLAGS) -Mdir $(BUILD)/Vzvk_sm4 \
		rtl/zvk/sboxes.v rtl/zvk/sm4_encdec.v rtl/zvk/sm4_key_expansion.v \
		test/zvk/tb_sm4_kat.sv --top-module tb_sm4_kat
	$(BUILD)/Vzvk_sm4/Vtb_sm4_kat
	verilator $(ZVK_TB_FLAGS) -Mdir $(BUILD)/Vzvk_sm3 \
		rtl/zvk/sm3_compression.v rtl/zvk/sm3_msg_expansion.v \
		test/zvk/tb_sm3_kat.sv --top-module tb_sm3_kat
	$(BUILD)/Vzvk_sm3/Vtb_sm3_kat
	verilator $(ZVK_TB_FLAGS) -Mdir $(BUILD)/Vzvk_ghash \
		rtl/zvk/karu_ghash.v test/zvk/tb_ghash_kat.sv --top-module tb_ghash_kat
	$(BUILD)/Vzvk_ghash/Vtb_ghash_kat
	verilator $(ZVK_TB_FLAGS) -Mdir $(BUILD)/Vzvk_vcrypto $(ZVK_FLAGS) \
		$(ZVK_RTL) test/zvk/tb_vcrypto_kat.sv --top-module tb_vcrypto_kat
	$(BUILD)/Vzvk_vcrypto/Vtb_vcrypto_kat

#	---- standard Zvk full-core instruction smoke test ----
VERI_ZVK_DIR	=	$(BUILD)/Vhtif_zvk
VERI_ZVK_BIN	=	$(VERI_ZVK_DIR)/Vhtif_tb
ZVK_SRCS		=	test/fw/htif_start.S test/fw/htif.c test/fw/zvk_subj.c
$(VERI_ZVK_BIN): $(VERI_ZVK_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_ZVK_DIR) -f Vhtif_tb.mk
$(VERI_ZVK_DIR)/Vhtif_tb.mk: $(HTIF_SRC) $(ZVK_RTL) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_ZVK_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 $(ZVK_FLAGS) \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-VARHIDDEN \
		$(HTIF_SRC) $(ZVK_RTL) flow/sim_tb.cpp
$(BUILD)/zvk_subj.elf: $(ZVK_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(ZVK_SRCS)
$(BUILD)/zvk_subj.hex: $(BUILD)/zvk_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/zvk_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/zvk_subj.bin > $@
zvk-test:	$(VERI_ZVK_BIN) $(BUILD)/zvk_subj.hex
	$(VERI_ZVK_BIN) +hex=$(BUILD)/zvk_subj.hex +tohost=8000 +max_cycles=4000000

.PHONY: zvk-test-spike zvk-test-all
zvk-test-spike:	$(BUILD)/zvk_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr_zvkg_zvkned_zvknhb_zvksed_zvksh $<
zvk-test-all:	zvk-test-spike zvk-test zvk-test-ship

#	---- Zvkb leaf directed test (vandn/vrol/vror/vbrev8/vrev8) ----
#	Runs on the same -DKARU_ZVK full-core build (the umbrella includes Zvkb);
#	the -spike variant cross-checks the identical ELF on spike with +zvkb.
ZVKB_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/zvkb_subj.c
ZVKB_CFLAGS	=	-O2 -Wall -g -fno-tree-vectorize \
				-mabi=lp64d -march=rv64gcv_zvkb -mcmodel=medany \
				-ffreestanding -fno-builtin -nostdlib -static -Itest/fw
$(BUILD)/zvkb_subj.elf: $(ZVKB_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(ZVKB_CFLAGS) -T flow/fp_subj.ld -o $@ $(ZVKB_SRCS)
$(BUILD)/zvkb_subj.hex: $(BUILD)/zvkb_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/zvkb_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/zvkb_subj.bin > $@
zvkb-test:	$(VERI_ZVK_BIN) $(BUILD)/zvkb_subj.hex
	$(VERI_ZVK_BIN) +hex=$(BUILD)/zvkb_subj.hex +tohost=8000 +max_cycles=4000000
zvkb-test-spike:	$(BUILD)/zvkb_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr_zvkb $(BUILD)/zvkb_subj.elf

#	---- full Zvbb directed/oracle test ----
#	A separate simulator directory avoids stale cached Verilator models when
#	toggling the default-on Zvbb area-isolation knob. The identical ELF is run
#	on Spike as an independent architectural oracle.
VERI_ZVBB_DIR	=	$(BUILD)/Vhtif_zvbb
VERI_ZVBB_BIN	=	$(VERI_ZVBB_DIR)/Vhtif_tb
ZVBB_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/zvbb_subj.c
ZVBB_CFLAGS	=	-O2 -Wall -g -fno-tree-vectorize \
				-mabi=lp64d -march=rv64gcv_zvbb -mcmodel=medany \
				-ffreestanding -fno-builtin -nostdlib -static -Itest/fw
$(VERI_ZVBB_BIN): $(VERI_ZVBB_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_ZVBB_DIR) -f Vhtif_tb.mk
$(VERI_ZVBB_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_ZVBB_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-VARHIDDEN \
		$(HTIF_SRC) flow/sim_tb.cpp
$(BUILD)/zvbb_subj.elf: $(ZVBB_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(ZVBB_CFLAGS) -T flow/fp_subj.ld -o $@ $(ZVBB_SRCS)
$(BUILD)/zvbb_subj.hex: $(BUILD)/zvbb_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/zvbb_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/zvbb_subj.bin > $@
.PHONY: zvbb-test zvbb-test-spike zvbb-test-all
zvbb-test:	$(VERI_ZVBB_BIN) $(BUILD)/zvbb_subj.hex
	$(VERI_ZVBB_BIN) +hex=$(BUILD)/zvbb_subj.hex +tohost=8000 +max_cycles=4000000
zvbb-test-spike:	$(BUILD)/zvbb_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr_zvbb $(BUILD)/zvbb_subj.elf
zvbb-test-all:	zvbb-decode-test zvbb-test-spike zvbb-test

#	---- directed indexed load/store test (vluxei/vsuxei) ----
VIDX_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/vidx_subj.c
$(BUILD)/vidx_subj.elf: $(VIDX_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(VIDX_SRCS)
$(BUILD)/vidx_subj.hex: $(BUILD)/vidx_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/vidx_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/vidx_subj.bin > $@
vidx-test:	$(VERI_FP_BIN) $(BUILD)/vidx_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/vidx_subj.hex +tohost=8000 +max_cycles=4000000
vidx-test-spike:	$(BUILD)/vidx_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr_zicclsm $(BUILD)/vidx_subj.elf

#	---- directed vstart test (RVV 3.7: prestart honor + clear-on-retire) ----
#	One ELF, both sims: memory ops honor vstart identically on karu64 and
#	spike; the arith case tolerates the fork (karu64 traps illegal -- the
#	spec-permitted choice -- while spike executes prestart-undisturbed).
VSTART_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/vstart_subj.c
$(BUILD)/vstart_subj.elf: $(VSTART_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(VSTART_SRCS)
$(BUILD)/vstart_subj.hex: $(BUILD)/vstart_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/vstart_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/vstart_subj.bin > $@
vstart-test:	$(VERI_FP_BIN) $(BUILD)/vstart_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/vstart_subj.hex +tohost=8000 +max_cycles=4000000
vstart-test-spike:	$(BUILD)/vstart_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr $(BUILD)/vstart_subj.elf

#	---- directed reserved-encoding test (vill execution + indexed overlap) ----
#	karu64 and spike must agree: same cases trap (cause 2), same legal
#	overlap shapes execute with identical data.
VRESV_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/vresv_subj.c
$(BUILD)/vresv_subj.elf: $(VRESV_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(VRESV_SRCS)
$(BUILD)/vresv_subj.hex: $(BUILD)/vresv_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/vresv_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/vresv_subj.bin > $@
vresv-test:	$(VERI_FP_BIN) $(BUILD)/vresv_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/vresv_subj.hex +tohost=8000 +max_cycles=4000000
vresv-test-spike:	$(BUILD)/vresv_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr $(BUILD)/vresv_subj.elf

# Bounded lane-walk boundary sweep, including full undisturbed-tail checks.
VWALK_SRCS = test/fw/htif_start.S test/fw/htif.c test/fw/vwalk_subj.c
$(BUILD)/vwalk_subj.elf: $(VWALK_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(VWALK_SRCS)
$(BUILD)/vwalk_subj.hex: $(BUILD)/vwalk_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/vwalk_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/vwalk_subj.bin > $@
.PHONY: vwalk-test vwalk-test-ship vwalk-test-spike
vwalk-test: $(BUILD)/vwalk_subj.hex $(VERI_FP_BIN)
	@$(VERI_FP_BIN) +hex=$< +tohost=8000 +max_cycles=100000000 > $(BUILD)/vwalk.log 2>&1; \
		walk_rc=$$?; cat $(BUILD)/vwalk.log; \
		test $$walk_rc -eq 0 && grep -q '\[HTIF\] exit 0 ' $(BUILD)/vwalk.log
vwalk-test-ship: $(BUILD)/vwalk_subj.hex keccak-ship-sim
	@$(BUILD)/Vhtif_zvk_kec_ship/Vhtif_tb +hex=$< +tohost=8000 +max_cycles=100000000 > $(BUILD)/vwalk_ship.log 2>&1; \
		walk_rc=$$?; cat $(BUILD)/vwalk_ship.log; \
		test $$walk_rc -eq 0 && grep -q '\[HTIF\] exit 0 ' $(BUILD)/vwalk_ship.log
vwalk-test-spike: $(BUILD)/vwalk_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr $<

#	---- mstatus.FS/VS gating test (Linux FP/vector context prerequisite) ----
#	FS/VS Off -> FP/vector ops + their CSRs trap cause 2; enabled -> execute
#	and harden to Dirty (+ derived SD). Same gating/dirty model as spike.
FSVS_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/fsvs_subj.c
$(BUILD)/fsvs_subj.elf: $(FSVS_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(FSVS_SRCS)
$(BUILD)/fsvs_subj.hex: $(BUILD)/fsvs_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/fsvs_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/fsvs_subj.bin > $@
fsvs-test:	$(VERI_FP_BIN) $(BUILD)/fsvs_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/fsvs_subj.hex +tohost=8000 +max_cycles=4000000
fsvs-test-spike:	$(BUILD)/fsvs_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr $(BUILD)/fsvs_subj.elf

#	---- sstatus.VS -> vlenb sequencing + vle8/vse8 usercopy repro (Linux RVV bring-up) ----
VSVLENB_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/vsvlenb_subj.c
$(BUILD)/vsvlenb_subj.elf: $(VSVLENB_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(VSVLENB_SRCS)
$(BUILD)/vsvlenb_subj.hex: $(BUILD)/vsvlenb_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/vsvlenb_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/vsvlenb_subj.bin > $@
vsvlenb-test:	$(VERI_FP_BIN) $(BUILD)/vsvlenb_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/vsvlenb_subj.hex +tohost=8000 +max_cycles=4000000
vsvlenb-test-spike:	$(BUILD)/vsvlenb_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr $(BUILD)/vsvlenb_subj.elf

#	---- Zvfhmin directed test (RVA23 FP16 conversions: vfwcvt.f.f.v /
#	     vfncvt.f.f.w) + the e16/e8 FP-op trap. Needs _zvfhmin in march/isa. ----
VFH_CFLAGS	=	-O2 -Wall -g -fno-tree-vectorize \
				-mabi=lp64d -march=rv64gcv_zvfhmin -mcmodel=medany \
				-ffreestanding -fno-builtin -nostdlib -static -Itest/fw
VFH_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/vfh_subj.c
$(BUILD)/vfh_subj.elf: $(VFH_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VFH_CFLAGS) -T flow/fp_subj.ld -o $@ $(VFH_SRCS)
$(BUILD)/vfh_subj.hex: $(BUILD)/vfh_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/vfh_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/vfh_subj.bin > $@
vfh-test:	$(VERI_FP_BIN) $(BUILD)/vfh_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/vfh_subj.hex +tohost=8000 +max_cycles=4000000
vfh-test-spike:	$(BUILD)/vfh_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr_zvfhmin $(BUILD)/vfh_subj.elf

#	---- scalar bitmanip Zba/Zbb/Zbs directed test (RVA23-mandatory) ----
BM_CFLAGS	=	-O2 -Wall -g -mabi=lp64d -march=rv64gc_zba_zbb_zbs -mcmodel=medany \
				-ffreestanding -fno-builtin -nostdlib -static -Itest/fw
BM_SRCS		=	test/fw/htif_start.S test/fw/htif.c test/fw/bitmanip_subj.c
$(BUILD)/bitmanip_subj.elf: $(BM_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(BM_CFLAGS) -T flow/fp_subj.ld -o $@ $(BM_SRCS)
$(BUILD)/bitmanip_subj.hex: $(BUILD)/bitmanip_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/bitmanip_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/bitmanip_subj.bin > $@
bitmanip-test:	$(VERI_FP_BIN) $(BUILD)/bitmanip_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/bitmanip_subj.hex +tohost=8000 +max_cycles=2000000
bitmanip-test-spike:	$(BUILD)/bitmanip_subj.elf
	spike --isa=rv64gc_zba_zbb_zbs_zicntr $(BUILD)/bitmanip_subj.elf

#	---- CoreMark scalar benchmark harness ----
#	Default is a one-iteration profiling run, not an official 10s CoreMark
#	score. Override COREMARK_ITERATIONS and COREMARK_MAX_CYCLES for longer runs.
COREMARK_DIR		?=	$(BUILD)/CoreMark
COREMARK_STAMP		=	$(COREMARK_DIR)/.karu-fetched
COREMARK_ITERATIONS	?=	1
COREMARK_MAX_CYCLES	?=	200000000
COREMARK_ISA		=	rv64imac_zicsr_zicntr_zba_zbb_zbs
COREMARK_NAME		=	coremark_i$(COREMARK_ITERATIONS)
COREMARK_ELF		=	$(BUILD)/$(COREMARK_NAME).elf
COREMARK_HEX		=	$(BUILD)/$(COREMARK_NAME).hex
COREMARK_BIN		=	$(BUILD)/$(COREMARK_NAME).bin
COREMARK_SPIKE_OUT	=	$(BUILD)/$(COREMARK_NAME).spike.out
COREMARK_SPIKE_LOG	=	$(BUILD)/$(COREMARK_NAME).spike.log
COREMARK_SPIKE_HIST	=	$(BUILD)/$(COREMARK_NAME).spike.hist
COREMARK_CFLAGS		=	-O3 -Wall -g -fno-tree-vectorize \
						-mabi=lp64 -march=$(COREMARK_ISA) -mcmodel=medany \
						-ffreestanding -fno-builtin -nostdlib -static \
						-DCOREMARK_ITERATIONS=$(COREMARK_ITERATIONS) \
						-Itest/coremark -Itest/fw -I$(COREMARK_DIR)
COREMARK_SRCS		=	$(COREMARK_DIR)/core_main.c \
						$(COREMARK_DIR)/core_list_join.c \
						$(COREMARK_DIR)/core_matrix.c \
						$(COREMARK_DIR)/core_state.c \
						$(COREMARK_DIR)/core_util.c \
						test/coremark/core_portme.c

$(COREMARK_STAMP):	| $(BUILD)
		@test -f "$(COREMARK_DIR)/core_main.c" || { \
			mkdir -p "$$(dirname "$(COREMARK_DIR)")"; \
			git clone --depth 1 https://github.com/eembc/coremark.git "$(COREMARK_DIR)"; \
		}
		@touch $@

$(COREMARK_DIR)/core_main.c \
$(COREMARK_DIR)/core_list_join.c \
$(COREMARK_DIR)/core_matrix.c \
$(COREMARK_DIR)/core_state.c \
$(COREMARK_DIR)/core_util.c:	$(COREMARK_STAMP)

.PHONY: coremark-fetch
coremark-fetch:	$(COREMARK_STAMP)

$(COREMARK_ELF):	$(COREMARK_SRCS) test/fw/htif_start.S test/fw/htif.c \
						test/coremark/core_portme.h flow/coremark.ld | $(BUILD)
		$(XCHAIN)gcc $(COREMARK_CFLAGS) -T flow/coremark.ld -o $@ \
			test/fw/htif_start.S test/fw/htif.c $(COREMARK_SRCS)
		$(XCHAIN)size $@

$(COREMARK_HEX):	$(COREMARK_ELF)
		$(XCHAIN)objcopy -O binary $< $(COREMARK_BIN)
		hexdump -v -e '1/8 "%016x\n"' $(COREMARK_BIN) > $@

coremark-run:	$(VERI_FP_BIN) $(COREMARK_HEX)
		$(VERI_FP_BIN) +hex=$(COREMARK_HEX) +tohost=40000 +max_cycles=$(COREMARK_MAX_CYCLES)

coremark-spike:	$(COREMARK_ELF)
		spike --isa=$(COREMARK_ISA) $<

HIST_TOP ?= 40
coremark-spike-hist:	$(COREMARK_ELF) flow/spike_hist.py
		spike --isa=$(COREMARK_ISA) --log-commits $< > $(COREMARK_SPIKE_OUT) 2> $(COREMARK_SPIKE_LOG)
		flow/spike_hist.py --objdump $(XCHAIN)objdump --top $(HIST_TOP) \
			--from-symbol start_time --to-symbol stop_time \
			$< $(COREMARK_SPIKE_LOG) | tee $(COREMARK_SPIKE_HIST)

#	---- scalar Zfhmin directed test (RVA23-mandatory FP16 minimal) ----
#	Converter math is exhaustively validated vs SoftFloat by fcvt-hs-test; this
#	exercises the core decode/datapath/NaN-box/load-store, cross-checked on spike.
ZFH_CFLAGS	=	-O2 -Wall -g -mabi=lp64d -march=rv64gc_zfhmin -mcmodel=medany \
				-ffreestanding -fno-builtin -nostdlib -static -Itest/fw
ZFH_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/zfhmin_subj.c
$(BUILD)/zfhmin_subj.elf: $(ZFH_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(ZFH_CFLAGS) -T flow/fp_subj.ld -o $@ $(ZFH_SRCS)
$(BUILD)/zfhmin_subj.hex: $(BUILD)/zfhmin_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/zfhmin_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/zfhmin_subj.bin > $@
zfhmin-test:	$(VERI_FP_BIN) $(BUILD)/zfhmin_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/zfhmin_subj.hex +tohost=8000 +max_cycles=4000000
zfhmin-test-spike:	$(BUILD)/zfhmin_subj.elf
	spike --isa=rv64gc_zfhmin_zicntr $(BUILD)/zfhmin_subj.elf

#	---- RVA23 small-extension batch: Zicond/Zimop/Zcmop/Zawrs/Zihintntl ----
RVAH_ISA	=	rv64gc_zicond_zimop_zcmop_zawrs_zihintntl
RVAH_CFLAGS	=	-O2 -Wall -g -mabi=lp64d -march=$(RVAH_ISA) -mcmodel=medany \
				-ffreestanding -fno-builtin -nostdlib -static -Itest/fw
RVAH_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/rva_hints_subj.c
$(BUILD)/rva_hints_subj.elf: $(RVAH_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(RVAH_CFLAGS) -T flow/fp_subj.ld -o $@ $(RVAH_SRCS)
$(BUILD)/rva_hints_subj.hex: $(BUILD)/rva_hints_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/rva_hints_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/rva_hints_subj.bin > $@
rva-hints-test:	$(VERI_FP_BIN) $(BUILD)/rva_hints_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/rva_hints_subj.hex +tohost=8000 +max_cycles=2000000
rva-hints-test-spike:	$(BUILD)/rva_hints_subj.elf
	spike --isa=$(RVAH_ISA)_zicntr $(BUILD)/rva_hints_subj.elf

#	---- Zcb: compressed byte/half load-store + bitmanip helpers ----
ZCB_ISA		=	rv64gc_zba_zbb_zbs_zcb
ZCB_CFLAGS	=	-O2 -Wall -g -mabi=lp64d -march=$(ZCB_ISA) -mcmodel=medany \
				-ffreestanding -fno-builtin -nostdlib -static -Itest/fw
ZCB_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/zcb_subj.c
$(BUILD)/zcb_subj.elf: $(ZCB_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(ZCB_CFLAGS) -T flow/fp_subj.ld -o $@ $(ZCB_SRCS)
$(BUILD)/zcb_subj.hex: $(BUILD)/zcb_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/zcb_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/zcb_subj.bin > $@
zcb-test:	$(VERI_FP_BIN) $(BUILD)/zcb_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/zcb_subj.hex +tohost=8000 +max_cycles=2000000
zcb-test-spike:	$(BUILD)/zcb_subj.elf
	spike --isa=$(ZCB_ISA)_zicntr $(BUILD)/zcb_subj.elf

#	---- Zicbom/Zicbop/Zicboz: CBO + prefetch (cbo.zero is the real datapath) ----
ZICBO_ISA	=	rv64gc_zicbom_zicbop_zicboz
ZICBO_CFLAGS=	-O2 -Wall -g -mabi=lp64d -march=$(ZICBO_ISA) -mcmodel=medany \
				-ffreestanding -fno-builtin -nostdlib -static -Itest/fw
ZICBO_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/zicbo_subj.c
$(BUILD)/zicbo_subj.elf: $(ZICBO_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(ZICBO_CFLAGS) -T flow/fp_subj.ld -o $@ $(ZICBO_SRCS)
$(BUILD)/zicbo_subj.hex: $(BUILD)/zicbo_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/zicbo_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/zicbo_subj.bin > $@
zicbo-test:	$(VERI_FP_BIN) $(BUILD)/zicbo_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/zicbo_subj.hex +tohost=8000 +max_cycles=2000000
zicbo-test-spike:	$(BUILD)/zicbo_subj.elf
	spike --isa=$(ZICBO_ISA)_zicntr $(BUILD)/zicbo_subj.elf

#	---- standalone bitmanip unit cross-check vs C model ----
.PHONY: bitmanip-unit-test
bitmanip-unit-test:
	rm -rf $(BUILD)/bitmanip
	verilator -Irtl -Mdir $(BUILD)/bitmanip --cc --exe --build --top-module bm_tb \
		-Wno-WIDTH -Wno-UNUSED -Wno-TIMESCALEMOD \
		rtl/karu_bitmanip.v test/bitmanip/tb.v test/bitmanip/sim.cpp
	./$(BUILD)/bitmanip/Vbm_tb

#	---- standalone FP16<->FP32 converter cross-check vs SoftFloat-3e ----
#	Validates rtl/karu_fcvt_hs.v rtl/karu_fzfa.v (both directions) exhaustively for widen and
#	over a structured ~3.95M-vector x6-rounding-mode (incl ROD) narrow sweep, 0-error.
SF3E		=	test/SoftFloat-3e
SF3E_INC	=	$(SF3E)/source/include
SF3E_PLAT	=	$(SF3E)/build/Linux-x86_64-GCC
SF3E_LIB	=	_build/SoftFloat-3e/softfloat.a
.PHONY: fcvt-hs-test
#	verilator output goes under $(BUILD) (= _build) so it is gitignored and
#	removed by `make clean`; only test/fcvt_hs/{tb.v,sim.cpp} are sources.
fcvt-hs-test:	$(SF3E_LIB)
	rm -rf $(BUILD)/fcvt_hs
	verilator -Irtl -Mdir $(BUILD)/fcvt_hs --cc --exe --build --top-module fcvt_hs_tb \
		-CFLAGS "-I$(CURDIR)/$(SF3E_INC) -I$(CURDIR)/$(SF3E_PLAT)" \
		-LDFLAGS "$(CURDIR)/$(SF3E_LIB)" \
		-Wno-WIDTH -Wno-UNUSED -Wno-TIMESCALEMOD \
		rtl/karu_fcvt_hs.v rtl/karu_fzfa.v test/fcvt_hs/tb.v test/fcvt_hs/sim.cpp
	./$(BUILD)/fcvt_hs/Vfcvt_hs_tb

#	---- vector Sv39 directed test (V2 preflight gate, doc/architecture.md) ----
#	Vector LS through real mappings (incl. a VA-adjacent / phys-non-adjacent
#	page pair), page-fault precision (no side effects), vle*ff trim, and a
#	demand-map retry. Same ELF cross-checks on spike.
$(BUILD)/karu_vmmu_test.elf: test/karu_vmmu_test.S test/karu_vmmu_test.ld | $(BUILD)
	$(XCHAIN)gcc -O2 -mabi=lp64d -march=rv64gcv -mcmodel=medany \
		-ffreestanding -nostdlib -static \
		-T test/karu_vmmu_test.ld -o $@ test/karu_vmmu_test.S
$(BUILD)/karu_vmmu_test.hex: $(BUILD)/karu_vmmu_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_vmmu_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_vmmu_test.bin > $@
vmmu-test:	$(VERI_FP_BIN) $(BUILD)/karu_vmmu_test.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/karu_vmmu_test.hex +tohost=1000 +max_cycles=8000000
vmmu-test-spike:	$(BUILD)/karu_vmmu_test.elf
	spike --isa=rv64gcv_zvl256b_zicntr_zicclsm_svade $(BUILD)/karu_vmmu_test.elf

# Run the same S/U vector memory, fault/restart and instruction-fetch harness
# through NC and IO mappings, with distinct artifacts for reproducibility.
VMMU_PBMT_ELFS = $(addprefix $(BUILD)/karu_vmmu_pbmt_,1.elf 2.elf)
VMMU_PBMT_HEXS = $(VMMU_PBMT_ELFS:.elf=.hex)
$(VMMU_PBMT_ELFS): $(BUILD)/karu_vmmu_pbmt_%.elf: test/karu_vmmu_test.S test/karu_vmmu_test.ld | $(BUILD)
	$(XCHAIN)gcc -DTEST_PBMT=$* -O2 -mabi=lp64d -march=rv64gcv_svpbmt -mcmodel=medany \
		-ffreestanding -nostdlib -static -T test/karu_vmmu_test.ld -o $@ test/karu_vmmu_test.S
$(VMMU_PBMT_HEXS): $(BUILD)/karu_vmmu_pbmt_%.hex: $(BUILD)/karu_vmmu_pbmt_%.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_vmmu_pbmt_$*.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_vmmu_pbmt_$*.bin > $@
.PHONY: vmmu-pbmt-test vmmu-pbmt-test-spike icache-unit-test
.PHONY: eth-bridge-test plic-test uart-rx-test
# FPGA UART receive path. tb_uart_rx drives the receiver alone;
# tb_ns16550_loop drives karu_ns16550 with its real serializers in loopback,
# reading as an 8250 driver does. Three mutants must fail:
#  * uart_rx with the old ack rule (honoured only while tmr != 0), which made
#    a driver read about one console byte in 41 twice. It must fail through
#    the receiver's own assertion, through tb_uart_rx with assertions off,
#    and through the loopback ("byte read twice");
#  * karu_ns16550 with the old pop one cycle after the RBR read, which lost
#    a byte completing on the read edge. It must fail through the wrapper's
#    own assertion and, with assertions off, through the loopback's
#    collision case;
#  * uart_tx with the CTS pin directly in rdy. It must fail through the
#    loopback's CTS section.
uart-rx-test: | $(BUILD)
	mkdir -p $(BUILD)/uart-rx
	iverilog -g2012 -Irtl -s tb_uart_rx -o $(BUILD)/uart-rx/tb_uart_rx test/tb_uart_rx.sv flow/fpga/uart_rx.v
	vvp -n $(BUILD)/uart-rx/tb_uart_rx > $(BUILD)/uart-rx/run.log 2>&1 || { tail -5 $(BUILD)/uart-rx/run.log; exit 1; }
	grep 'uart_rx: PASS' $(BUILD)/uart-rx/run.log
	sed 's/if (ack)$$/if (ack \&\& tmr != 0)/' flow/fpga/uart_rx.v > $(BUILD)/uart-rx/uart_rx_mutant.v
	test "$$(diff flow/fpga/uart_rx.v $(BUILD)/uart-rx/uart_rx_mutant.v | grep -c '^>')" = 1
	iverilog -g2012 -Irtl -s tb_uart_rx -o $(BUILD)/uart-rx/tb_uart_rx_mutant test/tb_uart_rx.sv $(BUILD)/uart-rx/uart_rx_mutant.v
	vvp -n $(BUILD)/uart-rx/tb_uart_rx_mutant > $(BUILD)/uart-rx/mutant-assert.log 2>&1 || true
	! grep -q 'uart_rx: PASS' $(BUILD)/uart-rx/mutant-assert.log
	grep -q 'ASSERT. uart_rx: ack did not clear rdy' $(BUILD)/uart-rx/mutant-assert.log
	iverilog -g2012 -Irtl -DKARU_NO_ASSERT -s tb_uart_rx -o $(BUILD)/uart-rx/tb_uart_rx_mutant_na test/tb_uart_rx.sv $(BUILD)/uart-rx/uart_rx_mutant.v
	@if vvp -n $(BUILD)/uart-rx/tb_uart_rx_mutant_na > $(BUILD)/uart-rx/mutant-bench.log 2>&1; then \
		echo 'uart_rx ack mutant NOT detected by the bench'; exit 1; fi
	grep -q 'FAIL uart_rx check' $(BUILD)/uart-rx/mutant-bench.log
	@echo "detected uart_rx ack mutant: assertion and $$(grep -o 'FAIL uart_rx check.*' $(BUILD)/uart-rx/mutant-bench.log | head -1)"
	iverilog -g2012 -Irtl -s tb_ns16550_loop -o $(BUILD)/uart-rx/tb_ns16550_loop test/tb_ns16550_loop.sv \
		flow/fpga/karu_ns16550.v flow/fpga/uart_tx.v flow/fpga/uart_rx.v
	vvp -n $(BUILD)/uart-rx/tb_ns16550_loop > $(BUILD)/uart-rx/loop.log 2>&1 || { tail -5 $(BUILD)/uart-rx/loop.log; exit 1; }
	grep 'ns16550 loopback: PASS' $(BUILD)/uart-rx/loop.log
	iverilog -g2012 -Irtl -DKARU_NO_ASSERT -s tb_ns16550_loop -o $(BUILD)/uart-rx/tb_ns16550_loop_mutant test/tb_ns16550_loop.sv \
		flow/fpga/karu_ns16550.v flow/fpga/uart_tx.v $(BUILD)/uart-rx/uart_rx_mutant.v
	@if vvp -n $(BUILD)/uart-rx/tb_ns16550_loop_mutant > $(BUILD)/uart-rx/loop-mutant.log 2>&1; then \
		echo 'uart_rx ack mutant NOT detected by the ns16550 loopback'; exit 1; fi
	grep -q 'byte read twice' $(BUILD)/uart-rx/loop-mutant.log
	@echo "detected uart_rx ack mutant at the register interface: $$(grep -o 'FAIL ns16550 loop check.*' $(BUILD)/uart-rx/loop-mutant.log | head -1)"
	sed 's/wire[[:space:]]*rx_ack = rbr_read & rx_rdy;.*/reg rx_ack; always @(posedge clk) rx_ack <= !rst \& rbr_read \& rx_rdy;/' \
		flow/fpga/karu_ns16550.v > $(BUILD)/uart-rx/karu_ns16550_mutant.v
	test "$$(diff flow/fpga/karu_ns16550.v $(BUILD)/uart-rx/karu_ns16550_mutant.v | grep -c '^>')" = 1
	iverilog -g2012 -Irtl -s tb_ns16550_loop -o $(BUILD)/uart-rx/tb_ns16550_loop_late test/tb_ns16550_loop.sv \
		$(BUILD)/uart-rx/karu_ns16550_mutant.v flow/fpga/uart_tx.v flow/fpga/uart_rx.v
	vvp -n $(BUILD)/uart-rx/tb_ns16550_loop_late > $(BUILD)/uart-rx/late-assert.log 2>&1 || true
	! grep -q 'ns16550 loopback: PASS' $(BUILD)/uart-rx/late-assert.log
	grep -q 'ASSERT. ns16550 received byte dropped without an RBR read' $(BUILD)/uart-rx/late-assert.log
	iverilog -g2012 -Irtl -DKARU_NO_ASSERT -s tb_ns16550_loop -o $(BUILD)/uart-rx/tb_ns16550_loop_late_na test/tb_ns16550_loop.sv \
		$(BUILD)/uart-rx/karu_ns16550_mutant.v flow/fpga/uart_tx.v flow/fpga/uart_rx.v
	@if vvp -n $(BUILD)/uart-rx/tb_ns16550_loop_late_na > $(BUILD)/uart-rx/late-bench.log 2>&1; then \
		echo 'late-pop mutant NOT detected by the ns16550 loopback'; exit 1; fi
	grep -q 'byte completing on the read edge stays ready' $(BUILD)/uart-rx/late-bench.log
	@echo "detected late-pop mutant: wrapper assertion and $$(grep -o 'FAIL ns16550 loop check.*' $(BUILD)/uart-rx/late-bench.log | head -1)"
	sed 's/fin && cts_s;/fin \&\& cts;/' flow/fpga/uart_tx.v > $(BUILD)/uart-rx/uart_tx_mutant.v
	test "$$(diff flow/fpga/uart_tx.v $(BUILD)/uart-rx/uart_tx_mutant.v | grep -c '^>')" = 1
	iverilog -g2012 -Irtl -s tb_ns16550_loop -o $(BUILD)/uart-rx/tb_ns16550_loop_cts test/tb_ns16550_loop.sv \
		flow/fpga/karu_ns16550.v $(BUILD)/uart-rx/uart_tx_mutant.v flow/fpga/uart_rx.v
	@if vvp -n $(BUILD)/uart-rx/tb_ns16550_loop_cts > $(BUILD)/uart-rx/cts-bench.log 2>&1; then \
		echo 'uart_tx CTS mutant NOT detected by the ns16550 loopback'; exit 1; fi
	grep -q 'thr_ready holds until a clock edge' $(BUILD)/uart-rx/cts-bench.log
	@echo "detected uart_tx CTS mutant: $$(grep -o 'FAIL ns16550 loop check.*' $(BUILD)/uart-rx/cts-bench.log | head -1)"
plic-test: | $(BUILD)
	iverilog -g2012 -s tb_plic -o $(BUILD)/tb_plic test/tb_plic.sv rtl/karu_plic.v rtl/karu_plic_assert.sv
	vvp $(BUILD)/tb_plic
	@for check in 1 2 3; do \
		if vvp $(BUILD)/tb_plic +gateway_negative=$$check > $(BUILD)/plic-negative-$$check.log 2>&1; then exit 1; fi; \
		grep -q "PLIC$$((check+5)) " $(BUILD)/plic-negative-$$check.log || exit 1; \
	done
eth-bridge-test: | $(BUILD)
	iverilog -g2012 -Irtl -s tb_eth_bridge -o $(BUILD)/tb_eth_bridge \
		test/tb_eth_bridge.sv flow/fpga/eth/karu_eth.v flow/fpga/eth/karu_eth_assert.sv
	vvp $(BUILD)/tb_eth_bridge
	iverilog -g2012 -Irtl -DKARU_ETH_SGMII -s tb_eth_bridge -o $(BUILD)/tb_eth_bridge_sgmii \
		test/tb_eth_bridge.sv flow/fpga/eth/karu_eth.v flow/fpga/eth/karu_eth_assert.sv
	vvp $(BUILD)/tb_eth_bridge_sgmii
vmmu-pbmt-test: $(VERI_FP_BIN) $(VMMU_PBMT_HEXS)
	@set -eu; for mode in 1 2; do \
	  logfile=$(BUILD)/vmmu-pbmt-$$mode.log; \
	  $(VERI_FP_BIN) +hex=$(BUILD)/karu_vmmu_pbmt_$$mode.hex +tohost=1000 +pbmt_check=$$mode +max_cycles=8000000 > $$logfile 2>&1; \
	  cat $$logfile; grep -q '\[HTIF\] exit 0 ' $$logfile; \
	  ! grep -Eq 'Error|FATAL|ASSERT|timeout' $$logfile; \
	done
vmmu-pbmt-test-spike: $(VMMU_PBMT_ELFS)
	spike --isa=rv64gcv_zvl256b_zicntr_zicclsm_svade_svpbmt $(word 1,$^)
	spike --isa=rv64gcv_zvl256b_zicntr_zicclsm_svade_svpbmt $(word 2,$^)
.PHONY: vmmu-pbmt-fault-test
$(BUILD)/karu_vmmu_pbmt_fault.elf: test/karu_vmmu_test.S test/karu_vmmu_test.ld | $(BUILD)
	$(XCHAIN)gcc -DTEST_PBMT=2 -DTEST_PBMT_FAULT -O2 -mabi=lp64d -march=rv64gcv_svpbmt \
		-mcmodel=medany -ffreestanding -nostdlib -static -T test/karu_vmmu_test.ld -o $@ test/karu_vmmu_test.S
$(BUILD)/karu_vmmu_pbmt_fault.hex: $(BUILD)/karu_vmmu_pbmt_fault.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_vmmu_pbmt_fault.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_vmmu_pbmt_fault.bin > $@
vmmu-pbmt-fault-test: $(VERI_FP_BIN) $(BUILD)/karu_vmmu_pbmt_fault.hex
	@$(VERI_FP_BIN) +hex=$(BUILD)/karu_vmmu_pbmt_fault.hex +tohost=1000 \
	  +read_error_exact_addr=80005303 +pbmt_check=2 +max_cycles=8000000 > $(BUILD)/vmmu-pbmt-fault.log 2>&1; \
	  rc=$$?; cat $(BUILD)/vmmu-pbmt-fault.log; test $$rc -eq 0; \
	  grep -q '\[HTIF\] exit 0 ' $(BUILD)/vmmu-pbmt-fault.log && \
	  ! grep -Eq 'Error|FATAL|ASSERT|timeout' $(BUILD)/vmmu-pbmt-fault.log
icache-unit-test: | $(BUILD)
	iverilog -g2012 -Irtl -s tb_icache -o $(BUILD)/tb_icache \
		rtl/karu_ram_prim.v rtl/karu_icache.v test/tb_icache.sv
	vvp $(BUILD)/tb_icache

#	---- scalar misaligned cross-page Sv39 probe ----
#	A misaligned scalar load/store that straddles a 4 KiB page boundary in
#	S-mode (Sv39 ON) must translate BOTH pages. karu_lsu instead splits in
#	physical space (beat-2 = (PA & ~7)+8) off a single translation, so beat-2
#	hits the physically-adjacent frame, not translate(VA+page). Two VA-adjacent
#	pages are mapped to NON-adjacent frames so the divergence is observable.
#	Exit code is a bitmask of failed checks (0 = pass). Same ELF on spike
#	(golden, re-translates beat-2) => 0; buggy karu64 => 0x0E. See
#	doc/fpga.md ("second candidate").
$(BUILD)/karu_xpage_test.elf: test/karu_xpage_test.S test/karu_xpage_test.ld | $(BUILD)
	$(XCHAIN)gcc -O2 -mabi=lp64d -march=rv64gc -mcmodel=medany \
		-ffreestanding -nostdlib -static \
		-T test/karu_xpage_test.ld -o $@ test/karu_xpage_test.S
$(BUILD)/karu_xpage_test.hex: $(BUILD)/karu_xpage_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_xpage_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_xpage_test.bin > $@
xpage-test:	$(VERI_FP_BIN) $(BUILD)/karu_xpage_test.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/karu_xpage_test.hex +tohost=1000 +max_cycles=4000000
xpage-test-spike:	$(BUILD)/karu_xpage_test.elf
	spike --isa=rv64gc_zicclsm $(BUILD)/karu_xpage_test.elf

#	---- scalar Sv39/FENCE.I/SRET probe (the I-cache coherence + arbitration test) ----
$(BUILD)/karu_mmu_test.elf: test/karu_mmu_test.S test/karu_mmu_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc_svade_svinval_svnapot_svpbmt_zicclsm_zicbom_zicboz -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_mmu_test.ld -o $@ test/karu_mmu_test.S
$(BUILD)/karu_mmu_test.hex: $(BUILD)/karu_mmu_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_mmu_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_mmu_test.bin > $@
mmu-test:	$(VERI_FP_BIN) $(BUILD)/karu_mmu_test.hex
	@$(VERI_FP_BIN) +hex=$(BUILD)/karu_mmu_test.hex +tohost=1000 \
		+pbmt_check +ifu_faultcheck +max_cycles=4000000 > $(BUILD)/mmu-test.log 2>&1; \
	mmu_rc=$$?; cat $(BUILD)/mmu-test.log; \
	test $$mmu_rc -eq 0 && grep -q '\[HTIF\] exit 0 @' $(BUILD)/mmu-test.log \
		&& grep -q '\[pbmt_check\] PASS' $(BUILD)/mmu-test.log \
		&& grep -q '\[ifu_faultcheck\] PASS' $(BUILD)/mmu-test.log \
		&& ! grep -Eq 'ERROR|FATAL|ASSERT.*FAIL|\*\*TIMEOUT\*\*|\*\*TRAP\*\*' $(BUILD)/mmu-test.log
mmu-test-spike:	$(BUILD)/karu_mmu_test.elf
	spike --isa=rv64gc_svade_svinval_svnapot_svpbmt_zicclsm_zicbom_zicboz $(BUILD)/karu_mmu_test.elf

# Sstc privilege gates, direct/legacy timer delivery and vector drain.
$(BUILD)/karu_sstc_test.elf: test/karu_sstc_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gcv_sstc -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_sstc_test.S
$(BUILD)/karu_sstc_test.hex: $(BUILD)/karu_sstc_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_sstc_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_sstc_test.bin > $@
.PHONY: sstc-test sstc-test-spike
sstc-test: $(VERI_FP_BIN) $(BUILD)/karu_sstc_test.hex
	@$(VERI_FP_BIN) +hex=$(BUILD)/karu_sstc_test.hex +tohost=1000 \
		+max_cycles=5000000 +sstc_irqcheck > $(BUILD)/sstc-test.log 2>&1; \
	sstc_rc=$$?; cat $(BUILD)/sstc-test.log; \
	test $$sstc_rc -eq 0 && grep -q '\[HTIF\] exit 0 @' $(BUILD)/sstc-test.log \
		&& grep -q '\[sstc_irqcheck\] PASS' $(BUILD)/sstc-test.log \
		&& ! grep -Eq 'ERROR|FATAL|ASSERT.*FAIL|\*\*TIMEOUT\*\*|\*\*TRAP\*\*' $(BUILD)/sstc-test.log
sstc-test-spike: $(BUILD)/karu_sstc_test.elf
	timeout 60s spike --isa=rv64gcv_zvl256b_zicntr_sstc $(BUILD)/karu_sstc_test.elf

# The profile ACT platform has real MMIO timer/software interrupts. Keep the
# original RAM-only HTIF model available for its frozen benchmark baselines.
VERI_CLINT_DIR ?= $(BUILD)/Vhtif_clint
CLINT_TEST_ARGS ?=
$(BUILD)/karu_clint_test.elf: test/karu_sstc_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gcv_zvl256b_zicntr_sstc -mabi=lp64d -mcmodel=medany \
		-nostdlib -static -DTEST_CLINT -T test/karu_priv_test.ld -o $@ $<
$(BUILD)/karu_clint_test.hex: $(BUILD)/karu_clint_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_clint_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_clint_test.bin > $@
.PHONY: clint-sim clint-test clint-test-spike
clint-sim:
	$(MAKE) VERI_FP_DIR=$(VERI_CLINT_DIR) VFLAGS='$(VFLAGS) -DHTIF_TB_CLINT' \
		$(VERI_CLINT_DIR)/Vhtif_tb
clint-test: clint-sim $(BUILD)/karu_clint_test.hex
	@$(VERI_CLINT_DIR)/Vhtif_tb +hex=$(BUILD)/karu_clint_test.hex +tohost=1000 \
		+max_cycles=5000000 $(CLINT_TEST_ARGS) > $(BUILD)/karu_clint_test.log 2>&1; \
		clint_rc=$$?; cat $(BUILD)/karu_clint_test.log; test $$clint_rc -eq 0
	@grep -q '\[HTIF\] exit 0 @' $(BUILD)/karu_clint_test.log
	@! grep -Eqi 'FAIL|ERROR|FATAL|ASSERT|TIMEOUT|\*\*TRAP\*\*' $(BUILD)/karu_clint_test.log
clint-test-spike: $(BUILD)/karu_clint_test.elf
	timeout 60s spike --isa=rv64gcv_zvl256b_zicntr_sstc $<

# External-input verification devices are part of the profile ACT platform,
# not the board's PLIC. Reuse the timer fixture with its opt-in device cases.
VERI_EXTIRQ_DIR ?= $(BUILD)/Vhtif_extirq
EXTIRQ_TEST_ARGS ?=
$(BUILD)/karu_extirq_test.elf: test/karu_sstc_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gcv_zvl256b_zicntr_sstc -mabi=lp64d -mcmodel=medany \
		-nostdlib -static -DTEST_CLINT -DTEST_EXTIRQ -T test/karu_priv_test.ld -o $@ $<
$(BUILD)/karu_extirq_test.hex: $(BUILD)/karu_extirq_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_extirq_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_extirq_test.bin > $@
.PHONY: extirq-sim extirq-test
extirq-sim:
	$(MAKE) VERI_FP_DIR=$(VERI_EXTIRQ_DIR) \
		VFLAGS='$(VFLAGS) -DHTIF_TB_CLINT -DHTIF_TB_EXTIRQ' $(VERI_EXTIRQ_DIR)/Vhtif_tb
extirq-test: extirq-sim $(BUILD)/karu_extirq_test.hex
	@$(VERI_EXTIRQ_DIR)/Vhtif_tb +hex=$(BUILD)/karu_extirq_test.hex +tohost=1000 \
		+max_cycles=5000000 $(EXTIRQ_TEST_ARGS) > $(BUILD)/karu_extirq_test.log 2>&1; \
		extirq_rc=$$?; cat $(BUILD)/karu_extirq_test.log; test $$extirq_rc -eq 0
	@grep -q '\[HTIF\] exit 0 @' $(BUILD)/karu_extirq_test.log
	@! grep -Eqi 'FAIL|ERROR|FATAL|ASSERT|TIMEOUT|\*\*TRAP\*\*' $(BUILD)/karu_extirq_test.log

# Development H monitor: privilege/memory, paged guests, timers and software
# context switching. These directed checkpoints are separate from ISA claims.
H_TEST_ISA = rv64gcvh_zvl256b_zicntr_svinval_smstateen_svade_smnpm_ssnpm_zimop_zicclsm_sstc_zicbom_zicboz
H_SPIKE ?= spike
H_SPIKE_TIMEOUT ?= 60s
VERI_H_DIR ?= $(BUILD)/Vhtif_h
VERI_H_BIN = $(VERI_H_DIR)/Vhtif_tb
VERI_H_KECCAK_DIR ?= $(BUILD)/Vhtif_h_keccak
H_TEST_NAMES = karu_h_test karu_hfence_test karu_hmem_hfence_test karu_hvm_test karu_hpbmt_test karu_htimer_test karu_hcontext_test karu_hcontext_keccak_test karu_hpreempt_test
H_TEST_RUN_NAMES = karu_hmem_hfence_test karu_hvm_test karu_htimer_test karu_hcontext_test
H_TEST_HEXS = $(addprefix $(BUILD)/,$(addsuffix .hex,$(H_TEST_NAMES)))
$(BUILD)/karu_hfence_test.elf: H_TEST_CFLAGS = -DH_TEST_HFENCE=1
$(BUILD)/karu_hmem_hfence_test.elf: H_TEST_CFLAGS = -DH_TEST_HFENCE=1 -DH_TEST_HMEM=1
$(BUILD)/karu_hvm_test.elf: H_TEST_CFLAGS = -DH_TEST_VM=1
$(BUILD)/karu_hpbmt_test.elf: H_TEST_CFLAGS = -DH_TEST_VM=1 -DH_TEST_PBMT=1
$(BUILD)/karu_hpbmt_test.elf: H_TEST_ISA_SUFFIX = _svpbmt
$(BUILD)/karu_htimer_test.elf: H_TEST_CFLAGS = -DH_TEST_TIMER=1
$(BUILD)/karu_hcontext_test.elf: H_TEST_CFLAGS = -DH_TEST_CONTEXT=1
$(BUILD)/karu_hcontext_keccak_test.elf: H_TEST_CFLAGS = -DH_TEST_CONTEXT=1 -DH_TEST_CONTEXT_KECCAK=1
$(BUILD)/karu_hpreempt_test.elf: H_TEST_CFLAGS = -DH_TEST_CONTEXT=1 -DH_TEST_PREEMPT=1
$(addprefix $(BUILD)/,$(addsuffix .elf,$(H_TEST_NAMES))): $(BUILD)/%.elf: test/karu_h_test.S test/karu_h_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=$(H_TEST_ISA)$(H_TEST_ISA_SUFFIX) -mabi=lp64d -mcmodel=medany -nostdlib -static \
		$(H_TEST_CFLAGS) -T test/karu_h_test.ld -o $@ test/karu_h_test.S
$(H_TEST_HEXS): $(BUILD)/%.hex: $(BUILD)/%.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/$*.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/$*.bin > $@
.PHONY: h-sim h-test h-test-spike h-context-keccak-test hmem-decode-test
h-sim:
	$(MAKE) VERI_FP_DIR=$(VERI_H_DIR) VFLAGS='$(VFLAGS) -DKARU_H' $(VERI_H_BIN)
h-test: h-sim $(H_TEST_HEXS)
	@set -e; for h_case in $(H_TEST_RUN_NAMES); do \
		$(VERI_H_BIN) +hex=$(BUILD)/$$h_case.hex +tohost=1000 +max_cycles=3000000 \
			> $(BUILD)/$$h_case.log 2>&1; \
		cat $(BUILD)/$$h_case.log; \
		grep -q '\[HTIF\] exit 0 @' $(BUILD)/$$h_case.log; \
		! grep -Eq 'FAIL|ERROR|FATAL|\*\*TIMEOUT\*\*|\*\*TRAP\*\*' $(BUILD)/$$h_case.log; \
	done
h-test-spike: $(addprefix $(BUILD)/,$(addsuffix .elf,$(H_TEST_NAMES)))
	@set -e; for h_case in $(H_TEST_RUN_NAMES); do \
		timeout $(H_SPIKE_TIMEOUT) $(H_SPIKE) --isa=$(H_TEST_ISA) $(BUILD)/$$h_case.elf; \
	done
h-context-keccak-test:
	$(MAKE) h-test VERI_H_DIR=$(VERI_H_KECCAK_DIR) VFLAGS='$(VFLAGS) -DKARU_KECCAK' \
		H_TEST_RUN_NAMES=karu_hcontext_keccak_test
.PHONY: h-pbmt-test h-pbmt-test-spike
h-pbmt-test: h-sim $(BUILD)/karu_hpbmt_test.hex
	@$(VERI_H_BIN) +hex=$(BUILD)/karu_hpbmt_test.hex +tohost=1000 +max_cycles=3000000 \
		+pbmt_guest_check $(H_PBMT_ARGS) > $(BUILD)/karu_hpbmt_test.log 2>&1; \
		h_rc=$$?; cat $(BUILD)/karu_hpbmt_test.log; test $$h_rc -eq 0
	@grep -q '\[HTIF\] exit 0 @' $(BUILD)/karu_hpbmt_test.log
	@grep -q '\[pbmt_check\] PASS' $(BUILD)/karu_hpbmt_test.log
	@grep -q '\[pbmt_guest_check\] PASS' $(BUILD)/karu_hpbmt_test.log
	@grep -q '\[pbmt_guest_check\] CBO PASS pairs=9 forms=4 allowed=36 denied=108' $(BUILD)/karu_hpbmt_test.log
	@! grep -Eqi 'FAIL|ERROR|FATAL|ASSERT|TIMEOUT|\*\*TRAP\*\*' $(BUILD)/karu_hpbmt_test.log
h-pbmt-test-spike: $(BUILD)/karu_hpbmt_test.elf
	timeout $(H_SPIKE_TIMEOUT) $(H_SPIKE) --isa=$(H_TEST_ISA)_svpbmt \
		-m0x80000000:0x400000 $<
.PHONY: h-preempt-test h-preempt-test-spike
h-preempt-test: h-sim $(BUILD)/karu_hpreempt_test.hex
	@$(VERI_H_BIN) +hex=$(BUILD)/karu_hpreempt_test.hex +tohost=1000 +max_cycles=3000000 \
		+hcontext_preemptcheck $(H_PREEMPT_ARGS) > $(BUILD)/karu_hpreempt_test.log 2>&1; \
		h_rc=$$?; cat $(BUILD)/karu_hpreempt_test.log; test $$h_rc -eq 0
	@grep -q '\[HTIF\] exit 0 @' $(BUILD)/karu_hpreempt_test.log
	@grep -q '\[hcontext_preemptcheck\] PASS' $(BUILD)/karu_hpreempt_test.log
	@! grep -Eqi 'FAIL|ERROR|FATAL|ASSERT|TIMEOUT|\*\*TRAP\*\*' $(BUILD)/karu_hpreempt_test.log
h-preempt-test-spike: $(BUILD)/karu_hpreempt_test.elf
	timeout $(H_SPIKE_TIMEOUT) $(H_SPIKE) --isa=$(H_TEST_ISA) $<
hmem-decode-test: | $(BUILD)
	iverilog -g2012 -Irtl -s tb_hmem_decode -o $(BUILD)/tb_hmem_decode \
		test/tb_hmem_decode.sv rtl/karu_dec.v
	vvp $(BUILD)/tb_hmem_decode
	iverilog -g2012 -Irtl -DKARU_H -s tb_hmem_decode -o $(BUILD)/tb_hmem_decode_h \
		test/tb_hmem_decode.sv rtl/karu_dec.v
	vvp $(BUILD)/tb_hmem_decode_h

# Small standalone privilege/translation regressions, no full-core rebuild.
.PHONY: sv39-test sv39-auth-pma-test sv39-compare-test ifu-test svinval-decode-test csr-test
sv39-test: | $(BUILD)
	iverilog -g2012 -Irtl -s karu_sv39_tb -o $(BUILD)/karu_sv39_tb \
		test/karu_sv39_tb.v rtl/karu_sv39.v rtl/karu_ram_prim.v
	vvp $(BUILD)/karu_sv39_tb
#	The same bench built as a core with the Debug Module and debug authentication
#	has: the Debug Module's page and the island SRAM are inside the boot ROM's
#	span and must not be ROM. The control removes the island SRAM exclusion from
#	karu_pma.vh; HLVX then reads island SRAM, and the bench must object.
sv39-auth-pma-test: | $(BUILD)
	mkdir -p $(BUILD)/sv39-auth-pma/mutant
	iverilog -g2012 -Irtl -Idbg -DKARU_DBG -DKARU_DBG_AUTH -s karu_sv39_tb -o $(BUILD)/sv39-auth-pma/tb \
		test/karu_sv39_tb.v rtl/karu_sv39.v rtl/karu_ram_prim.v
	vvp $(BUILD)/sv39-auth-pma/tb > $(BUILD)/sv39-auth-pma/run.log 2>&1 || { tail -4 $(BUILD)/sv39-auth-pma/run.log; exit 1; }
	grep 'PASS checks=' $(BUILD)/sv39-auth-pma/run.log
	grep -v "a\[31:14\] != 18'h00008" rtl/karu_pma.vh > $(BUILD)/sv39-auth-pma/mutant/karu_pma.vh
	test "$$(diff rtl/karu_pma.vh $(BUILD)/sv39-auth-pma/mutant/karu_pma.vh | grep -c '^<')" = 1
	iverilog -g2012 -I$(BUILD)/sv39-auth-pma/mutant -Irtl -Idbg -DKARU_DBG -DKARU_DBG_AUTH -s karu_sv39_tb \
		-o $(BUILD)/sv39-auth-pma/tb_mutant test/karu_sv39_tb.v rtl/karu_sv39.v rtl/karu_ram_prim.v
	@if vvp $(BUILD)/sv39-auth-pma/tb_mutant > $(BUILD)/sv39-auth-pma/mutant.log 2>&1; then \
		echo 'island SRAM mutant NOT detected'; exit 1; fi
	@echo "detected island SRAM mutant: $$(grep -m1 -o 'FATAL.*' $(BUILD)/sv39-auth-pma/mutant.log | cut -c1-120)"
sv39-compare-test: | $(BUILD)
	iverilog -g2012 -Irtl -s karu_sv39_compare_tb -o $(BUILD)/karu_sv39_compare_tb \
		test/karu_sv39_tb.v rtl/karu_sv39.v rtl/karu_ram_prim.v
	vvp $(BUILD)/karu_sv39_compare_tb
ifu-test: | $(BUILD)
	iverilog -g2012 -Irtl -s tb_ifu -o $(BUILD)/tb_ifu test/tb_ifu.sv rtl/karu_ifu.v
	vvp $(BUILD)/tb_ifu
svinval-decode-test: | $(BUILD)
	iverilog -g2012 -Irtl -s tb_svinval_decode -o $(BUILD)/tb_svinval_decode.vvp \
		test/tb_svinval_decode.sv rtl/karu_dec.v
	vvp $(BUILD)/tb_svinval_decode.vvp
	iverilog -g2012 -Irtl -DKARU_H -s tb_svinval_decode -o $(BUILD)/tb_svinval_decode_h.vvp \
		test/tb_svinval_decode.sv rtl/karu_dec.v
	vvp $(BUILD)/tb_svinval_decode_h.vvp
CSR_TEST_TARGETS = csr-test-default csr-test-noc csr-test-pmu csr-test-nos csr-test-nos-pmu
.PHONY: $(CSR_TEST_TARGETS)
csr-test: $(CSR_TEST_TARGETS)
CSR_H_TEST_TARGETS = csr-h-test-default csr-h-test-noc csr-h-test-pmu csr-h-test-nov csr-h-test-min
.PHONY: csr-h-test $(CSR_H_TEST_TARGETS)
csr-h-test: $(CSR_H_TEST_TARGETS)
csr-h-test-noc: CSR_H_TEST_FLAGS = -DKARU_NO_C
csr-h-test-pmu: CSR_H_TEST_FLAGS = -DKARU_SSCOFPMF -DKARU_SMCNTRPMF
csr-h-test-nov: CSR_H_TEST_FLAGS = -DKARU_NO_V
csr-h-test-min: CSR_H_TEST_FLAGS = -DKARU_NO_F -DKARU_NO_HPM
$(CSR_H_TEST_TARGETS): csr-h-test-%: | $(BUILD)
	iverilog -g2012 -Irtl -DKARU_H $(CSR_H_TEST_FLAGS) -s tb_csr_h \
		-o $(BUILD)/tb_csr_h_$* test/tb_csr_h.sv rtl/karu_csr.v
	vvp $(BUILD)/tb_csr_h_$*
csr-test-noc: CSR_TEST_FLAGS = -DKARU_NO_C
csr-test-pmu: CSR_TEST_FLAGS = -DKARU_SSCOFPMF -DKARU_SMCNTRPMF
csr-test-nos: CSR_TEST_FLAGS = -DKARU_NO_S -DKARU_NO_HPM
csr-test-nos-pmu: CSR_TEST_FLAGS = -DKARU_NO_S -DKARU_SSCOFPMF
$(CSR_TEST_TARGETS): csr-test-%: | $(BUILD)
	iverilog -g2012 -Irtl $(CSR_TEST_FLAGS) -s tb_csr -o $(BUILD)/tb_csr_$* \
		test/tb_csr.sv rtl/karu_csr.v
	vvp $(BUILD)/tb_csr_$*

#	---- I-cache regression (build with KARU_ICACHE; cover coherence + firmware) ----
#	The cache is opt-in, so plain regression never instantiates it. This target
#	runs the FENCE.I/self-modify + Sv39-fetch + IMMU<->cache arbitration probe
#	(mmu-test) and a vector-fetch probe (vmmu-test) on the I-cache build, at both
#	0 and a nonzero imem latency, with the assertion harness + the cache's own
#	protocol checks live.
.PHONY: icache-test
icache-test:	icache-unit-test $(VERI_IC_BIN) $(BUILD)/karu_mmu_test.hex $(BUILD)/karu_vmmu_test.hex $(COREMARK_HEX)
	@echo "[icache] FENCE.I/Sv39/arbitration (mmu-test), lat 0 + 20:"
	@for lat in 0 20; do $(VERI_IC_BIN) +hex=$(BUILD)/karu_mmu_test.hex +tohost=1000 +max_cycles=4000000 +imem_lat=$$lat 2>&1 | grep -iE "exit|ASSERT|TIMEOUT" | sed "s/^/  lat=$$lat /"; done
	@echo "[icache] vector fetch through Sv39 (vmmu-test), lat 20:"
	@$(VERI_IC_BIN) +hex=$(BUILD)/karu_vmmu_test.hex +tohost=1000 +max_cycles=8000000 +imem_lat=20 2>&1 | grep -iE "exit|ASSERT|TIMEOUT" | sed 's/^/  /'
	@echo "[icache] CoreMark CRC through the cache (must be 0xe714):"
	@$(VERI_IC_BIN) +hex=$(COREMARK_HEX) +tohost=40000 +max_cycles=400000000 +imem_lat=20 2>&1 | grep -iE "crcfinal|ASSERT" | sed 's/^/  /'

#	---- directed 7-bit estimate test (vfrec7.v / vfrsqrt7.v, e32 + e64) ----
#	C reference is a verbatim port of spike's recip7/rsqrte7, so the same ELF
#	self-checks on karu64 (`vest-test`) and cross-checks on spike (`vest-test-spike`).
VEST_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/vest_subj.c
$(BUILD)/vest_subj.elf: $(VEST_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(VEST_SRCS)
$(BUILD)/vest_subj.hex: $(BUILD)/vest_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/vest_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/vest_subj.bin > $@
vest-test:	$(VERI_FP_BIN) $(BUILD)/vest_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/vest_subj.hex +tohost=8000
vest-test-spike:	$(BUILD)/vest_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr $(BUILD)/vest_subj.elf

#	---- directed integer-vector arithmetic test (the karu_vlane blast radius) ----
#	Self-checks on karu64 (`vint-test`) and cross-checks on spike (`vint-test-spike`);
#	the C reference is spec-derived, so spike validates it before karu64 is trusted.
VINT_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/vint_subj.c
$(BUILD)/vint_subj.elf: $(VINT_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(VINT_SRCS)
$(BUILD)/vint_subj.hex: $(BUILD)/vint_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/vint_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/vint_subj.bin > $@
vint-test:	$(VERI_FP_BIN) $(BUILD)/vint_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/vint_subj.hex +tohost=8000 +max_cycles=20000000
vint-test-spike:	$(BUILD)/vint_subj.elf
	spike --isa=rv64gcv_zvl256b_zicntr $(BUILD)/vint_subj.elf

#	---- Zvknhk vkeccak.vi single-instruction Keccak-p[1600] (riscv-pqc) ----
#	Gated by -DKARU_KECCAK (opt-in), so it gets its own verilator TB; the
#	default fp-test binary is unaffected.
VERI_KEC_DIR	=	$(BUILD)/Vhtif_kec
VERI_KEC_BIN	=	$(VERI_KEC_DIR)/Vhtif_tb
$(VERI_KEC_BIN): $(VERI_KEC_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_KEC_DIR) -f Vhtif_tb.mk
$(VERI_KEC_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	@mkdir -p $(VERI_KEC_DIR)
	verilator $(VFLAGS) -Mdir $(VERI_KEC_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 -DKARU_KECCAK \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp

#	---- Zvknhk vkeccak.vi directed tests (riscv-pqc zvknhk.adoc) ----
#	keccak-kat:      standalone rtl/zvk/keccak.v datapath KAT (the spec's
#	                 KECCAK-P / KECCAK-P12 vectors: 24 and 12 rounds).
#	keccak-test:     full-core -DKARU_KECCAK build: the same known answers via
#	                 decode -> issue -> VRF group -> keccak -> VRF writeback, the
#	                 element-group rules (e64,m8,vl=32 permutes one group; state
#	                 tail and neighbours untouched; vl=0 or vstart>=vl is a no-op
#	                 that zeroes vstart) and the reserved-encoding traps (SEW != 64,
#	                 LMUL != 8, vl/vstart not a multiple of 32, imm5 > 1, vm=0,
#	                 unaligned vd, vill).
#	keccak-test-spike: the same ELF on the riscv-pqc reference Spike, which
#	                 carries zvknhk/spike/vkeccak_vi.h (build it there with
#	                 `make -C ../riscv-pqc/zvknhk spike`; override KECCAK_SPIKE).
#	keccak-test-all: both, and every PASS/FAIL line must be identical.
#	keccak-test-zvk: the same firmware on the shipping FPGA configuration
#	                 (-DKARU_ZVK -DKARU_KECCAK), where vkeccak.vi shares the OP-VE
#	                 VAES.vs selector space with the standard Zvk decode.
KEC_SRCS		=	test/fw/htif_start.S test/fw/htif.c test/fw/keccak_subj.c
$(BUILD)/keccak_subj.elf: $(KEC_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(KEC_SRCS)
$(BUILD)/keccak_subj.hex: $(BUILD)/keccak_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/keccak_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/keccak_subj.bin > $@
.PHONY: keccak-kat keccak-test keccak-test-zvk
keccak-kat:
	@mkdir -p $(BUILD)/Vkeccak_kat
	verilator $(ZVK_TB_FLAGS) -Mdir $(BUILD)/Vkeccak_kat \
		rtl/zvk/keccak.v rtl/zvk/keccak_round.v test/zvk/tb_keccak_kat.sv \
		--top-module tb_keccak_kat
	$(BUILD)/Vkeccak_kat/Vtb_keccak_kat
keccak-test:	$(VERI_KEC_BIN) $(BUILD)/keccak_subj.hex
	$(VERI_KEC_BIN) +hex=$(BUILD)/keccak_subj.hex +tohost=8000 +max_cycles=4000000
KECCAK_SPIKE	?=	../riscv-pqc/zvknhk/riscv-isa-sim/build/spike
KECCAK_SPIKE_ISA =	rv64gcv_zvl256b_zvknhk_zicntr
.PHONY: keccak-test-spike keccak-test-all
keccak-test-spike:	$(BUILD)/keccak_subj.elf
	$(KECCAK_SPIKE) --isa=$(KECCAK_SPIKE_ISA) $(BUILD)/keccak_subj.elf
keccak-test-all:	$(VERI_KEC_BIN) $(BUILD)/keccak_subj.hex
	$(VERI_KEC_BIN) +hex=$(BUILD)/keccak_subj.hex +tohost=8000 +max_cycles=4000000 > $(BUILD)/keccak_subj.log 2>&1
	$(KECCAK_SPIKE) --isa=$(KECCAK_SPIKE_ISA) $(BUILD)/keccak_subj.elf > $(BUILD)/keccak_subj.spike.log 2>&1
	@cat $(BUILD)/keccak_subj.log
	@grep -q '\[HTIF\] exit 0 ' $(BUILD)/keccak_subj.log && grep -q '\[Zvknhk\] ALL PASS' $(BUILD)/keccak_subj.spike.log
	@grep -E '^\[(PASS|FAIL|Zvknhk)' $(BUILD)/keccak_subj.spike.log > $(BUILD)/keccak_subj.spike.lines; \
	 grep -E '^\[(PASS|FAIL|Zvknhk)' $(BUILD)/keccak_subj.log > $(BUILD)/keccak_subj.lines; \
	 diff $(BUILD)/keccak_subj.spike.lines $(BUILD)/keccak_subj.lines \
	 && echo "vkeccak.vi: $$(grep -c '^\[PASS\]' $(BUILD)/keccak_subj.lines) checks identical on karu64 and the riscv-pqc Spike"
VERI_ZVKKEC_DIR	=	$(BUILD)/Vhtif_zvk_kec
VERI_ZVKKEC_BIN	=	$(VERI_ZVKKEC_DIR)/Vhtif_tb
$(VERI_ZVKKEC_BIN): $(VERI_ZVKKEC_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_ZVKKEC_DIR) -f Vhtif_tb.mk
$(VERI_ZVKKEC_DIR)/Vhtif_tb.mk: $(HTIF_SRC) $(wildcard rtl/*.vh) $(ZVK_RTL) flow/sim_tb.cpp Makefile
	@mkdir -p $(VERI_ZVKKEC_DIR)
	verilator $(VFLAGS) -Mdir $(VERI_ZVKKEC_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 $(ZVK_FLAGS) -DKARU_KECCAK \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-VARHIDDEN \
		$(HTIF_SRC) $(ZVK_RTL) flow/sim_tb.cpp
keccak-test-zvk:	$(VERI_ZVKKEC_BIN) $(BUILD)/keccak_subj.hex
	$(VERI_ZVKKEC_BIN) +hex=$(BUILD)/keccak_subj.hex +tohost=8000 +max_cycles=4000000

# Ideal-memory throughput, using the FPGA lane/multiply/writeback geometry.
KECCAK_SHIP_FLAGS = -DKARU_ZVK -DKARU_V_CWB_STAGE -DKARU_V_LANE_PIPE \
	-DKARU_V_MUL_CYCLES=16 -DKARU_V_DIV_CYCLES=64
KECCAK_BENCH_ARGS ?=
.PHONY: keccak-sw-build keccak-sw-test keccak-sw-test-spike keccak-compare
keccak-sw-build:
	OUT=$(BUILD)/keccak-sw bash test/keccak-sw/run.sh build
keccak-sw-test: keccak-sw-build keccak-ship-sim
	OUT=$(BUILD)/keccak-sw SIMV=$(BUILD)/Vhtif_zvk_kec_ship/Vhtif_tb bash test/keccak-sw/run.sh run
keccak-sw-test-spike: keccak-sw-build
	OUT=$(BUILD)/keccak-sw bash test/keccak-sw/run.sh spike
keccak-compare: keccak-bench keccak-sponge-test keccak-sw-test keccak-sw-test-spike
.PHONY: keccak-bench keccak-sponge-test keccak-ship-sim
keccak-ship-sim:
	$(MAKE) $(BUILD)/Vhtif_zvk_kec_ship/Vhtif_tb \
		VERI_ZVKKEC_DIR=$(BUILD)/Vhtif_zvk_kec_ship ZVK_FLAGS='$(KECCAK_SHIP_FLAGS)'
keccak-bench: $(BUILD)/keccak_bench.hex keccak-ship-sim
	@$(BUILD)/Vhtif_zvk_kec_ship/Vhtif_tb +hex=$< +tohost=8000 +max_cycles=4000000 $(KECCAK_BENCH_ARGS) > $(BUILD)/keccak_bench.log 2>&1; \
		bench_rc=$$?; cat $(BUILD)/keccak_bench.log; \
		test $$bench_rc -eq 0 && grep -q '\[HTIF\] exit 0 ' $(BUILD)/keccak_bench.log
keccak-sponge-test: $(BUILD)/keccak_sponge.hex keccak-ship-sim
	@$(BUILD)/Vhtif_zvk_kec_ship/Vhtif_tb +hex=$< +tohost=8000 +max_cycles=4000000 $(KECCAK_BENCH_ARGS) > $(BUILD)/keccak_sponge.log 2>&1; \
		bench_rc=$$?; cat $(BUILD)/keccak_sponge.log; \
		test $$bench_rc -eq 0 && grep -q '\[HTIF\] exit 0 ' $(BUILD)/keccak_sponge.log
# The same resident-state KAT under NC/IO data mappings. These are functional
# bus-footprint regressions, not replacements for the ideal-PMA benchmark.
KECCAK_PBMT_ELFS = $(addprefix $(BUILD)/keccak_sponge_pbmt_,1.elf 2.elf)
KECCAK_PBMT_HEXS = $(KECCAK_PBMT_ELFS:.elf=.hex)
$(KECCAK_PBMT_ELFS): $(BUILD)/keccak_sponge_pbmt_%.elf: test/fw/keccak_sponge.c test/fw/shake_kat.h test/fw/htif_start.S test/fw/htif.c flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -DTEST_PBMT=$* -T flow/fp_subj.ld -o $@ test/fw/htif_start.S test/fw/htif.c test/fw/keccak_sponge.c
$(KECCAK_PBMT_HEXS): $(BUILD)/keccak_sponge_pbmt_%.hex: $(BUILD)/keccak_sponge_pbmt_%.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/keccak_sponge_pbmt_$*.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/keccak_sponge_pbmt_$*.bin > $@
.PHONY: keccak-sponge-pbmt-test
keccak-sponge-pbmt-test: $(KECCAK_PBMT_HEXS) keccak-ship-sim
	@set -eu; for mode in 1 2; do \
	  logfile=$(BUILD)/keccak_sponge_pbmt_$$mode.log; \
	  $(BUILD)/Vhtif_zvk_kec_ship/Vhtif_tb +hex=$(BUILD)/keccak_sponge_pbmt_$$mode.hex \
	    +tohost=8000 +pbmt_check=$$mode +max_cycles=20000000 $(KECCAK_BENCH_ARGS) > $$logfile 2>&1; \
	  cat $$logfile; grep -q '\[HTIF\] exit 0 ' $$logfile; \
	  grep -q '\[SPONGE\] ALL PASS' $$logfile; \
	  ! grep -Eq 'Error|FATAL|ASSERT|timeout' $$logfile; \
	done
.PHONY: mem-stream-test
$(BUILD)/karu_access_test.elf: test/karu_access_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -mabi=lp64d -march=rv64gcv -mcmodel=medany -nostdlib -static \
		-T test/karu_priv_test.ld -o $@ $<
$(BUILD)/karu_access_test.hex: $(BUILD)/karu_access_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_access_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_access_test.bin > $@
.PHONY: access-test
access-test: $(VERI_FP_BIN) $(BUILD)/karu_access_test.hex
	@$(VERI_FP_BIN) +hex=$(BUILD)/karu_access_test.hex +tohost=1000 +max_cycles=2000000 \
		+read_error_addr=800f0008 +write_error_addr=800f0088 > $(BUILD)/access-test.log 2>&1; \
		rc=$$?; cat $(BUILD)/access-test.log; test $$rc -eq 0 && grep -q '\[HTIF\] exit 0 ' $(BUILD)/access-test.log
# The RAM-only subset shares architectural expectations with Spike; device
# atomic support and injected bus errors belong to the Karu platform above.
ATOMIC_SPIKE ?= spike
ATOMIC_SPIKE_TIMEOUT ?= 60
$(BUILD)/karu_atomic_align_test.elf: test/karu_access_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -mabi=lp64d -march=rv64gcv_zicclsm -mcmodel=medany -nostdlib -static \
		-DTEST_ATOMIC_ALIGN_ONLY=1 -T test/karu_priv_test.ld -o $@ $<
.PHONY: atomic-align-test-spike lsu-atomic-test rva23-config-test
atomic-align-test-spike: $(BUILD)/karu_atomic_align_test.elf
	timeout $(ATOMIC_SPIKE_TIMEOUT) $(ATOMIC_SPIKE) --isa=rv64gcv_zicclsm $<
lsu-atomic-test: | $(BUILD)
	iverilog -g2012 -Irtl -s tb_lsu_atomic -o $(BUILD)/tb_lsu_atomic.vvp \
		test/tb_lsu_atomic.sv rtl/karu_lsu.v
	vvp $(BUILD)/tb_lsu_atomic.vvp
# S7: in KARU_NO_MEM builds karu_lsu drives AXI writes directly and must
# accept AW and W in either order. The unit bench covers every LSU write
# state under joint, AW-first, W-first and random subordinate orders. Its
# negative control rebuilds a _build copy with the pre-fix joint-only
# handshake: it must pass the joint order and fail each split order.
LSU_AW_W_DIR = $(BUILD)/lsu_aw_w
LSU_AW_W_MUT = $(LSU_AW_W_DIR)/karu_lsu_joint_only.v
LSU_AW_W_MUT_SED = \
	-e 's/assign aw_w_done = (!awvalid || awready) && (!wvalid || wready);/assign aw_w_done = awvalid \&\& awready \&\& wvalid \&\& wready;/' \
	-e 's/if (awready) awvalid <= 0;/if (awready \&\& wready) awvalid <= 0;/' \
	-e 's/if (wready)  wvalid  <= 0;/if (awready \&\& wready) wvalid  <= 0;/'
.PHONY: lsu-aw-w-test nomem-aw-w-isa-test
lsu-aw-w-test: | $(BUILD)
	mkdir -p $(LSU_AW_W_DIR)
	iverilog -g2012 -Irtl -s tb_lsu_aw_w -o $(LSU_AW_W_DIR)/tb.vvp \
		test/tb_lsu_aw_w.sv rtl/karu_lsu.v
	vvp -n $(LSU_AW_W_DIR)/tb.vvp > $(LSU_AW_W_DIR)/tb.log 2>&1 || \
		{ cat $(LSU_AW_W_DIR)/tb.log; exit 1; }
	@grep '^LSU_AW_W_PASS' $(LSU_AW_W_DIR)/tb.log
	sed $(LSU_AW_W_MUT_SED) rtl/karu_lsu.v > $(LSU_AW_W_MUT)
	@test "$$(grep -c 'assign aw_w_done = awvalid && awready && wvalid && wready;' $(LSU_AW_W_MUT))" = 1 && \
	 test "$$(grep -c 'if (awready && wready) awvalid <= 0;' $(LSU_AW_W_MUT))" = 4 && \
	 test "$$(grep -c 'if (awready && wready) wvalid  <= 0;' $(LSU_AW_W_MUT))" = 4 || \
		{ echo "lsu-aw-w-test: joint-only mutation did not apply to rtl/karu_lsu.v"; exit 1; }
	iverilog -g2012 -Irtl -s tb_lsu_aw_w -o $(LSU_AW_W_DIR)/mutant.vvp \
		test/tb_lsu_aw_w.sv $(LSU_AW_W_MUT)
	@vvp -n $(LSU_AW_W_DIR)/mutant.vvp +modes=1 > $(LSU_AW_W_DIR)/mutant_joint.log 2>&1 && \
	 grep -q '^LSU_AW_W_PASS' $(LSU_AW_W_DIR)/mutant_joint.log || \
		{ echo "lsu-aw-w-test: joint-only mutant failed the joint control"; \
		  cat $(LSU_AW_W_DIR)/mutant_joint.log; exit 1; }
	@echo "lsu-aw-w-test: joint-only mutant passes the joint order (control)"
	@for m in 2:aw_first:AW 4:w_first:W 8:random:W; do \
		mask=$${m%%:*}; rest=$${m#*:}; name=$${rest%%:*}; ch=$${rest#*:}; \
		log=$(LSU_AW_W_DIR)/mutant_$$name.log; \
		if vvp -n $(LSU_AW_W_DIR)/mutant.vvp +modes=$$mask > $$log 2>&1; then \
			echo "lsu-aw-w-test: joint-only mutant NOT detected in $$name order"; exit 1; fi; \
		grep -q "LSU_AW_W_FAIL extra $$ch handshake .* mode=$$name " $$log || \
			{ echo "lsu-aw-w-test: unexpected mutant failure in $$name order:"; cat $$log; exit 1; }; \
		echo "lsu-aw-w-test: joint-only mutant detected ($$name): $$(grep -m1 -o 'LSU_AW_W_FAIL.*' $$log)"; \
	done
	@echo "LSU_AW_W_TEST_PASS"

# S7 end to end: a KARU_NO_V KARU_NO_MEM core on htif_tb whose DDR model
# accepts AW before W (+ddr_w_lag=N) or W before AW (+ddr_aw_lag=N). Runs
# every rv64ua-p test plus the scalar, misaligned, compressed and FP store
# tests, and requires the [ddr_skew] stat to show only the chosen order.
NOMEM_AW_W_DIR = $(BUILD)/Vhtif_nomem_aw_w
NOMEM_AW_W_BIN = $(NOMEM_AW_W_DIR)/Vhtif_tb
NOMEM_AW_W_LAGS ?= 1 3
NOMEM_AW_W_TIMEOUT ?= 60
NOMEM_AW_W_AMOS = amoadd amoand amomax amomaxu amomin amominu amoor amoswap amoxor
NOMEM_AW_W_ISA = $(foreach a,$(NOMEM_AW_W_AMOS),rv64ua-p-$(a)_d rv64ua-p-$(a)_w) rv64ua-p-lrsc \
	rv64ui-p-sb rv64ui-p-sh rv64ui-p-sw rv64ui-p-sd rv64ui-p-ld_st rv64ui-p-st_ld \
	rv64ui-p-ma_data rv64uc-p-rvc rv64uf-p-ldst rv64ud-p-ldst
NOMEM_AW_W_HEX = $(NOMEM_AW_W_ISA:%=$(NOMEM_AW_W_DIR)/hex/%.hex)
$(NOMEM_AW_W_BIN): $(HTIF_SRC) $(wildcard rtl/*.vh) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -DKARU_NO_V -DKARU_NO_MEM -Mdir $(NOMEM_AW_W_DIR) --cc --exe --build -j 4 \
		--top-module htif_tb -DSIM_TB \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp
$(NOMEM_AW_W_ISA:%=test/riscv-tests/isa/%):
	$(MAKE) -C test/riscv-tests/isa XLEN=64 $(@F)
$(NOMEM_AW_W_DIR)/hex/%.hex: test/riscv-tests/isa/%
	@mkdir -p $(@D)
	$(XCHAIN)objcopy -O binary $< $(@D)/$*.bin
	hexdump -v -e '1/8 "%016x\n"' $(@D)/$*.bin > $@
nomem-aw-w-isa-test: $(NOMEM_AW_W_BIN) $(NOMEM_AW_W_HEX)
	@mkdir -p $(NOMEM_AW_W_DIR)/logs
	@fail=0; runs=0; \
	for order in w_lag aw_lag; do \
		case $$order in w_lag) want=aw_first; other=w_first ;; aw_lag) want=w_first; other=aw_first ;; esac; \
		for lag in $(NOMEM_AW_W_LAGS); do \
			pass=0; bad=""; \
			for t in $(NOMEM_AW_W_ISA); do \
				log=$(NOMEM_AW_W_DIR)/logs/$$t.$$order$$lag.log; runs=$$((runs+1)); \
				off=$$($(XCHAIN)nm test/riscv-tests/isa/$$t | \
					awk '/ tohost$$/ { printf "%x\n", strtonum("0x"$$1) - 0x80000000 }'); \
				timeout $(NOMEM_AW_W_TIMEOUT) $(NOMEM_AW_W_BIN) +hex=$(NOMEM_AW_W_DIR)/hex/$$t.hex \
					+tohost=$${off:-1000} +max_cycles=2000000 +ddr_$$order=$$lag > $$log 2>&1; \
				skew=$$(grep -m1 '^\[ddr_skew\]' $$log); \
				n_want=$$(echo "$$skew" | sed -n "s/.* $$want=\([0-9]*\).*/\1/p"); \
				if grep -q '^\[HTIF\] exit 0 @' $$log && [ "$${n_want:-0}" -gt 0 ] && \
				   echo "$$skew" | grep -q " $$other=0 " && echo "$$skew" | grep -q " joint=0 "; then \
					pass=$$((pass+1)); \
				else bad="$$bad $$t"; fi; \
			done; \
			echo "nomem-aw-w-isa-test: +ddr_$$order=$$lag ($$want) PASS=$$pass/$(words $(NOMEM_AW_W_ISA))$${bad:+ FAIL:$$bad}"; \
			[ -z "$$bad" ] || fail=1; \
		done; \
	done; \
	[ $$fail = 0 ] || { echo "nomem-aw-w-isa-test: FAILED (logs: $(NOMEM_AW_W_DIR)/logs)"; exit 1; }; \
	echo "NOMEM_AW_W_ISA_PASS runs=$$runs"
rva23-config-test:
	python3 test/test_ext_config.py
# Opt-in profile composition; legacy simulator and FPGA defaults are unchanged.
VERI_RVA23_DIR ?= $(BUILD)/Vhtif_rva23s64
.PHONY: rva23-sim
rva23-sim:
	$(MAKE) VERI_FP_DIR=$(VERI_RVA23_DIR) VFLAGS='$(VFLAGS) -DKARU_RVA23S64 -DHTIF_TB_CLINT -DHTIF_TB_EXTIRQ' \
		$(VERI_RVA23_DIR)/Vhtif_tb

# Empirical Zkt/Zvkt operand-class latency check on the shipping profile.
DIEL_DIR = $(BUILD)/Vhtif_diel_ship
DIEL_SRCS = test/fw/htif_start.S test/fw/htif.c test/fw/diel_subj.c
DIEL_CFLAGS = -O2 -mabi=lp64d -mcmodel=medany -ffreestanding -fno-builtin \
	-nostdlib -static -march=rv64gcv_zba_zbb_zbs_zcb_zicond_zicntr_zvbb_zvkg_zvkned_zvknhb_zvksed_zvksh \
	-Itest/fw -DWITH_ZVK -DWITH_KECCAK '-DKECCAK12="0xa6192077"'
DIEL_SHIP_FLAGS = -DKARU_ICACHE -DKARU_ZVK -DKARU_KECCAK \
	-DKARU_M_MUL_CYCLES=4 -DKARU_M_DIV_CYCLES=64 \
	-DKARU_V_MUL_CYCLES=16 -DKARU_V_DIV_CYCLES=64 \
	-DKARU_V_LANE_PIPE -DKARU_V_CWB_STAGE -DKARU_SMCNTRPMF -DKARU_SSCOFPMF
$(BUILD)/diel_subj.elf: $(DIEL_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(DIEL_CFLAGS) -T flow/fp_subj.ld -o $@ $(DIEL_SRCS)
$(BUILD)/diel_subj.hex: $(BUILD)/diel_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/diel_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/diel_subj.bin > $@
.PHONY: diel-test-ship
diel-test-ship: $(BUILD)/diel_subj.hex
	$(MAKE) rva23-sim VERI_RVA23_DIR=$(DIEL_DIR) VFLAGS='$(VFLAGS) $(DIEL_SHIP_FLAGS)'
	$(DIEL_DIR)/Vhtif_tb +hex=$(BUILD)/diel_subj.hex +tohost=8000 +max_cycles=600000000

# Run the relational AES/SM4 broadcast regression on the exact shipping
# profile as well as the smaller Zvk-only model used by zvk-test.
ZVK_SHIP_DIR = $(BUILD)/Vhtif_rva23s64_smcntrpmf
.PHONY: zvk-test-ship
zvk-test-ship: $(BUILD)/zvk_subj.hex
	$(MAKE) rva23-sim VERI_RVA23_DIR=$(ZVK_SHIP_DIR) VFLAGS='$(VFLAGS) $(DIEL_SHIP_FLAGS)'
	$(ZVK_SHIP_DIR)/Vhtif_tb +hex=$(BUILD)/zvk_subj.hex +tohost=8000 +max_cycles=4000000

mem-stream-test:
	verilator --binary --timing -j 4 -Irtl -Wno-WIDTH -Wno-TIMESCALEMOD -Wno-CASEINCOMPLETE \
		--top-module tb_mem_stream -Mdir $(BUILD)/Vmem_stream \
		rtl/karu_ram_prim.v rtl/karu_mem.v test/tb_mem_stream.sv
	$(BUILD)/Vmem_stream/Vtb_mem_stream
	@for check in 1 2; do \
		if (ulimit -c 0; $(BUILD)/Vmem_stream/Vtb_mem_stream +collision_negative=$$check) > $(BUILD)/mem-collision-$$check.log 2>&1; then exit 1; fi; \
		grep -q 'VMEM request collides with scalar request in idle' $(BUILD)/mem-collision-$$check.log || exit 1; \
	done
.PHONY: axi-bram-burst-test axi-ram-burst-test axi-ddr-hold-test
axi-ram-burst-test:
	verilator --binary --timing -j 4 -Irtl -Wno-WIDTH -Wno-TIMESCALEMOD \
		-DTEST_AXI4_RAM --top-module tb_axi_mem_burst -Mdir $(BUILD)/Vaxi4_ram_burst \
		flow/fpga/karu_axi4_ram.v test/tb_axi_mem_burst.sv
	$(BUILD)/Vaxi4_ram_burst/Vtb_axi_mem_burst
axi-bram-burst-test: axi-ram-burst-test
	verilator --binary --timing -j 4 -Irtl -Wno-WIDTH -Wno-TIMESCALEMOD \
		-Wno-INITIALDLY -Wno-COMBDLY -Wno-MULTIDRIVEN \
		--top-module tb_axi_mem_burst -Mdir $(BUILD)/Vaxi_mem_burst \
		flow/fpga/karu_axi_mem.v flow/fpga/karu_ns16550.v \
		flow/fpga/uart_tx.v flow/fpga/uart_rx.v \
		rtl/karu_clint.v rtl/karu_plic.v test/tb_axi_mem_burst.sv
	$(BUILD)/Vaxi_mem_burst/Vtb_axi_mem_burst
axi-ddr-hold-test:
	verilator --binary --timing -j 4 -Irtl -DTEST_DDR_XBAR \
		-Wno-WIDTH -Wno-TIMESCALEMOD -Wno-INITIALDLY -Wno-COMBDLY \
		-Wno-MULTIDRIVEN -Wno-CASEINCOMPLETE -Wno-CMPCONST -Wno-UNOPTFLAT \
		--top-module tb_axi_mem_burst -Mdir $(BUILD)/Vddr_mem_hold \
		test/tb_axi_mem_burst.sv \
		$(filter-out flow/fpga/fpga_ddr_top.v flow/fpga/assert/karu_ddr_xbar_assert.v,$(DDR_RTL))
	$(BUILD)/Vddr_mem_hold/Vtb_axi_mem_burst
$(BUILD)/keccak_bench.elf: test/fw/keccak_bench.c test/fw/htif_start.S test/fw/htif.c flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ test/fw/htif_start.S test/fw/htif.c $<
$(BUILD)/keccak_sponge.elf: test/fw/keccak_sponge.c test/fw/shake_kat.h test/fw/htif_start.S test/fw/htif.c flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ test/fw/htif_start.S test/fw/htif.c $<
$(BUILD)/keccak_bench.hex $(BUILD)/keccak_sponge.hex: %.hex: %.elf
	$(XCHAIN)objcopy -O binary $< $*.bin
	hexdump -v -e '1/8 "%016x\n"' $*.bin > $@

#	---- directed vector-FP test (vfadd/vfmul/.../FMA/cmp, e32 + e64) ----
VFP_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/vfp_subj.c
$(BUILD)/vfp_subj.elf: $(VFP_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(VPERM_CFLAGS) -T flow/fp_subj.ld -o $@ $(VFP_SRCS)
$(BUILD)/vfp_subj.hex: $(BUILD)/vfp_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/vfp_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/vfp_subj.bin > $@
vfp-test:	$(VERI_FP_BIN) $(BUILD)/vfp_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/vfp_subj.hex +tohost=8000 +max_cycles=2000000

#	---- unit test: BRAM-backed VRF (karu_vrf_bram) + passive checker ----
#	Standalone iverilog TB; the karu_vrf_assert checker is wired in and
#	cross-checks every read-back (VRF5b) + polices the access protocol.
#	See doc/architecture.md. (Module/checker also lint-clean under verilator.)
.PHONY: vrf-bram-test
vrf-bram-test:	| $(BUILD)
	iverilog -g2012 -Irtl -o $(BUILD)/vrf_bram_tb \
		test/karu_vrf_bram_tb.v rtl/karu_ram_prim.v rtl/karu_vrf_bram.v rtl/karu_vrf_assert.sv
	$(BUILD)/vrf_bram_tb

#	---- macro-VRF regression aliases ----
#	The flop VRF is DELETED (2026-06-12 collapse): the BRAM macro-VRF +
#	exact byte-enable writeback (the former KARU_VRF_BRAM/KARU_VRF_BWE
#	builds) are now the ONLY datapath, compiled unconditionally. The old
#	A/B targets are kept as thin aliases over the standard verilator build
#	so scripts and habits keep working. See doc/architecture.md.
.PHONY: vrf-bram-core-test bwe-core-test
vrf-bram-core-test bwe-core-test:	$(VERI_BIN) $(BUILD)/vint_subj.hex $(BUILD)/vperm_subj.hex \
					$(BUILD)/vidx_subj.hex $(BUILD)/vfp_subj.hex $(BUILD)/vest_subj.hex
	@fail=0; for t in vint vperm vidx vfp vest; do \
		printf '%-7s ' "$$t"; \
		out=`$(VERI_BIN) +hex=$(BUILD)/$${t}_subj.hex +tohost=8000 +max_cycles=8000000 2>&1`; \
		echo "$$out" | grep -qE "ALL PASS" && ! echo "$$out" | grep -qE "FAIL|TIMEOUT|ASSERT|INV[0-9]" \
			&& echo "PASS" || { echo "FAIL"; fail=1; echo "$$out" | grep -E "FAIL|TIMEOUT|ASSERT|INV[0-9]" | head -3; }; \
	done; exit $$fail

#	==========================================================
#	FPGA target -- VCU118 (xcvu9p-flga2104-2L-e). See doc/fpga.md.
#	==========================================================
#	Make Vivado available in the build environment (see doc/fpga.md), then:
#	    make vcu118-ddr        # synth + place + route -> _build/vcu118_ddr.bit
#	    make prog_vcu118_ddr   # program a connected board over JTAG
#
#	Vivado is always launched from _build so its journals, logs, .Xil state,
#	generated IP/project state, reports, checkpoints, and bitstreams stay out
#	of the repo root. The same firmware that runs on spike (NS16550 console,
#	test/fw/ns16550.c) is baked into the on-chip BRAM as _build/firmware.hex.

#	core RTL minus the sim-only testbench + assertion checker
CORE_RTL =	rtl/karu_ram_prim.v \
			rtl/karu64.v rtl/karu_ifu.v rtl/karu_icache.v rtl/karu_dec.v rtl/karu_rvc64.v \
			rtl/karu_alu.v rtl/karu_bitmanip.v rtl/karu_lsu.v rtl/karu_mem.v rtl/karu_csr.v rtl/karu_trigger.v \
			rtl/karu_regfile.v rtl/karu_m.v rtl/karu_fregfile.v \
			rtl/karu_vrf_bram.v rtl/karu_vrf_bram_wr.v \
			rtl/karu_vlsu_buf.v rtl/karu_vlsu.v rtl/karu_varith.v rtl/karu_vlane.v rtl/karu_vest7.v \
			rtl/zvk/keccak.v rtl/zvk/keccak_round.v \
			rtl/karu_fpu.v rtl/karu_fmul.v rtl/karu_fadd.v rtl/karu_fdiv.v \
			rtl/karu_fsqrt.v rtl/karu_fcvt.v rtl/karu_fmisc.v rtl/karu_ffma.v \
			rtl/karu_fmul_d.v rtl/karu_fadd_d.v rtl/karu_fdiv_d.v \
			rtl/karu_fsqrt_d.v rtl/karu_fcvt_d.v rtl/karu_fcvt_hs.v rtl/karu_fzfa.v rtl/karu_ffma_d.v

FPGA_RTL =	flow/fpga/fpga_top.v flow/fpga/karu_axi_mem.v flow/fpga/karu_ns16550.v \
			rtl/karu_clint.v rtl/karu_plic.v \
			flow/fpga/uart_tx.v flow/fpga/uart_rx.v flow/fpga/reset_ctrl.v

#	==========================================================
#	RTL lint -- verilator --lint-only across the vector on/off configs.
#	`default_nettype none` (rtl/karu_ext.vh) turns any undeclared or
#	ifdef-excluded net into a hard error, so a signal used in a config whose
#	declaration is gated out fails fast. Run BOTH: a bug can hide in the
#	config the sims / -DKARU_NO_V iverilog gate never build (e.g. a karu64
#	forward-ref that only the vector path exercises).
#	    make lint  |  make lint-vec (KARU_EN_V)  |  make lint-novec (KARU_NO_V)
#	==========================================================
LINT_W =	-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE -Wno-BLKANDNBLK \
			-Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-COMBDLY -Wno-CMPCONST -Wno-WIDTHEXPAND \
			-Wno-WIDTHTRUNC -Wno-DECLFILENAME
.PHONY: lint lint-vec lint-novec
lint-vec:
	@echo ">>> lint: vector core (KARU_EN_V, default)"
	verilator --lint-only $(VFLAGS) -Iflow/fpga $(LINT_W) --top-module fpga_top \
		$(FPGA_RTL) $(CORE_RTL)
lint-novec:
	@echo ">>> lint: scalar core (KARU_NO_V)"
	verilator --lint-only $(VFLAGS) -Iflow/fpga $(LINT_W) -DKARU_NO_V --top-module fpga_top \
		$(FPGA_RTL) $(CORE_RTL)
lint: lint-novec lint-vec
	@echo ">>> lint OK: both configs clean"

#	_build/firmware.hex (BRAM image) -- source is FW_HEX (default the NS16550 hello).
#	Override FW_HEX to bake a different image into the BRAM for synth.
FIRMWARE_HEX = $(BUILD)/firmware.hex
FW_HEX ?= $(HELLO_UART_HEX)
.PHONY: firmware.hex
firmware.hex:	$(FIRMWARE_HEX)

$(FIRMWARE_HEX):	$(FW_HEX) | $(BUILD)
	cp $< $@

#	verilator sim of fpga_top: boots _build/firmware.hex from BRAM, prints over
#	the modeled NS16550, stops on the firmware's tohost exit.
FPGA_SIM_DIR =	$(BUILD)/Vfpga
FPGA_SIM_BIN =	$(FPGA_SIM_DIR)/Vfpga_tb

fpga-sim:	$(FPGA_SIM_BIN) $(FIRMWARE_HEX)
	$(FPGA_SIM_BIN) +hex=$(FIRMWARE_HEX) +max_cycles=2000000

$(FPGA_SIM_BIN): $(FPGA_SIM_DIR)/Vfpga_tb.mk
	$(MAKE) -C $(FPGA_SIM_DIR) -f Vfpga_tb.mk

#	==========================================================
#	Directed interrupt test (Phase 4: CLINT + PLIC on fpga_top)
#	==========================================================
#	M-mode bare-metal firmware that arms the CLINT timer (MTIP) and the
#	PLIC/NS16550 external line (MEIP), driven on the verilator fpga_top sim.
#	The UART RX byte 'K' is injected via +uart_in. PASS = HTIF exit 0.
IRQ_TEST_SRCS =	test/fw/htif_start.S test/fw/irq_trap.S test/fw/ns16550.c test/fw/irq_test.c

#	-march override: the directed test uses M-mode CSR ops (Zicsr) and a vector
#	FP op (the interrupt-during-vector-op drain subtest), so it needs the full
#	rv64gcv ISA, which the plain rv64ic march of HTIF_CFLAGS does not enable.
$(BUILD)/irq_test.elf:	$(IRQ_TEST_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -march=rv64gcv_zicsr -T flow/spike.ld -o $@ $(IRQ_TEST_SRCS)
	$(XCHAIN)size $@

$(BUILD)/irq_test.hex:	$(BUILD)/irq_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/irq_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/irq_test.bin > $@

$(BUILD)/irq_rx.bin: | $(BUILD)
	printf 'K' > $@

irq-test:	$(FPGA_SIM_BIN) $(BUILD)/irq_test.hex $(BUILD)/irq_rx.bin
	@out=`$(FPGA_SIM_BIN) +hex=$(BUILD)/irq_test.hex +uart_in=$(BUILD)/irq_rx.bin \
		+tohost=1000 +max_cycles=2000000 2>&1`; echo "$$out"; \
	echo "$$out" | grep -q "\[irq-test\] PASS" || { echo "irq-test: FAIL"; exit 1; }; \
	echo "$$out" | grep -q "\[irq-obs\] TEST4: interrupt pending DURING in-flight strided-store VLSU" \
		|| { echo "irq-test: TEST 4 did NOT prove irq-pending-during-VLSU (no [irq-obs])"; exit 1; }; \
	echo "irq-test: PASS (incl. observed irq-pending during in-flight VLSU)"

#	==========================================================
#	DDR4/MIG bridge sim (Phase 4 second half): fpga_ddr_top
#	==========================================================
#	Main memory served through karu_ddr_xbar -> behavioral karu_axi4_ram (the
#	MIG user-AXI stand-in), with CLINT/PLIC/UART as on-chip MMIO. Boots the same
#	firmware through the bridge; `ddr-irq-test` reruns the interrupt suite over
#	the DDR path (exercises imem fetch + dmem load/store + MMIO + IRQs through
#	the merge). Validates the bridge functionally without the board.
DDR_RTL =	flow/fpga/fpga_ddr_top.v flow/fpga/karu_ddr_xbar.v flow/fpga/assert/karu_ddr_xbar_assert.v flow/fpga/karu_axi4_ram.v \
			flow/fpga/karu_boot_mem.v flow/fpga/karu_qspi_mmio.v flow/fpga/karu_ns16550.v \
			rtl/karu_clint.v rtl/karu_plic.v \
			flow/fpga/eth/karu_eth.v flow/fpga/eth/liteeth_core.v \
			flow/fpga/eth/eth_mii_loopback.v flow/fpga/eth/eth_sim_prims.v \
			flow/fpga/uart_tx.v flow/fpga/uart_rx.v flow/fpga/reset_ctrl.v \
			flow/fpga/karu_soft_reset.v flow/fpga/karu_sysmon.v

DDR_SIM_DIR =	$(BUILD)/Vfpga_ddr
DDR_SIM_BIN =	$(DDR_SIM_DIR)/Vfpga_ddr_tb
DDR_DEFINES =	KARU_ICACHE $(KARU_DEFINES)

$(DDR_SIM_BIN): $(DDR_SIM_DIR)/Vfpga_ddr_tb.mk
	$(MAKE) -C $(DDR_SIM_DIR) -f Vfpga_ddr_tb.mk

$(DDR_SIM_DIR)/Vfpga_ddr_tb.mk: flow/fpga/fpga_ddr_tb.v $(DDR_RTL) $(CORE_RTL) flow/fpga_ddr_sim.cpp Makefile
	@mkdir -p $(DDR_SIM_DIR)
	verilator $(VFLAGS) -Iflow/fpga -Mdir $(DDR_SIM_DIR) --cc --exe \
		--top-module fpga_ddr_tb -DSIM_TB $(addprefix -D,$(DDR_DEFINES)) $(DDR_VFLAGS_EXTRA) \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-COMBDLY \
		-Wno-CMPCONST -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		flow/fpga/fpga_ddr_tb.v $(DDR_RTL) $(CORE_RTL) flow/fpga_ddr_sim.cpp

ddr-sim:	$(DDR_SIM_BIN) $(HELLO_UART_HEX)
	$(DDR_SIM_BIN) +hex=$(HELLO_UART_HEX) +tohost=1000 +max_cycles=2000000

ddr-irq-test:	$(DDR_SIM_BIN) $(BUILD)/irq_test.hex $(BUILD)/irq_rx.bin
	@$(DDR_SIM_BIN) +hex=$(BUILD)/irq_test.hex +uart_in=$(BUILD)/irq_rx.bin \
		+tohost=1000 +max_cycles=2000000 > $(BUILD)/ddr-irq-test.log 2>&1; \
	irq_rc=$$?; cat $(BUILD)/ddr-irq-test.log; \
	test $$irq_rc -eq 0 && grep -q '\[irq-test\] PASS' $(BUILD)/ddr-irq-test.log \
		&& ! grep -Eq 'ERROR|FATAL|ASSERT.*FAIL' $(BUILD)/ddr-irq-test.log

#	Software reset through the system-control register at 0x1000_0800
#	(karu_ddr_xbar.v, karu_soft_reset.v); see test/fw/reboot_test.c. The
#	firmware boots twice and checks what the reset must clear and keep. Seven
#	mutants of the bus decode (test/fw/reboot_mutants.txt: name, sed
#	expression, expected failure) must each fail with their own message:
#	  no-privilege      a U-mode access is accepted
#	  any-value         any value written to the register resets
#	  any-width         a write of another width is accepted
#	  any-register      any register of the block resets
#	  no-request        the request never leaves the decode
#	  uart-alias        the UART still repeats through the whole page
#	  uart-write-alias  writes to the block still reach the UART
REBOOT_TEST_SRCS = test/fw/htif_start.S test/fw/irq_trap.S test/fw/ns16550.c test/fw/reboot_test.c
REBOOT_DIR = $(BUILD)/ddr-reboot
REBOOT_IGNORED = a write that must be ignored reset the system
$(BUILD)/reboot_test.elf:	$(REBOOT_TEST_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -march=rv64gcv_zicsr -T flow/spike.ld -o $@ $(REBOOT_TEST_SRCS)

$(BUILD)/reboot_test.hex:	$(BUILD)/reboot_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/reboot_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/reboot_test.bin > $@

.PHONY: ddr-reboot-test
ddr-reboot-test:	$(DDR_SIM_BIN) $(BUILD)/reboot_test.hex
	mkdir -p $(REBOOT_DIR)
	$(DDR_SIM_BIN) +hex=$(BUILD)/reboot_test.hex +tohost=1000 +max_cycles=2000000 > $(REBOOT_DIR)/run.log 2>&1 \
		|| { tail -8 $(REBOOT_DIR)/run.log; exit 1; }
	grep '\[reboot-test\] PASS' $(REBOOT_DIR)/run.log
	! grep -Eq 'ERROR|FATAL|ASSERT' $(REBOOT_DIR)/run.log
	@set -e; while IFS='|' read -r name expr expect; do \
		mkdir -p $(REBOOT_DIR)/$$name; \
		sed -e "$$expr" flow/fpga/karu_ddr_xbar.v > $(REBOOT_DIR)/$$name/karu_ddr_xbar.v; \
		test "$$(diff flow/fpga/karu_ddr_xbar.v $(REBOOT_DIR)/$$name/karu_ddr_xbar.v | grep -c '^>')" = 1 \
			|| { echo "reboot mutant $$name did not apply to exactly one line"; exit 1; }; \
		$(MAKE) --no-print-directory DDR_SIM_DIR=$(REBOOT_DIR)/$$name/obj \
			DDR_RTL='$(subst flow/fpga/karu_ddr_xbar.v,$(REBOOT_DIR)/'$$name'/karu_ddr_xbar.v,$(DDR_RTL))' \
			$(REBOOT_DIR)/$$name/obj/Vfpga_ddr_tb > $(REBOOT_DIR)/$$name/build.log 2>&1 \
			|| { tail -5 $(REBOOT_DIR)/$$name/build.log; exit 1; }; \
		if $(REBOOT_DIR)/$$name/obj/Vfpga_ddr_tb +hex=$(BUILD)/reboot_test.hex +tohost=1000 +max_cycles=2000000 \
			> $(REBOOT_DIR)/$$name/run.log 2>&1 && grep -q '\[reboot-test\] PASS' $(REBOOT_DIR)/$$name/run.log; then \
			echo "reboot mutant $$name NOT detected"; exit 1; fi; \
		grep -q "$$expect" $(REBOOT_DIR)/$$name/run.log \
			|| { echo "reboot mutant $$name failed for another reason:"; tail -4 $(REBOOT_DIR)/$$name/run.log; exit 1; }; \
		echo "detected reboot mutant $$name: $$expect"; \
	done < test/fw/reboot_mutants.txt

#	==========================================================
#	Linux boot sim: OpenSBI -> Linux from the karudeb RV64IMAC flat image.
#	==========================================================
#	Self-contained karu64 harness (flow/fpga/linux_tb.sv, ported from ../ecp5karu):
#	behavioral boot ROM @0x1000 (sets a1=FDT, jumps 0x80000000), CLINT
#	(mtime=cycle counter), karu_plic, NS16550 console (TX -> stdout, RX <- stdin
#	via the linux_tb.cpp DPI getchar -- interactive, NO HTIF), 32 MiB RAM loaded
#	raw from +img. The DTB is loaded separately at FDT_ADDR (0x81c00000, =
#	OpenSBI FW_JUMP_FDT_OFFSET). Built IMAFDC (KARU_NO_V) to match the rv64imac
#	soft-float kernel and keep the build small/fast. Console streams live.
#	Override: KARUDEB_RV64IMAC_IMAGE=<dir> LINUX_IMG=<flat.img>
#	          LINUX_DTB=<board.dtb>
#	          LINUX_MAX_CYCLES=<n>
LINUX_RTL =	rtl/karu_ram_prim.v \
			rtl/karu64.v rtl/karu_ifu.v rtl/karu_icache.v rtl/karu_dec.v rtl/karu_rvc64.v \
			rtl/karu_sv39.v rtl/karu_alu.v rtl/karu_bitmanip.v rtl/karu_lsu.v rtl/karu_mem.v \
			rtl/karu_csr.v rtl/karu_regfile.v rtl/karu_m.v rtl/karu_fregfile.v \
			rtl/karu_fpu.v rtl/karu_fmul.v rtl/karu_fadd.v rtl/karu_fdiv.v \
			rtl/karu_fsqrt.v rtl/karu_fcvt.v rtl/karu_fmisc.v rtl/karu_ffma.v \
			rtl/karu_fmul_d.v rtl/karu_fadd_d.v rtl/karu_fdiv_d.v \
			rtl/karu_fsqrt_d.v rtl/karu_fcvt_d.v rtl/karu_fcvt_hs.v rtl/karu_fzfa.v rtl/karu_ffma_d.v \
			rtl/karu_plic.v rtl/karu_clint.v \
			flow/fpga/eth/karu_eth.v flow/fpga/eth/liteeth_core.v \
			flow/fpga/eth/eth_mii_loopback.v flow/fpga/eth/eth_sim_prims.v \
			flow/fpga/eth/karu_eth_assert.sv flow/fpga/eth/karu_eth_caller_assert.v \
			rtl/karu_plic_assert.sv

LINUX_V_RTL =	$(LINUX_RTL) \
			rtl/karu_assert.sv rtl/karu_vrf_assert.sv \
			rtl/karu_vrf_bram.v rtl/karu_vrf_bram_wr.v \
			rtl/karu_vlsu_buf.v rtl/karu_vlsu.v rtl/karu_varith.v rtl/karu_vlane.v rtl/karu_vest7.v \
			rtl/zvk/keccak.v rtl/zvk/keccak_round.v $(ZVK_RTL)

# Reuse the existing bus master checks against the actual Linux responder;
# only its CPU is held in reset. No Linux/kernel image is needed for this row.
LINUX_AXI_DIR ?= $(BUILD)/Vlinux_axi
LINUX_AXI_BIN = $(LINUX_AXI_DIR)/Vtb_axi_mem_burst
LINUX_AXI_TB ?= flow/fpga/linux_tb.sv
$(LINUX_AXI_BIN): test/tb_axi_mem_burst.sv $(LINUX_AXI_TB) $(LINUX_V_RTL) $(wildcard rtl/*.vh) Makefile
	verilator --binary --timing -j 4 $(VFLAGS) --Mdir $(LINUX_AXI_DIR) \
		--top-module tb_axi_mem_burst -DSIM_TB -DTEST_LINUX_AXI -DKARU_RVA23S64 -DKARU_ASSERT_BIND \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-COMBDLY \
		-Wno-CMPCONST -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		test/tb_axi_mem_burst.sv $(LINUX_AXI_TB) $(LINUX_V_RTL)
.PHONY: linux-axi-test linux-axi-negative-test
linux-axi-test: $(LINUX_AXI_BIN)
	@$(LINUX_AXI_BIN) > $(BUILD)/linux-axi-test.log 2>&1; \
		linux_axi_rc=$$?; cat $(BUILD)/linux-axi-test.log; test $$linux_axi_rc -eq 0
	@grep -q '\[AXI-LINUX\] ALL PASS' $(BUILD)/linux-axi-test.log
	@! grep -Eqi 'FAIL|ERROR|FATAL|ASSERT|TIMEOUT' $(BUILD)/linux-axi-test.log
linux-axi-negative-test:
	python3 test/test_linux_axi_negative.py

LINUX_DIR  =	$(BUILD)/Vlinux
LINUX_BIN  =	$(LINUX_DIR)/Vlinux_tb
LINUX_ASSERT_DIR =	$(BUILD)/Vlinux_assert
LINUX_ASSERT_BIN =	$(LINUX_ASSERT_DIR)/Vlinux_tb
KARUDEB_RV64IMAC_IMAGE ?= $(KARUDEB)/build/karu64-rv64imac-image
LINUX_IMG  ?=	$(KARUDEB_RV64IMAC_IMAGE)/flat.img
LINUX_DTB  ?=	$(KARUDEB_RV64IMAC_IMAGE)/board.dtb
LINUX_MAX_CYCLES ?= 200000000
LINUX_DEFS  ?=							# extra -D flags, e.g. LINUX_DEFS=-DKARU_DBG_TRAP
LINUX_PLUS  ?=							# extra +plusargs, e.g. LINUX_PLUS=+heartbeat=20000000
#	Verilator threading was tried (LINUX_THREADS=4) and made the boot *slower*:
#	the single-issue scalar core has too little fine-grain parallelism, so the
#	per-cycle thread-barrier sync costs more than it saves. Keep the model
#	single-threaded; the speed win is instead from -O3 on the generated model
#	(verilator's default OPT_FAST is -Os, i.e. optimised for size, not speed).
LINUX_THREADS ?= 1
LINUX_VL_OPT ?= -O3

linux-sim:	$(LINUX_BIN)
	$(LINUX_BIN) +img=$(LINUX_IMG) +dtb=$(LINUX_DTB) \
		+max_cycles=$(LINUX_MAX_CYCLES) $(LINUX_PLUS)

#	--- Bare-metal LiteEth loopback smoke (E1 datapath check, no Linux) ---
#	Runs on the linux_tb harness (the eth core is wired in there) as a flat
#	+img loaded at 0x8000_0000 and entered in M-mode -- validates the karu_eth
#	wishbone bridge + liteeth_core + sim MII loopback in seconds, vs a ~25 min
#	Linux boot. (+dtb defaults to board.dtb; the bare-metal code ignores it.)
ETH_LOOPBACK_SRCS = test/fw/htif_start.S test/fw/ns16550.c test/fw/eth_loopback.c
ETH_SIM_MAX_CYCLES ?= 5000000
$(BUILD)/eth_loopback.elf:	$(ETH_LOOPBACK_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -T flow/spike.ld -o $@ $(ETH_LOOPBACK_SRCS)
$(BUILD)/eth_loopback.bin:	$(BUILD)/eth_loopback.elf
	$(XCHAIN)objcopy -O binary $< $@

eth-sim:	$(LINUX_BIN) $(BUILD)/eth_loopback.bin
	$(LINUX_BIN) +img=$(BUILD)/eth_loopback.bin +max_cycles=$(ETH_SIM_MAX_CYCLES) +require_exit=1

#	--- Bare-metal LiteEth loopback for the VCU118 DDR board (monitor `go`) ---
#	Same MAC TX->RX loopback as eth_loopback.c, minus the sim-only SIM_EXIT write
#	(0x2000 is read-only boot ROM on the DDR SoC): prints PASS/FAIL over NS16550
#	and parks. Load to DDR + run from fu-boot: make load_vcu118_ddr
#	KARU_LOAD_BIN=_build/eth_board.bin KARU_LOAD_ADDR=0x80000000 ; (monitor) go 0x80000000.
.PHONY: eth-board-bin
ETH_BOARD_SRCS = test/fw/htif_start.S test/fw/ns16550.c test/fw/eth_board.c
$(BUILD)/eth_board.elf:	$(ETH_BOARD_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -T flow/spike.ld -o $@ $(ETH_BOARD_SRCS)
	$(XCHAIN)size $@
$(BUILD)/eth_board.bin:	$(BUILD)/eth_board.elf
	$(XCHAIN)objcopy -O binary $< $@
eth-board-bin:	$(BUILD)/eth_board.bin

#	--- SGMII datapath HW trial: broadcast TX blaster (frames out the real DP83867) ---
#	For the KARU_ETH_SGMII bitstream: TX-only (no loopback), so a host tcpdump confirms
#	frames crossing the PHY. Load to DDR + `go 0x80000000`.
.PHONY: eth-txblast-bin
ETH_TXBLAST_SRCS = test/fw/htif_start.S test/fw/ns16550.c test/fw/eth_txblast.c
$(BUILD)/eth_txblast.elf:	$(ETH_TXBLAST_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -T flow/spike.ld -o $@ $(ETH_TXBLAST_SRCS)
	$(XCHAIN)size $@
$(BUILD)/eth_txblast.bin:	$(BUILD)/eth_txblast.elf
	$(XCHAIN)objcopy -O binary $< $@
eth-txblast-bin:	$(BUILD)/eth_txblast.bin

#	--- SGMII RX-path proof: bare-metal LiteEth MAC RX dumper (host -> PHY -> MAC -> CPU) ---
#	Proves the receive half (eth_txblast proves TX). Load to DDR + `go 0x80000000`, then
#	`ping 192.168.42.99` from the host (ARP broadcasts) and watch the console dump frames.
.PHONY: eth-rxdump-bin
ETH_RXDUMP_SRCS = test/fw/htif_start.S test/fw/ns16550.c test/fw/eth_rxdump.c
$(BUILD)/eth_rxdump.elf:	$(ETH_RXDUMP_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -T flow/spike.ld -o $@ $(ETH_RXDUMP_SRCS)
	$(XCHAIN)size $@
$(BUILD)/eth_rxdump.bin:	$(BUILD)/eth_rxdump.elf
	$(XCHAIN)objcopy -O binary $< $@
eth-rxdump-bin:	$(BUILD)/eth_rxdump.bin

#	--- CSR-time / CLINT-mtime domain regression (the Linux timer-domain bug) ---
#	Asserts rdtime (CSR 0xC01) and the CLINT mtime (0x0200BFF8) are one counter domain.
#	Load to DDR + `go 0x80000000`; PASS on the EXT_TIME=1 (mtime->rdtime) RTL.
.PHONY: timedom-test-bin
TIMEDOM_SRCS = test/fw/htif_start.S test/fw/ns16550.c test/fw/timedom_test.c
$(BUILD)/timedom_test.elf:	$(TIMEDOM_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -T flow/spike.ld -o $@ $(TIMEDOM_SRCS)
	$(XCHAIN)size $@
$(BUILD)/timedom_test.bin:	$(BUILD)/timedom_test.elf
	$(XCHAIN)objcopy -O binary $< $@
timedom-test-bin:	$(BUILD)/timedom_test.bin

#	--- DP83867 SGMII MDIO-init FSM unit test (E3 front-end, iverilog) ---
#	Behavioral Clause-22 MDIO slave checks the FSM frames every init write
#	(preamble/ST/OP/PHYAD/REGAD/TA/DATA) + the PHY-ID read. Validates the MDIO
#	*mechanism*; the DP83867 register VALUES need datasheet+board confirmation.
mdio-test:	| $(BUILD)
	iverilog -g2012 -Wall -o $(BUILD)/mdio_tb flow/fpga/eth/karu_dp83867_mdio.v flow/fpga/eth/karu_mdio_tb.v
	vvp $(BUILD)/mdio_tb

#	--- U-Boot bring-up sim (Ethernet phase E2a/E2b): OpenSBI -> U-Boot (S-mode) ---
#	Reuses the karudeb shared OpenSBI fw_jump with u-boot.bin placed at the
#	fw_jump payload address instead of the Linux Image, the karudeb DTB, and the
#	linux_tb harness. U-Boot reads the DT, brings up ns16550 + CLINT + LiteEth, and
#	reaches its prompt (`Net: eth0: ethernet@11001000`). flow/build_uboot.sh builds
#	u-boot.bin (clones U-Boot if the directory is absent). The directory carries
#	the release in its name, and the script refuses a tree of another release, so
#	that a tree left from an earlier one is never built under the new name.
UBOOT_REF      ?= v2026.10
export UBOOT_REF
UBOOT_DIR      ?= ../u-boot-$(UBOOT_REF)
UBOOT_BIN      ?= $(UBOOT_DIR)/u-boot.bin
OPENSBI_FWJUMP ?= $(KARUDEB_OPENSBI)
UBOOT_FLAT      = $(BUILD)/uboot_flat.img
#	The generic ../u-flow/boot/u-boot.bin stays INTERACTIVE (BOOTDELAY=-1): the sim
#	targets (uboot-sim/uboot-net-sim) drive U-Boot over stdin. The hands-off
#	auto-netboot variant (BOOTDELAY=2 + a baked bootcmd) is built in a SEPARATE tree
#	(UBOOT_NETBOOT_DIR) by the HW boot-ROM targets and baked as FUBOOT_UBOOT, so it
#	never clobbers this interactive one (which make would not rebuild on its own).
UBOOT_NETBOOT_DIR ?= $(UBOOT_DIR)-netboot
UBOOT_NETBOOT_BIN  = $(UBOOT_NETBOOT_DIR)/u-boot.bin

$(UBOOT_BIN):
	UBOOT_DIR="$(UBOOT_DIR)" CROSS_COMPILE="$(XCHAIN)" flow/build_uboot.sh

#	The netboot U-Boot has no standalone build rule -- the per-target *-rom-{gc,vec}
#	recipes build it (each with its OWN bootcmd) into UBOOT_NETBOOT_DIR before the
#	fuboot-rom-hex sub-make consumes it as FUBOOT_UBOOT. This stub completes the
#	dependency graph (so `make -n` of the ROM targets works and fuboot_blobs.h finds
#	its prereq) and errors clearly if the file is requested without a ROM target
#	having built it. At runtime the recipe always builds it first, so this never fires.
$(UBOOT_NETBOOT_BIN):
	@echo "ERROR: $@ is built by vcu118-ddr-sgmii-rom-{gc,vec} (per-target netboot bootcmd), not directly." >&2; exit 1

$(UBOOT_FLAT):	$(UBOOT_BIN) $(OPENSBI_FWJUMP) | $(BUILD)
	dd if=$(OPENSBI_FWJUMP) of=$@ bs=1M conv=notrunc status=none
	dd if=$(UBOOT_BIN) of=$@ bs=1M seek=2 conv=notrunc status=none

uboot-sim:	$(LINUX_BIN) $(UBOOT_FLAT)
	$(LINUX_BIN) +img=$(UBOOT_FLAT) +dtb=$(LINUX_DTB) \
		+max_cycles=$(LINUX_MAX_CYCLES) $(LINUX_PLUS)

#	--- U-Boot net bring-up (E2c/E2d): DPI host packet backend ---
#	Same harness as uboot-sim, but KARU_ETH_DPI swaps the MII loopback for the
#	host packet backend (flow/fpga/eth/eth_mii_dpi.sv + flow/eth_backend.cpp), so
#	U-Boot's arp/ping/tftp have a responder. Separate binary ($(BUILD)/Vuboot).
#	TFTP_DIR holds the files served to `tftpboot`. The in-process backend is
#	TFTP/ARP/ICMP only; NFS-root Linux needs ETH_TAP=<dev> to reach a host NFS
#	export.
UBOOT_NET_DIR = $(BUILD)/Vuboot
UBOOT_NET_BIN = $(UBOOT_NET_DIR)/Vlinux_tb
UBOOT_NET_V_DIR = $(BUILD)/Vuboot_v
UBOOT_NET_V_BIN = $(UBOOT_NET_V_DIR)/Vlinux_tb
TFTP_DIR     ?= $(BUILD)/tftp
KARUDEB      ?= ../karudeb
KARUDEB_DTB_VARIANT ?= sim
KARUDEB_TFTP_DIR ?= $(BUILD)/tftp-v
VLINUX_MAX_CYCLES ?= 1500000000

$(UBOOT_NET_DIR)/Vlinux_tb.mk: flow/fpga/linux_tb.sv $(LINUX_RTL) flow/fpga/eth/eth_mii_dpi.sv flow/linux_tb.cpp flow/eth_backend.cpp Makefile
	@mkdir -p $(UBOOT_NET_DIR)
	verilator $(VFLAGS) -Mdir $(UBOOT_NET_DIR) --cc --exe \
		--threads $(LINUX_THREADS) -CFLAGS "$(LINUX_VL_OPT)" \
		--top-module linux_tb -DSIM_TB -DKARU_NO_V -DKARU_ETH_DPI $(LINUX_DEFS) \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-COMBDLY \
		-Wno-CMPCONST -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		flow/fpga/linux_tb.sv $(LINUX_RTL) flow/fpga/eth/eth_mii_dpi.sv flow/linux_tb.cpp flow/eth_backend.cpp

#	depend on the C++ too: a backend-only change doesn't rewrite the .mk (verilator
#	sees no RTL change), so list it here to force the sub-make to recompile/relink.
$(UBOOT_NET_BIN): $(UBOOT_NET_DIR)/Vlinux_tb.mk flow/linux_tb.cpp flow/eth_backend.cpp
	$(MAKE) -C $(UBOOT_NET_DIR) -f Vlinux_tb.mk

$(UBOOT_NET_V_DIR)/Vlinux_tb.mk: flow/fpga/linux_tb.sv $(LINUX_V_RTL) flow/fpga/eth/eth_mii_dpi.sv flow/linux_tb.cpp flow/eth_backend.cpp Makefile
	@mkdir -p $(UBOOT_NET_V_DIR)
	verilator $(VFLAGS) -Mdir $(UBOOT_NET_V_DIR) --cc --exe \
		--threads $(LINUX_THREADS) -CFLAGS "$(LINUX_VL_OPT)" \
		--top-module linux_tb -DSIM_TB -DKARU_ETH_DPI $(LINUX_DEFS) \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-COMBDLY \
		-Wno-CMPCONST -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		flow/fpga/linux_tb.sv $(LINUX_V_RTL) flow/fpga/eth/eth_mii_dpi.sv flow/linux_tb.cpp flow/eth_backend.cpp

$(UBOOT_NET_V_BIN): $(UBOOT_NET_V_DIR)/Vlinux_tb.mk flow/linux_tb.cpp flow/eth_backend.cpp
	$(MAKE) -C $(UBOOT_NET_V_DIR) -f Vlinux_tb.mk

.PHONY: karudeb-stage uboot-net-v-sim linux-v-sim linux-v-irfs-sim
karudeb-stage:
	DTB_VARIANT=$(KARUDEB_DTB_VARIANT) OUT_DIR=$(abspath $(KARUDEB_TFTP_DIR)) \
		$(KARUDEB)/scripts/stage-karu64-tftp.sh

#	ETH_TAP=<dev>  : bridge to a host TAP (real host stack) instead of the
#	                 in-process responder (needs a persistent user-owned TAP).
#	ETH_PCAP=<f>   : dump every frame to a pcap for Wireshark.
ETH_TAP  ?=
ETH_PCAP ?=
uboot-net-sim:	$(UBOOT_NET_BIN) $(UBOOT_FLAT)
	@mkdir -p $(TFTP_DIR)
	$(UBOOT_NET_BIN) +img=$(UBOOT_FLAT) +dtb=$(LINUX_DTB) +tftp_dir=$(TFTP_DIR) \
		+eth_verbose $(if $(ETH_TAP),+eth_tap=$(ETH_TAP)) $(if $(ETH_PCAP),+eth_pcap=$(ETH_PCAP)) \
		+max_cycles=$(LINUX_MAX_CYCLES) $(LINUX_PLUS)

uboot-net-v-sim:	karudeb-stage $(UBOOT_NET_V_BIN) $(UBOOT_FLAT)
	$(UBOOT_NET_V_BIN) +img=$(UBOOT_FLAT) +dtb=$(KARUDEB_TFTP_DIR)/board.dtb \
		+tftp_dir=$(KARUDEB_TFTP_DIR) \
		+eth_verbose $(if $(ETH_TAP),+eth_tap=$(ETH_TAP)) $(if $(ETH_PCAP),+eth_pcap=$(ETH_PCAP)) \
		+max_cycles=$(VLINUX_MAX_CYCLES) $(LINUX_PLUS)

#	--- V-enabled direct OpenSBI -> Linux boot (RV64GCV, misa.V=1) ---
#	Like linux-sim but the FULL vector core (NO KARU_NO_V), so the core reports
#	misa.V=1, OpenSBI enables mstatus.VS, and the kernel detects+uses V. Boots
#	the karudeb RV64GCV kernel directly through the shared karudeb OpenSBI fw_jump
#	(entry 0x8000_0000, jumps the kernel at 0x8020_0000, FDT target 0x81c0_0000 ==
#	the harness's hardwired a1) with the karudeb karu64-sim DTB (full V isa
#	string). This kernel is NFS-root (no initramfs): it reaches the V ISA-detection
#	+ vector context init, then blocks at rootfs mount (no network here) -- this
#	target proves OpenSBI/kernel *vector detection*, not userspace. Reaching a
#	busybox shell needs the NFS netboot path (uboot-net-v-sim + ETH_TAP + host NFS).
LINUX_V_DIR   = $(BUILD)/Vlinux_v
LINUX_V_BIN   = $(LINUX_V_DIR)/Vlinux_tb
OPENSBI_FW    ?= $(KARUDEB_OPENSBI)
KARUDEB_VK    ?= $(KARUDEB)/build/linux-riscv64-karu64/arch/riscv/boot/Image
KARUDEB_VDTB  ?= $(KARUDEB)/build/karu64/karu64-sim.dtb
LINUX_V_IMG    = $(BUILD)/flat-v.img
LINUX_V_MAX_CYCLES ?= 300000000

#	flat image: OpenSBI fw_jump @0, kernel Image @0x20_0000.
$(LINUX_V_IMG): $(OPENSBI_FW) $(KARUDEB_VK) | $(BUILD)
	cp $(OPENSBI_FW) $@
	dd if=$(KARUDEB_VK) of=$@ bs=4096 seek=512 conv=notrunc status=none

$(LINUX_V_DIR)/Vlinux_tb.mk: flow/fpga/linux_tb.sv $(LINUX_V_RTL) $(wildcard rtl/*.vh) flow/linux_tb.cpp Makefile
	@mkdir -p $(LINUX_V_DIR)
	verilator $(VFLAGS) -Mdir $(LINUX_V_DIR) --cc --exe \
		--threads $(LINUX_THREADS) -CFLAGS "$(LINUX_VL_OPT)" \
		--top-module linux_tb -DSIM_TB -DKARU_ASSERT_BIND $(LINUX_DEFS) \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-COMBDLY \
		-Wno-CMPCONST -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		flow/fpga/linux_tb.sv $(LINUX_V_RTL) flow/linux_tb.cpp

$(LINUX_V_BIN): $(LINUX_V_DIR)/Vlinux_tb.mk flow/linux_tb.cpp
	$(MAKE) -C $(LINUX_V_DIR) -f Vlinux_tb.mk

linux-v-sim:	$(LINUX_V_BIN) $(LINUX_V_IMG)
	$(LINUX_V_BIN) +img=$(LINUX_V_IMG) +dtb=$(KARUDEB_VDTB) \
		+max_cycles=$(LINUX_V_MAX_CYCLES) $(LINUX_PLUS)

#	--- V-enabled *userspace* boot: busybox initramfs + userspace RVV smoke ---
#	Self-contained (no NFS / no network). flow/virfs_boot.sh assembles a combined
#	initrd (karudeb busybox + the freestanding rv64gcv test/fw/vectest.c via /init) and
#	rebuilds the karudeb karu64 V-kernel with CONFIG_BLK_DEV_INITRD (into a copy,
#	non-destructive to the NFS-root kernel), then boots it directly. Reaches PID1
#	/init -> runs /vectest in U-mode (vsetvli+vle32+vadd.vv+vse32) -> [VECTEST] PASS,
#	proving Linux grants userspace the vector unit. Needs the riscv64-unknown-linux-
#	gnu toolchain (see flow/virfs_boot.sh for path/source overrides).
LINUX_V_IRFS_IMG = $(BUILD)/flat-v-irfs.img
LINUX_V_IRFS_DTB = $(BUILD)/karu64-irfs.dtb
LINUX_V_IRFS_MAX_CYCLES ?= 220000000

$(LINUX_V_IRFS_IMG): flow/virfs_boot.sh flow/virfs_init.sh test/fw/vectest.c $(LINUX_V_BIN)
	flow/virfs_boot.sh

linux-v-irfs-sim:	$(LINUX_V_BIN) $(LINUX_V_IRFS_IMG)
	$(LINUX_V_BIN) +img=$(LINUX_V_IRFS_IMG) +dtb=$(LINUX_V_IRFS_DTB) \
		+max_cycles=$(LINUX_V_IRFS_MAX_CYCLES) +heartbeat=10000000 $(LINUX_PLUS)

linux-assert:	$(LINUX_ASSERT_BIN)
	$(LINUX_ASSERT_BIN) +img=$(LINUX_IMG) +dtb=$(LINUX_DTB) \
		+max_cycles=$(LINUX_MAX_CYCLES) $(LINUX_PLUS)

$(LINUX_BIN): $(LINUX_DIR)/Vlinux_tb.mk
	$(MAKE) -C $(LINUX_DIR) -f Vlinux_tb.mk

$(LINUX_ASSERT_BIN): $(LINUX_ASSERT_DIR)/Vlinux_tb.mk
	$(MAKE) -C $(LINUX_ASSERT_DIR) -f Vlinux_tb.mk

$(LINUX_DIR)/Vlinux_tb.mk: flow/fpga/linux_tb.sv $(LINUX_RTL) flow/linux_tb.cpp Makefile
	@mkdir -p $(LINUX_DIR)
	verilator $(VFLAGS) -Mdir $(LINUX_DIR) --cc --exe \
		--threads $(LINUX_THREADS) -CFLAGS "$(LINUX_VL_OPT)" \
		--top-module linux_tb -DSIM_TB -DKARU_NO_V $(LINUX_DEFS) \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-COMBDLY \
		-Wno-CMPCONST -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		flow/fpga/linux_tb.sv $(LINUX_RTL) flow/linux_tb.cpp

$(LINUX_ASSERT_DIR)/Vlinux_tb.mk: flow/fpga/linux_tb.sv $(LINUX_RTL) rtl/karu_assert.sv flow/linux_tb.cpp Makefile
	@mkdir -p $(LINUX_ASSERT_DIR)
	verilator $(VFLAGS) -Mdir $(LINUX_ASSERT_DIR) --cc --exe \
		--threads $(LINUX_THREADS) -CFLAGS "$(LINUX_VL_OPT)" \
		--top-module linux_tb -DSIM_TB -DKARU_NO_V -DKARU_ASSERT_BIND $(LINUX_DEFS) \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-COMBDLY \
		-Wno-CMPCONST -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		flow/fpga/linux_tb.sv $(LINUX_RTL) rtl/karu_assert.sv flow/linux_tb.cpp

#	== checkpoint/restore + windowed-VCD build of the same bench ==
#	Built --savable --trace with -DLINUX_TRACE in the harness. Boot ONCE to a
#	checkpoint just before "Run /init", then restore+trace the userspace window
#	in seconds. Example (cf. doc/fpga.md):
#	  # 1. boot once, checkpoint a bit before the userspace transition:
#	  $(LINUX_TRACE_BIN) +img=.. +dtb=.. +utrace=1 +save_at=280000000 \
#	      +save_file=_build/initck.bin +max_cycles=310000000
#	  # 2. restore + full VCD + utrace over the transition (seconds):
#	  $(LINUX_TRACE_BIN) +restore=_build/initck.bin +restore_at=280000000 \
#	      +utrace=1 +trace_file=_build/init.vcd +trace_from=280000000 \
#	      +trace_to=305000000 +max_cycles=310000000
LINUX_TRACE_DIR =	$(BUILD)/Vlinux_trace
LINUX_TRACE_BIN =	$(LINUX_TRACE_DIR)/Vlinux_tb
LINUX_TRACE_VECTOR ?= 0
LINUX_TRACE_RTL = $(if $(filter 1,$(LINUX_TRACE_VECTOR)),$(LINUX_V_RTL),$(LINUX_RTL))
LINUX_TRACE_DEFS = $(if $(filter 1,$(LINUX_TRACE_VECTOR)),-DKARU_ASSERT_BIND,-DKARU_NO_V)

linux-trace:	$(LINUX_TRACE_BIN)
	@echo "built $(LINUX_TRACE_BIN) (--savable --trace). Plusargs:"
	@echo "  +save_at=N +save_file=F   |  +restore=F [+restore_at=N] | +stop_at=N"
	@echo "  +trace_file=F +trace_from=A +trace_to=B  |  +utrace=1"

$(LINUX_TRACE_BIN): $(LINUX_TRACE_DIR)/Vlinux_tb.mk flow/linux_tb.cpp
	$(MAKE) -C $(LINUX_TRACE_DIR) -f Vlinux_tb.mk

$(LINUX_TRACE_DIR)/Vlinux_tb.mk: flow/fpga/linux_tb.sv $(LINUX_TRACE_RTL) $(wildcard rtl/*.vh) flow/linux_tb.cpp Makefile
	@mkdir -p $(LINUX_TRACE_DIR)
	verilator $(VFLAGS) -Mdir $(LINUX_TRACE_DIR) --cc --exe --savable --trace \
		--threads $(LINUX_THREADS) -CFLAGS "$(LINUX_VL_OPT)" \
		--top-module linux_tb -DSIM_TB $(LINUX_TRACE_DEFS) $(LINUX_DEFS) \
		-CFLAGS -DLINUX_TRACE \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-COMBDLY \
		-Wno-CMPCONST -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		flow/fpga/linux_tb.sv $(LINUX_TRACE_RTL) flow/linux_tb.cpp

#	KARU_DEFINES (e.g. KARU_NO_F for the IMAC bring-up core) are forwarded as
#	verilator -D flags so the sim matches the synthesized ISA config. Switching
#	config needs a clean rebuild: rm -rf $(FPGA_SIM_DIR).
$(FPGA_SIM_DIR)/Vfpga_tb.mk: flow/fpga/fpga_tb.v $(FPGA_RTL) $(CORE_RTL) flow/fpga_sim.cpp Makefile
	@mkdir -p $(FPGA_SIM_DIR)
	verilator $(VFLAGS) -Iflow/fpga -Mdir $(FPGA_SIM_DIR) --cc --exe \
		--top-module fpga_tb -DSIM_TB $(addprefix -D,$(KARU_DEFINES)) \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-COMBDLY \
		-Wno-CMPCONST -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		flow/fpga/fpga_tb.v $(FPGA_RTL) $(CORE_RTL) flow/fpga_sim.cpp

#	bitstream + program (require the `xilinx` alias to be sourced first)
#	KARU_DEFINES adds flags on top of the karu_cfg.vh defaults. BALANCED-FAST
#	(MUL=4 DIV=64 V_MUL=16 V_DIV=64 => F_FMA=4 D_FMA=53) is now the
#	NO-FLAGS default for synth builds (sim builds default combinational), so this
#	is empty -- only set it to DEPART from balanced: e.g. KARU_NO_V for an IMAFDC
#	bring-up, or KARU_MUL_CYCLES=1 KARU_DIV_CYCLES=1 for the all-combinational
#	max-performance baseline. Structural flags are set per build via KARU_DEFINES.
#	The macro-VRF (BRAM + exact byte-enable writeback) is now UNCONDITIONAL --
#	the flop VRF and the KARU_VRF_BRAM/KARU_VRF_BWE knobs were deleted in the
#	2026-06-12 collapse. So the full vector bitstream is just
#	KARU_DEFINES="KARU_ZVK KARU_KECCAK" (+ optional knobs).
KARU_DEFINES ?=
#	OOM guard: cap Vivado's address space (KB) so a runaway gets killed
#	instead of taking the whole box down via swap-thrash. ~72 GB on an 86 GB
#	host (leaves ~14 GB for the OS + buffers). The FULL-vector synth peaks
#	well above the old 32 GB host's reach, so it is gated to a big box; this
#	default is sized for one. On a 32 GB host, override VIVADO_VMEM_KB=26000000
#	and stick to the KARU_NO_V (IMAFDC) build.
VIVADO_VMEM_KB ?= 72000000
#	Vivado worker threads: fewer = lower peak RAM (and slower). 8 on a 14-core
#	host; Vivado scales poorly past 8 and more threads raise peak RAM.
VIVADO_THREADS ?= 8
#	SYNTH_ONLY=1 -> feasibility pass: stop after synth_design (post-synth util +
#	estimated-route timing + worst paths + .dcp), skip the multi-hour P&R.
SYNTH_ONLY ?=
#	SYNTH_DIRECTIVE -> synth_design -directive (e.g. RuntimeOptimized to skip the
#	slow timing-driven opt for a fast feasibility read). Empty = Vivado default.
SYNTH_DIRECTIVE ?=
#	DDR implementation directive hooks. Empty = Vivado default. These are mainly for
#	the route-dominated VCU118 DDR/MIG closure tail without changing RTL/IP behavior.
KARU_OPT_DIRECTIVE ?=
KARU_PLACE_DIRECTIVE ?=
KARU_PHYS_OPT_DIRECTIVE ?=
KARU_ROUTE_DIRECTIVE ?=
KARU_POST_ROUTE_PHYS_OPT ?=
KARU_DDR4_CUSTOM_2133 ?=
#	KARU_REPORT_TAG -> label for the auto-archived reports under
#	_build/fpga_rpt/ (<tag>__<reportname>). Empty = the tcl falls back to
#	the design top. Override for a specific config, e.g.
#	    make vcu118-ddr KARU_DEFINES="... KARU_ZVK KARU_KECCAK" \
#	                    KARU_REPORT_TAG=zvk_keccak SYNTH_ONLY=1
KARU_REPORT_TAG ?=
VIVADO_REPO_ROOT := $(CURDIR)
VIVADO_BUILD_DIR := $(abspath $(BUILD))
VIVADO_ENV := KARU_REPO_ROOT="$(VIVADO_REPO_ROOT)" KARU_BUILD_DIR="$(VIVADO_BUILD_DIR)"
VIVADO_RUN := cd "$(VIVADO_BUILD_DIR)" && $(VIVADO_ENV)
#	A design with KARU_DBG_AUTH has the authentication key in its island ROM,
#	and so in its three checkpoints and in the bitstream. Vivado then runs
#	with umask 077, and flow/fpga/xcvu9p-ddr-synth.tcl sets those four files
#	to mode 0600 and checks it (KARU_PRIVATE lines). $(1) is the define list.
VIVADO_PRIVATE_UMASK = $(if $(filter KARU_DBG_AUTH,$(1)),umask 077;)
VIVADO_FPGA_SRC := $(VIVADO_REPO_ROOT)/flow/fpga

#	Structural guards against an accidentally inferred runtime divider/modulo.
#	The first target checks the mandatory profile; the second checks the exact
#	FPGA/ASIC shipping composition. The Yosys flow resolves parameters and dead
#	branches before rejecting any live variable-divisor $div/$mod cell.
RVA23_SHIP_SYN_DEFINES = KARU_RVA23S64 KARU_ICACHE KARU_ZVK KARU_KECCAK \
	KARU_M_MUL_CYCLES=4 KARU_M_DIV_CYCLES=64 \
	KARU_V_MUL_CYCLES=16 KARU_V_DIV_CYCLES=64 \
	KARU_V_LANE_PIPE KARU_V_CWB_STAGE KARU_SMCNTRPMF KARU_SSCOFPMF
.PHONY: syn-runtime-div-audit syn-runtime-div-audit-rva23s64
syn-runtime-div-audit: | $(BUILD)
	KARU_DIV_AUDIT_ONLY=1 KARU_DEFINES='KARU_RVA23S64' \
	KARU_NOSHARE=1 KARU_FLATTEN=0 \
	KARU_OUT_DIR='$(abspath $(BUILD))/syn_out/div_audit_rva23s64_min' \
		flow/syn/syn_yosys.sh

syn-runtime-div-audit-rva23s64: | $(BUILD)
	KARU_DIV_AUDIT_ONLY=1 KARU_DEFINES='$(RVA23_SHIP_SYN_DEFINES)' \
	KARU_NOSHARE=1 KARU_FLATTEN=0 \
	KARU_OUT_DIR='$(abspath $(BUILD))/syn_out/div_audit_rva23s64_ship' \
		flow/syn/syn_yosys.sh

#	Out-of-context (per-module) synthesis for diagnostics. Synthesizes ONE
#	module standalone -> its area + logic depth + worst paths, in isolation
#	(small memory/runtime). Pinpoints which vector module owns the wall.
#	    xilinx && make ooc OOC_TOP=karu_varith
#	Knobs: OOC_DEFINES (verilog defines), OOC_PERIOD (clk ns, default 16),
#	SYNTH_DIRECTIVE. Reports: ooc_<mod>_{util,timing,worstpaths}.rpt + .dcp
OOC_TOP     ?= karu_varith
OOC_DEFINES ?= KARU_V_MUL_CYCLES=16 KARU_V_DIV_CYCLES=64
OOC_PERIOD  ?= 16.0
.PHONY: ooc
ooc:	| $(BUILD)
	ulimit -v $(VIVADO_VMEM_KB); \
	$(VIVADO_RUN) KARU_OOC_TOP="$(OOC_TOP)" KARU_DEFINES="$(OOC_DEFINES)" \
		KARU_OOC_PERIOD="$(OOC_PERIOD)" KARU_SYNTH_DIRECTIVE="$(SYNTH_DIRECTIVE)" \
		KARU_REPORT_TAG="$(KARU_REPORT_TAG)" VIVADO_THREADS="$(VIVADO_THREADS)" \
		vivado -mode batch -log ooc_$(OOC_TOP).log -journal ooc_$(OOC_TOP).jou \
			-source "$(VIVADO_FPGA_SRC)/ooc-synth.tcl"

#	==========================================================
#	DDR4 / MIG (VCU118) -- Phase 4 second half. Board-gated: source the
#	`xilinx` alias first (these run Vivado). `elab-ddr` is the no-board
#	RTL-elaboration check of the bridge; `mig-vcu118` generates the DDR4 IP
#	(needs the VCU118 board files, not the board). The full bitstream
#	(vcu118_ddr_top + generated IP via P&R) is the on-hardware step.
#	==========================================================
.PHONY: elab elab-ddr elab-eth mig-vcu118 gen-pcspma vcu118_ddr.bit vcu118-ddr vcu118-ddr-eth vcu118-ddr-sgmii vcu118-ddr-sgmii-taxi vcu118-ddr-sgmii-rom vcu118-ddr-sgmii-rom-gc vcu118-ddr-sgmii-rom-vec vcu118-ddr-ila-writepath vcu118-ddr-eth-probe-75 vcu118-ddr-eth-probe-100 vcu118-program-bundle prog_vcu118_ddr load_vcu118_ddr release_vcu118_ddr flash_payload_mcs flash_data_mcs prog_cfgmem vcu118-fuboot-hex vcu118-fuboot-rom-hex hw-server hw-server-status hw-server-stop

#	JTAG hardware server (localhost:3121) for the prog/load/release flows.
#	The script self-sources the Vivado env, so these need no `xilinx` first.
hw-server:
	flow/hw_server.sh start

hw-server-status:
	flow/hw_server.sh status

hw-server-stop:
	flow/hw_server.sh stop

elab:	$(FIRMWARE_HEX) | $(BUILD)
	$(VIVADO_RUN) KARU_DEFINES="$(KARU_DEFINES)" \
		vivado -mode batch -log elab.log -journal elab.jou \
			-source "$(VIVADO_FPGA_SRC)/elab-check.tcl"

elab-ddr:	$(VCU118_FUBOOT_HEX) | $(BUILD)
	$(VIVADO_RUN) KARU_DEFINES="$(KARU_DEFINES)" \
		vivado -mode batch -log elab_ddr.log -journal elab_ddr.jou \
			-source "$(VIVADO_FPGA_SRC)/elab-check-ddr.tcl"

#	RTL-elaboration check of the Ethernet PHY front-end: karu_eth_phy_fe (the DP83867
#	MDIO management FSM + post-reset auto-start + MDIO IOBUF, as instantiated in
#	vcu118_ddr_top under KARU_ETH_PHY). IP-free; the integrated SGMII PCS/PMA
#	and MAC datapath are covered by the shipping DDR/SGMII build.
elab-eth:	| $(BUILD)
	$(VIVADO_RUN) \
		vivado -mode batch -log elab_eth.log -journal elab_eth.jou \
			-source "$(VIVADO_FPGA_SRC)/elab-check-eth.tcl"

mig-vcu118:	| $(BUILD)
	$(VIVADO_RUN) KARU_DEFINES="$(KARU_DEFINES)" KARU_DDR_HOST_DBG="$(KARU_DDR_HOST_DBG)" \
		KARU_DDR4_CUSTOM_2133="$(KARU_DDR4_CUSTOM_2133)" \
		vivado -mode batch -log mig_vcu118.log -journal mig_vcu118.jou \
			-source "$(VIVADO_FPGA_SRC)/mig_vcu118.tcl"

#	Generate the 1G Ethernet PCS/PMA IP for VCU118 SGMII-over-LVDS.
#	SGMIICLK = the DP83867's 625 MHz output (UG1224 AT22 = PHY1_SGMIICLK_P)
#	=> LvdsRefClk=625; shared-logic-in-core owns the LVDS ref/MMCM/reset. Output:
#	_build/ip/gig_ethernet_pcs_pma_0 (wired when KARU_ETH_SGMII is enabled).
gen-pcspma:	| $(BUILD)
	$(VIVADO_RUN) \
		vivado -mode batch -log gen_pcspma.log -journal gen_pcspma.jou \
			-source "$(VIVADO_FPGA_SRC)/eth/gen_pcspma.tcl"

#	The boot memory image is hashed before the build and tied to the
#	bitstream after it (flow/rom_record.py): the programming bundle and a
#	strap variant's bundle take their manifest and DTB from that file, and
#	check by hash that it is still the one in the bitstream. The record of
#	the previous image stays until a new bitstream has its own: it names its
#	bitstream by hash, so beside a newer bitstream it fails verification
#	instead of vouching for it, and a synthesis-only run, which writes no
#	bitstream, leaves image and record as they were.
VCU118_ROM_RECORD ?= $(BUILD)/vcu118_ddr.rom.json
#	The two steps, on every recipe that runs the image build: the hash of the
#	boot memory image right after it is packed and before Vivado reads it,
#	and the record once Vivado has written a new bitstream (rom_record.py
#	refuses a bitstream that is not newer than the hash, or a ROM that
#	changed since).
VCU118_ROM_HASH_BEFORE = python3 flow/rom_record.py before --rom "$(VCU118_FUBOOT_HEX)" --out "$(BUILD)/vcu118_ddr.rom.before"
VCU118_ROM_RECORD_AFTER = $(if $(SYNTH_ONLY),@echo "synthesis only: no new bitstream and no new ROM record (the previous ones are kept)",python3 flow/rom_record.py write --bit "$(BUILD)/vcu118_ddr.bit" --rom "$(VCU118_FUBOOT_HEX)" --before "$(BUILD)/vcu118_ddr.rom.before" --out "$(VCU118_ROM_RECORD)")
vcu118_ddr.bit:	mig-vcu118 $(VCU118_FUBOOT_HEX) | $(BUILD)
	$(VCU118_ROM_HASH_BEFORE)
	$(call VIVADO_PRIVATE_UMASK,$(KARU_DEFINES)) ulimit -v $(VIVADO_VMEM_KB); \
	$(VIVADO_RUN) KARU_DEFINES="$(KARU_DEFINES)" VIVADO_THREADS="$(VIVADO_THREADS)" \
		KARU_SYNTH_ONLY="$(SYNTH_ONLY)" KARU_SYNTH_DIRECTIVE="$(SYNTH_DIRECTIVE)" \
		KARU_OPT_DIRECTIVE="$(KARU_OPT_DIRECTIVE)" KARU_PLACE_DIRECTIVE="$(KARU_PLACE_DIRECTIVE)" \
		KARU_PHYS_OPT_DIRECTIVE="$(KARU_PHYS_OPT_DIRECTIVE)" KARU_ROUTE_DIRECTIVE="$(KARU_ROUTE_DIRECTIVE)" \
		KARU_POST_ROUTE_PHYS_OPT="$(KARU_POST_ROUTE_PHYS_OPT)" \
		KARU_DDR4_CUSTOM_2133="$(KARU_DDR4_CUSTOM_2133)" \
		KARU_REPORT_TAG="$(KARU_REPORT_TAG)" \
		vivado -mode batch -log vcu118_ddr_synth.log -journal vcu118_ddr_synth.jou \
			-source "$(VIVADO_FPGA_SRC)/xcvu9p-ddr-synth.tcl"
	$(VCU118_ROM_RECORD_AFTER)

#	A second image from the routed design of the last build, different only
#	in soft straps (flow/fpga/karu_softstrap.v): those of the entropy source
#	(the lane seed delivers, the spacing floor, the rings that run outside
#	test mode) and the soft switches of the board top, which are ORed with
#	SW12. Nothing is placed or routed again, so the variant has the
#	rings of the image it comes from, wire for wire. Two bitstreams are
#	written (the checkpoint's own, for comparison, and the variant); the time
#	is that of opening the checkpoint and writing them, not yet measured on a
#	full image.
#	    make vcu118-strap-variant STRAP_KSHIFT=2		# k at least 64
#	    make vcu118-strap-variant STRAP_RINGS=0x3f		# the references on
#	    make vcu118-strap-variant STRAP_SW=1010			# as SW12 on, off, on, off
#	STRAP_LANE 0..3, STRAP_KSHIFT 0..3 (k at least 16 << n), STRAP_RINGS a
#	mask (bit r: ring r; 0..3 the lanes, 4 and 5 the references), STRAP_SW
#	four digits for SW12's positions 1 2 3 4 (1 = on): the variant behaves
#	as the image does with those switches on, whatever SW12 adds. One not
#	given stays as built. The image is $(BUILD)/vcu118_ddr$(STRAP_TAG).bit,
#	mode 0600 like the one it comes from (it holds the same key). The
#	conversion also writes the checkpoint's own bitstream again, and
#	flow/strap_diff.py checks that this is the image (so the checkpoint is
#	the image's design) and that the variant differs from it in the changed
#	straps' look-up tables (whole or half), the check bits of their frames,
#	the CRC words and the file header only; it writes
#	$(BUILD)/vcu118_ddr$(STRAP_TAG).strap.json, which names image,
#	checkpoint, variant and log by their hashes. The variant needs its own
#	authentication record and bundle before it goes to a board
#	(vcu118-strap-bundle).
STRAP_TAG ?= $(if $(STRAP_LANE),-lane$(STRAP_LANE))$(if $(STRAP_KSHIFT),-k$(STRAP_KSHIFT))$(if $(STRAP_RINGS),-rings$(STRAP_RINGS))$(if $(STRAP_SW),-sw$(STRAP_SW))
STRAP_BIT = $(abspath $(BUILD))/vcu118_ddr$(STRAP_TAG).bit
STRAP_LOG = $(abspath $(BUILD))/vcu118_ddr_strap$(STRAP_TAG).log
#	the same files as the bundle names them, relative to the repository
STRAP_BIT_REL = $(BUILD)/vcu118_ddr$(STRAP_TAG).bit
STRAP_RECORD = $(BUILD)/vcu118_ddr$(STRAP_TAG).strap.json
.PHONY: vcu118-strap-variant
vcu118-strap-variant:
	@test -n "$(STRAP_TAG)" || { echo "ERROR: give STRAP_LANE, STRAP_KSHIFT, STRAP_RINGS or STRAP_SW"; exit 1; }
	@test -f "$(abspath $(BUILD))/vcu118_ddr_route.dcp" -a -f "$(abspath $(BUILD))/vcu118_ddr.bit" \
		|| { echo "ERROR: no routed design and image in $(BUILD): build the image first"; exit 1; }
	@rm -f "$(STRAP_RECORD)"
	umask 077; $(VIVADO_RUN) KARU_STRAP_DCP="$(abspath $(BUILD))/vcu118_ddr_route.dcp" KARU_STRAP_OUT="$(STRAP_BIT)" \
		KARU_STRAP_LANE="$(STRAP_LANE)" KARU_STRAP_KSHIFT="$(STRAP_KSHIFT)" KARU_STRAP_RINGS="$(STRAP_RINGS)" \
		KARU_STRAP_SW="$(STRAP_SW)" \
		vivado -mode batch -nojournal -log "$(STRAP_LOG)" -source "$(VIVADO_FPGA_SRC)/strap_variant.tcl"
	@grep '^KARU_STRAP' "$(STRAP_LOG)"
	umask 077; python3 flow/strap_diff.py record --image "$(BUILD)/vcu118_ddr.bit" --base "$(STRAP_BIT).base.bit" \
		--variant "$(STRAP_BIT_REL)" --checkpoint "$(BUILD)/vcu118_ddr_route.dcp" --log "$(STRAP_LOG)" \
		--out "$(STRAP_RECORD)" --remove-base $(if $(wildcard $(VCU118_ROM_RECORD)),--rom-record "$(VCU118_ROM_RECORD)")
	sha256sum "$(STRAP_BIT_REL)"

#	The programming bundle of a strap variant, vcu118_programming$(STRAP_TAG).tgz:
#	the variant's bitstream with its own authentication record and ROM
#	manifest. The island ROM, its flags and the key are those of the image the
#	variant comes from (a strap changes none of them); the record ties them to
#	the variant's hash, and the bundle rule checks it before it adds the key.
#	The manifest and the DTB come from the boot ROM image only after its hash
#	has been checked against the image's ROM record: a ROM packed again since
#	the image was built is refused, whatever its time stamp.
#	The variant's record goes in too, and is checked first: the bundle is
#	only made for a variant that the recorded conversion made from the image
#	that is in $(BUILD) now. Member names are relative, $(BUILD)/..., like
#	the image's bundle. Same STRAP_* variables as vcu118-strap-variant, which
#	must have run. On the board host: KARU_BITFILE=vcu118_ddr$(STRAP_TAG).bit
#	make prog_vcu118_ddr.
.PHONY: vcu118-strap-bundle
vcu118-strap-bundle:
	@test -n "$(STRAP_TAG)" -a -s "$(STRAP_BIT_REL)" -a -s "$(STRAP_RECORD)" \
		|| { echo "ERROR: no variant $(STRAP_BIT_REL) with its record: run vcu118-strap-variant with the same STRAP_* first"; exit 1; }
	@test -e "$(VCU118_AUTH_RECORD)" || { echo "ERROR: no $(VCU118_AUTH_RECORD): the image the variant comes from has no authentication record"; exit 1; }
	python3 flow/strap_diff.py verify --record "$(STRAP_RECORD)" --image "$(BUILD)/vcu118_ddr.bit" --variant "$(STRAP_BIT_REL)"
	python3 flow/auth_record.py verify --record "$(VCU118_AUTH_RECORD)" --bit "$(BUILD)/vcu118_ddr.bit" \
		--rom "$(VCU118_AUTH_ROM_HEX)" --key "$(VCU118_AUTH_KEY)" > /dev/null
	python3 flow/auth_record.py write --bit "$(STRAP_BIT_REL)" --flags $(VCU118_AUTH_ROM_STAMP) \
		--rom $(VCU118_AUTH_ROM_HEX) $(if $(VCU118_AUTH_ROM_ALG),--key $(VCU118_AUTH_KEY)) --out "$(BUILD)/vcu118_auth_record$(STRAP_TAG).json"
	$(MAKE) vcu118-program-bundle VCU118_BIT="$(STRAP_BIT_REL)" VCU118_AUTH_RECORD="$(BUILD)/vcu118_auth_record$(STRAP_TAG).json" \
		VCU118_ROM_MANIFEST="$(BUILD)/vcu118_rom_manifest$(STRAP_TAG).txt" VCU118_PROGRAM_TGZ="$(BUILD)/vcu118_programming$(STRAP_TAG).tgz" \
		VCU118_BUNDLE_EXTRA="$(STRAP_RECORD)" VCU118_ROM_PARENT_BIT="$(BUILD)/vcu118_ddr.bit" VCU118_ROM_RECORD_REQUIRED=1
	@! tar -tzf "$(BUILD)/vcu118_programming$(STRAP_TAG).tgz" | grep -v '^$(BUILD)/' \
		|| { echo "ERROR: a member of the bundle is not under $(BUILD)/"; exit 1; }

#	The switch settings of a board test as strap variants, each with its
#	programming bundle, so that the test programs a variant where it would
#	have set SW12 (dbg/BOARD_TEST_PLAN.md section 3). SW12 then stays all
#	off. The digits are SW12's positions 1 2 3 4:
#	    1010  AUTH with the hold        1000  AUTH without the hold
#	    1100  DISABLED                  0001  OPEN, entropy source off
#	    1011  AUTH with the hold, entropy source off
#	Needs the routed design and the image of the last build, as
#	vcu118-strap-variant does. Each setting opens the checkpoint again.
STRAP_SW_SET ?= 1010 1000 1100 0001 1011
.PHONY: vcu118-switch-variants
vcu118-switch-variants:
	@set -e; for s in $(STRAP_SW_SET); do \
		$(MAKE) vcu118-strap-variant STRAP_SW=$$s STRAP_LANE= STRAP_KSHIFT= STRAP_RINGS= STRAP_TAG=-sw$$s; \
		$(MAKE) vcu118-strap-bundle STRAP_SW=$$s STRAP_LANE= STRAP_KSHIFT= STRAP_RINGS= STRAP_TAG=-sw$$s; \
	done
	@cd "$(BUILD)" && sha256sum $(foreach s,$(STRAP_SW_SET),vcu118_ddr-sw$(s).bit vcu118_programming-sw$(s).tgz)

#	The checks of the strap-variant flow, without Vivado and without an image:
#	flow/strap_diff.py and flow/rom_record.py on generated files with the
#	structure of a VCU118 bitstream, flow/fpga/strap_variant.tcl in tclsh
#	against a model of Vivado's commands (test/test_strap_variant.tcl), and
#	the record steps of every image recipe, in this file's text and in dry
#	runs (test/test_strap_flow.py). Seconds.
.PHONY: strap-flow-test
strap-flow-test: | $(BUILD)
	python3 test/test_strap_flow.py --out $(BUILD)/strap-flow > $(BUILD)/strap-flow-test.log 2>&1 \
		|| { tail -3 $(BUILD)/strap-flow-test.log; exit 1; }
	@grep 'strap flow self-test: PASS' $(BUILD)/strap-flow-test.log

vcu118-ddr:
	$(MAKE) vcu118_ddr.bit KARU_DEFINES="KARU_NO_V" \
		KARU_REPORT_TAG="$(if $(KARU_REPORT_TAG),$(KARU_REPORT_TAG),ddr_novec)"

#	Lean Ethernet-PHY bring-up bitstream: rv64imac (KARU_NO_F drops F/D/V/K -- the
#	leanest core, fastest P&R, smallest area/memory) PLUS the DP83867 MDIO management
#	front-end (KARU_ETH_PHY). Privilege (M/S/U), Sv39 MMU and CLINT/PLIC are NOT
#	ISA-gated, so all Linux/MMU features remain. cpu_clk = MIG/4 = 75 MHz
#	(KARU_DDR_CPU_DIV=4) to MATCH the deployed full-vector config's clock (so the
#	bring-up bit is a faithful analog -- same UART/CLINT divisors, same timing target).
#	Full P&R. On a 32 GB host pass VIVADO_VMEM_KB=26000000 VIVADO_THREADS=4.
vcu118-ddr-eth:
	$(MAKE) vcu118_ddr.bit KARU_DEFINES="KARU_NO_F KARU_ETH_PHY KARU_DDR_CPU_DIV=4" \
		KARU_REPORT_TAG="$(if $(KARU_REPORT_TAG),$(KARU_REPORT_TAG),ddr_imac_eth_75)"

#	Full SGMII Ethernet datapath bitstream (E3 D2b): rv64imac + the DP83867 MDIO
#	front-end + the 1G PCS/PMA (SelectIO/LVDS) + the LiteEth GMII core. KARU_ETH_SGMII
#	requires KARU_ETH_PHY (passed here AND asserted in flow/fpga/xcvu9p-ddr-synth.tcl).
#	Depends on gen-pcspma (the PCS IP). cpu_clk = 75 MHz (matches the deployed config).
#	For the clock/timing verification pass (report_clocks + check_timing, no P&R):
#	    make vcu118-ddr-sgmii SYNTH_ONLY=1
#	On a 32 GB host add VIVADO_VMEM_KB=26000000 VIVADO_THREADS=4.
vcu118-ddr-sgmii: gen-pcspma
	$(MAKE) vcu118_ddr.bit KARU_DEFINES="KARU_NO_F KARU_ETH_PHY KARU_ETH_SGMII KARU_DDR_CPU_DIV=4" \
		SYNTH_ONLY="$(SYNTH_ONLY)" \
		KARU_REPORT_TAG="$(if $(KARU_REPORT_TAG),$(KARU_REPORT_TAG),ddr_imac_sgmii_75)"

#	SGMII bring-up config that WORKS on hardware (2026-06-15): the fpganinja/taxi VCU118
#	DP83867 MDIO init (KARU_ETH_PHY_TAXI_INIT) -- three MMD/extended writes (CFG4
#	0x0031<=0x0070, SGMIICTL1 0x00D3<=0x4000 SGMII clock-out, 10M_SGMII_CFG 0x016F<=0x0015)
#	via REGCR/ADDAR -- plus the AN-fixed PCS constants (configuration_vector[4]=1,
#	an_adv=0xD801). DIFF_TERM_ADV TERM_100 on the RX/SGMIICLK pairs is now ON in
#	flow/fpga/eth/sgmii_pins.xdc (signal-integrity margin; the link was proven to come up WITHOUT
#	it -- that no-term isolation proof bit is banked at _build/imac_sgmii_taxi_LINKED.bit).
vcu118-ddr-sgmii-taxi: gen-pcspma
	$(MAKE) vcu118_ddr.bit KARU_DEFINES="KARU_NO_F KARU_ETH_PHY KARU_ETH_SGMII KARU_ETH_PHY_TAXI_INIT KARU_DDR_CPU_DIV=4" \
		SYNTH_ONLY="$(SYNTH_ONLY)" \
		KARU_REPORT_TAG="$(if $(KARU_REPORT_TAG),$(KARU_REPORT_TAG),ddr_imac_sgmii_75_taxi)"

#	Standalone (U-Boot-in-ROM) SGMII bitstream: identical RTL config to
#	vcu118-ddr-sgmii-taxi, but the 2 MiB boot ROM holds the whole boot chain
#	(fu-boot + OpenSBI + U-Boot + control DTB), so the board netboots Linux with NO
#	JTAG/host stage. Builds the ROM image into _build/vcu118_fuboot.hex then synthesizes
#	directly (bypassing the vcu118_ddr.bit rule so the monitor hex rule cannot clobber
#	the ROM image). DRAM is 2 GiB. On a 32 GB host add VIVADO_VMEM_KB=26000000 VIVADO_THREADS=4.
vcu118-ddr-sgmii-rom: gen-pcspma mig-vcu118 vcu118-fuboot-rom-hex | $(BUILD)
	$(VCU118_ROM_HASH_BEFORE)
	ulimit -v $(VIVADO_VMEM_KB); \
	$(VIVADO_RUN) KARU_DEFINES="KARU_NO_F KARU_ETH_PHY KARU_ETH_SGMII KARU_ETH_PHY_TAXI_INIT KARU_DDR_CPU_DIV=4" \
		VIVADO_THREADS="$(VIVADO_THREADS)" \
		KARU_SYNTH_ONLY="$(SYNTH_ONLY)" KARU_SYNTH_DIRECTIVE="$(SYNTH_DIRECTIVE)" \
		KARU_OPT_DIRECTIVE="$(KARU_OPT_DIRECTIVE)" KARU_PLACE_DIRECTIVE="$(KARU_PLACE_DIRECTIVE)" \
		KARU_PHYS_OPT_DIRECTIVE="$(KARU_PHYS_OPT_DIRECTIVE)" KARU_ROUTE_DIRECTIVE="$(KARU_ROUTE_DIRECTIVE)" \
		KARU_POST_ROUTE_PHYS_OPT="$(KARU_POST_ROUTE_PHYS_OPT)" \
		KARU_DDR4_CUSTOM_2133="$(KARU_DDR4_CUSTOM_2133)" \
		KARU_REPORT_TAG="$(if $(KARU_REPORT_TAG),$(KARU_REPORT_TAG),ddr_imac_sgmii_75_rom)" \
		vivado -mode batch -log vcu118_ddr_synth.log -journal vcu118_ddr_synth.jou \
			-source "$(VIVADO_FPGA_SRC)/xcvu9p-ddr-synth.tcl"
	$(VCU118_ROM_RECORD_AFTER)

#	SCALAR RV64GC standalone (U-Boot-in-ROM) SGMII bitstream at 75 MHz: identical
#	full-Linux infrastructure as vcu118-ddr-sgmii-rom (SGMII Ethernet + 2 MiB
#	U-Boot-in-ROM boot chain + 2 GiB DRAM, scalar RV64GC boot images), but the
#	FULL-SCALAR RV64GC core (IMAFDC -- KARU_NO_V keeps F/D, drops only V/K, so no
#	vector instability) at cpu_clk = MIG/4 = 75 MHz (KARU_DDR_CPU_DIV=4), the
#	proven-stable DDR clock (same target as the deployed vector/IMAC bits). Iterative
#	integer + FP-mantissa mul and integer div (KARU_MUL_CYCLES=4 KARU_DIV_CYCLES=64)
#	keep the multiply/divide cones short for comfortable margin. The RV64GC
#	kernel/DTB match the IMAFDC core and Debian hard-float rootfs. A 100 MHz
#	(KARU_DDR_CPU_DIV=3) trial closed every clock EXCEPT the core cpu_clk, which missed
#	by -0.646 ns on one route-dominated FP-converter cone (cvt_op1_q -> res_reg); MIG
#	300 MHz met +0.198. 75 MHz clears that cone with ~2.6 ns to spare. On a 32 GB host
#	pass VIVADO_VMEM_KB=26000000 VIVADO_THREADS=4 (IMAFDC fits; full-vector does not).
#	Per-profile control DTB for the GC ROM (shared OpenSBI = KARUDEB_OPENSBI, defined
#	in the top fuboot section). Generate the matching netboot bootcmd in karudeb with
#	`make karu64-rv64gc-tftp` (and `make karu64-zvk-tftp` for the vec ROM).
FUBOOT_RV64GC_DTB ?= $(KARUDEB)/build/karu64/karu64-rv64gc-ddr.dtb
#	Auto-netboot bootcmd for the HW boot ROM: read the full inline TFTP+booti netboot
#	one-liner from karudeb's generated PER-DEPLOYMENT file, so the IPs/kernel/dtb/
#	nfsroot live in one place (karudeb) and are not duplicated here. Per-target so a
#	scalar ROM never inherits the vector deployment's kernel/DTB/NFS intent.
#	Absent/empty => U-Boot drops to its prompt (BOOTDELAY=-1, recoverable). The netboot
#	U-Boot is rebuilt in UBOOT_NETBOOT_DIR on every ROM build so it never goes stale.
VCU118_NETBOOT_FILE_GC  ?= $(KARUDEB)/build/karu64/tftp/rv64gc-ddr/uboot-netboot-one-line.txt
#	VEC netboot bootcmd comes from karudeb's generated per-deployment file too (built
#	by `make karu64-zvk-tftp`). Absent/empty => U-Boot drops to its prompt. To freeze a
#	deployment's serverip/ipaddr/nfsroot in-repo instead, override
#	VCU118_NETBOOT_FILE_VEC=flow/boot/vcu118_netboot_vec.txt (a git-tracked example).
VCU118_NETBOOT_FILE_VEC ?= $(KARUDEB)/build/karu64/tftp/zvk-ddr/uboot-netboot-one-line.txt

vcu118-ddr-sgmii-rom-gc: gen-pcspma mig-vcu118 | $(BUILD)
	@if [ -s "$(VCU118_NETBOOT_FILE_GC)" ]; then echo "== ROM U-Boot: baking auto-netboot bootcmd from $(VCU118_NETBOOT_FILE_GC) =="; else echo "== ROM U-Boot: no $(VCU118_NETBOOT_FILE_GC) -- U-Boot will drop to its => prompt =="; fi
	UBOOT_DIR="$(UBOOT_NETBOOT_DIR)" UBOOT_NETBOOT_CMD="$$(cat $(VCU118_NETBOOT_FILE_GC) 2>/dev/null)" CROSS_COMPILE="$(XCHAIN)" flow/build_uboot.sh
	$(MAKE) vcu118-fuboot-rom-hex \
		FUBOOT_UBOOT="$(UBOOT_NETBOOT_BIN)" \
		FUBOOT_OPENSBI="$(KARUDEB_OPENSBI)" \
		FUBOOT_ROM_DTB="$(FUBOOT_RV64GC_DTB)"
	$(VCU118_ROM_HASH_BEFORE)
	ulimit -v $(VIVADO_VMEM_KB); \
	$(VIVADO_RUN) KARU_DEFINES="KARU_NO_V KARU_ETH_PHY KARU_ETH_SGMII KARU_ETH_PHY_TAXI_INIT KARU_DDR_CPU_DIV=4 KARU_MUL_CYCLES=4 KARU_DIV_CYCLES=64" \
		VIVADO_THREADS="$(VIVADO_THREADS)" \
		KARU_SYNTH_ONLY="$(SYNTH_ONLY)" KARU_SYNTH_DIRECTIVE="$(SYNTH_DIRECTIVE)" \
		KARU_OPT_DIRECTIVE="$(KARU_OPT_DIRECTIVE)" KARU_PLACE_DIRECTIVE="$(KARU_PLACE_DIRECTIVE)" \
		KARU_PHYS_OPT_DIRECTIVE="$(KARU_PHYS_OPT_DIRECTIVE)" KARU_ROUTE_DIRECTIVE="$(KARU_ROUTE_DIRECTIVE)" \
		KARU_POST_ROUTE_PHYS_OPT="$(KARU_POST_ROUTE_PHYS_OPT)" \
		KARU_DDR4_CUSTOM_2133="$(KARU_DDR4_CUSTOM_2133)" \
		KARU_REPORT_TAG="$(if $(KARU_REPORT_TAG),$(KARU_REPORT_TAG),ddr_gc_sgmii_75_rom)" \
		vivado -mode batch -log vcu118_ddr_synth.log -journal vcu118_ddr_synth.jou \
			-source "$(VIVADO_FPGA_SRC)/xcvu9p-ddr-synth.tcl"
	$(VCU118_ROM_RECORD_AFTER)

#	FULL-VECTOR standalone (U-Boot-in-ROM) SGMII bitstream: same SGMII + 2 MiB
#	boot-ROM + 2 GiB DRAM as vcu118-ddr-sgmii-rom, but the FULL RV64GCV + Zvk +
#	Keccak core (drop KARU_NO_F; add the Run-10 vector knobs: lane pipe + iterative
#	mul/div). The boot ROM bakes the VECTOR boot chain -- a vector OpenSBI fw_jump +
#	U-Boot + a vector (riscv,isa=...v..zvl256b) 2 GiB control DTB built in ../karudeb
#	(build/karu64/karu64-zvk-ddr.dtb). U-Boot itself is unchanged (scalar S-mode payload runs
#	on the vector core; OpenSBI enables mstatus.VS from misa.V). cpu_clk = 75 MHz.
#	Implementation defaults: place=ExtraTimingOpt / phys_opt=AggressiveExplore /
#	post-route phys_opt. These work with the RAM-backed VPERM buffers and staged
#	lane/writeback paths; timing must be checked on the resulting routed design.
#	The directives, thread count and memory limit remain command-line overrides.
#	Counter-filtering extensions Smcntrpmf (mcyclecfg/minstretcfg) + Sscofpmf
#	(mhpmevent OF/inhibit + scountovf + the LCOFI interrupt) are enabled for the
#	user-only perf counts + sampling story. Both reset permissive/inert (no inhibit,
#	OF/mie[13]=0) so they do not change boot behaviour; the kernel/OpenSBI must still
#	advertise them in the DTB isa string + drive the filters to use them. Smstateen is
#	deliberately NOT enabled here: mstateen0 resets to DENY, which would trap S-mode
#	senvcfg (Supm) unless a stateen-aware OpenSBI opens mstateen0 first.
FUBOOT_VEC_DTB ?= $(KARUDEB)/build/karu64/karu64-zvk-ddr.dtb
VCU118_VEC_EXTRA_DEFINES ?=
vcu118-ddr-sgmii-rom-vec: gen-pcspma mig-vcu118 | $(BUILD)
	@if [ -s "$(VCU118_NETBOOT_FILE_VEC)" ]; then echo "== ROM U-Boot: baking auto-netboot bootcmd from $(VCU118_NETBOOT_FILE_VEC) =="; else echo "== ROM U-Boot: no $(VCU118_NETBOOT_FILE_VEC) -- U-Boot will drop to its => prompt =="; fi
	UBOOT_DIR="$(UBOOT_NETBOOT_DIR)" UBOOT_NETBOOT_CMD="$$(cat $(VCU118_NETBOOT_FILE_VEC) 2>/dev/null)" CROSS_COMPILE="$(XCHAIN)" flow/build_uboot.sh
	$(MAKE) vcu118-fuboot-rom-hex \
		FUBOOT_UBOOT="$(UBOOT_NETBOOT_BIN)" \
		FUBOOT_OPENSBI="$(KARUDEB_OPENSBI)" \
		FUBOOT_ROM_DTB="$(FUBOOT_VEC_DTB)"
	$(VCU118_ROM_HASH_BEFORE)
	$(call VIVADO_PRIVATE_UMASK,$(VCU118_VEC_EXTRA_DEFINES)) ulimit -v $(VIVADO_VMEM_KB); \
	$(VIVADO_RUN) KARU_DEFINES="KARU_ETH_PHY KARU_ETH_SGMII KARU_ETH_PHY_TAXI_INIT KARU_DDR_CPU_DIV=4 KARU_ZVK KARU_KECCAK KARU_V_MUL_CYCLES=16 KARU_V_DIV_CYCLES=64 KARU_V_LANE_PIPE KARU_V_CWB_STAGE KARU_SMCNTRPMF KARU_SSCOFPMF $(VCU118_VEC_EXTRA_DEFINES)" \
		VIVADO_THREADS="$(VIVADO_THREADS)" \
		KARU_SYNTH_ONLY="$(SYNTH_ONLY)" KARU_SYNTH_DIRECTIVE="$(SYNTH_DIRECTIVE)" \
		KARU_OPT_DIRECTIVE="$(KARU_OPT_DIRECTIVE)" KARU_PLACE_DIRECTIVE="$(if $(KARU_PLACE_DIRECTIVE),$(KARU_PLACE_DIRECTIVE),ExtraTimingOpt)" \
		KARU_PHYS_OPT_DIRECTIVE="$(if $(KARU_PHYS_OPT_DIRECTIVE),$(KARU_PHYS_OPT_DIRECTIVE),AggressiveExplore)" KARU_ROUTE_DIRECTIVE="$(KARU_ROUTE_DIRECTIVE)" \
		KARU_POST_ROUTE_PHYS_OPT="$(if $(KARU_POST_ROUTE_PHYS_OPT),$(KARU_POST_ROUTE_PHYS_OPT),1)" KARU_FLOORPLAN="$(KARU_FLOORPLAN)" \
		KARU_DDR4_CUSTOM_2133="$(KARU_DDR4_CUSTOM_2133)" \
		KARU_REPORT_TAG="$(if $(KARU_REPORT_TAG),$(KARU_REPORT_TAG),ddr_vec_sgmii_75_rom)" \
		vivado -mode batch -log vcu118_ddr_synth.log -journal vcu118_ddr_synth.jou \
			-source "$(VIVADO_FPGA_SRC)/xcvu9p-ddr-synth.tcl"
	$(VCU118_ROM_RECORD_AFTER)

# The profile uses the existing board/ROM/75 MHz pipeline, with separately
# staged ISA discovery. It is never selected by the legacy vector target.
FUBOOT_RVA23_DTB ?= $(KARUDEB)/build/karu64/karu64-rva23s64-ddr.dtb
VCU118_NETBOOT_FILE_RVA23 ?= $(KARUDEB)/build/karu64/tftp/rva23s64-ddr/uboot-netboot-one-line.txt
.PHONY: vcu118-ddr-sgmii-rom-rva23s64 rva23-boot-inputs-check
rva23-boot-inputs-check:
	@test -s "$(FUBOOT_RVA23_DTB)" && test -s "$(VCU118_NETBOOT_FILE_RVA23)" || \
		{ echo 'Build/stage the matching karudeb profile first: make -C $(KARUDEB) karu64-rva23s64-tftp'; exit 1; }
	@cmp "$(FUBOOT_RVA23_DTB)" "$(dir $(VCU118_NETBOOT_FILE_RVA23))board.dtb" || \
		{ echo 'ROM and staged TFTP profile DTBs differ'; exit 1; }
	@set -e; profile_isa=$$(fdtget -t s "$(FUBOOT_RVA23_DTB)" /cpus/cpu@0 riscv,isa-extensions); \
		for profile_ext in h smstateen ssstateen sscofpmf sstc svade svinval svnapot svpbmt; do \
			printf '%s\n' "$$profile_isa" | grep -qw "$$profile_ext" || \
			{ echo "Profile DTB lacks $$profile_ext"; exit 1; }; \
		done; \
		image_zkr=$(if $(filter KARU_ZKR,$(VCU118_VEC_EXTRA_DEFINES)),yes,no); dtb_zkr=no; \
		if printf '%s\n' "$$profile_isa" | grep -qw zkr; then dtb_zkr=yes; fi; \
		test "$$image_zkr" = "$$dtb_zkr" || \
			{ echo "Zkr mismatch: image built with KARU_ZKR: $$image_zkr; device tree advertises zkr: $$dtb_zkr ($(FUBOOT_RVA23_DTB))"; exit 1; }
vcu118-ddr-sgmii-rom-rva23s64: rva23-boot-inputs-check
	$(MAKE) vcu118-ddr-sgmii-rom-vec \
		VCU118_VEC_EXTRA_DEFINES='$(VCU118_VEC_EXTRA_DEFINES) KARU_RVA23S64' \
		FUBOOT_VEC_DTB='$(FUBOOT_RVA23_DTB)' VCU118_NETBOOT_FILE_VEC='$(VCU118_NETBOOT_FILE_RVA23)' \
		KARU_REPORT_TAG='$(if $(KARU_REPORT_TAG),$(KARU_REPORT_TAG),ddr_rva23s64_sgmii_75_rom)'

#	End-to-end software reboot through the boot chain of the profile image,
#	in simulation: the fu-boot ROM copies OpenSBI, the control DTB and an
#	S-mode payload (in U-Boot's place) to DRAM; OpenSBI starts the payload,
#	which asks for a cold reboot through SBI system reset. OpenSBI's
#	syscon-reboot driver finds the system-control register through the DTB
#	and writes it, the SoC resets, the ROM boots the chain again and the
#	payload finds its marker in DRAM (test/fw/sbi_reboot_payload.S).
#	Negative control: with the reboot node removed from the DTB, OpenSBI must
#	not offer system reset and the payload must report that.
#	The OpenSBI binary and the DTB come from karudeb, so this target is not
#	part of the hashed functional gate. CLINT mtime is run at the clock rate
#	to shorten fu-boot's two-second boot delay.
SBI_REBOOT_DIR = $(BUILD)/sbi-reboot
SBI_REBOOT_SIM = $(SBI_REBOOT_DIR)/obj/Vfpga_ddr_tb
SBI_REBOOT_BOOT_SRCS = $(VCU118_FUBOOT_SRCS) flow/boot/fugzip.h flow/boot/vcu118_fuboot.ld
SBI_REBOOT_RUN = +hex=$(SBI_REBOOT_DIR)/empty.hex +tohost=300000 +max_cycles=80000000

$(SBI_REBOOT_DIR)/payload.bin:	test/fw/sbi_reboot_payload.S
	mkdir -p $(SBI_REBOOT_DIR)
	$(XCHAIN)gcc -march=rv64gc -mabi=lp64d -nostdlib -static -Wl,-Ttext=0x80200000,--no-relax \
		-o $(SBI_REBOOT_DIR)/payload.elf $<
	$(XCHAIN)objcopy -O binary $(SBI_REBOOT_DIR)/payload.elf $@

$(SBI_REBOOT_DIR)/reboot.dtb:	$(FUBOOT_RVA23_DTB)
	mkdir -p $(SBI_REBOOT_DIR)
	cp $< $@
	fdtget -t s $@ /reboot compatible | grep -qx syscon-reboot

$(SBI_REBOOT_DIR)/noreboot.dtb:	$(FUBOOT_RVA23_DTB)
	mkdir -p $(SBI_REBOOT_DIR)
	cp $< $@
	fdtput -r $@ /reboot

#	Boot ROM for the simulation: the same fu-boot sources and ROM layout as
#	the image, built in a private copy so that its blob-size header does not
#	touch flow/boot/.
$(SBI_REBOOT_DIR)/%.rom.hex:	$(SBI_REBOOT_DIR)/%.dtb $(SBI_REBOOT_DIR)/payload.bin $(KARUDEB_OPENSBI) \
		$(SBI_REBOOT_BOOT_SRCS) flow/build_fuboot_rom.sh
	mkdir -p $(SBI_REBOOT_DIR)/boot-$*
	cp $(SBI_REBOOT_BOOT_SRCS) $(SBI_REBOOT_DIR)/boot-$*/
	{ printf '#define FUBOOT_OPENSBI_OFF  %sUL\n' $(FUBOOT_OPENSBI_OFF); \
	  printf '#define FUBOOT_OPENSBI_SIZE %sUL\n' $$(stat -c%s $(KARUDEB_OPENSBI)); \
	  printf '#define FUBOOT_UBOOT_OFF    %sUL\n' $(FUBOOT_UBOOT_OFF); \
	  printf '#define FUBOOT_UBOOT_SIZE   %sUL\n' $$(stat -c%s $(SBI_REBOOT_DIR)/payload.bin); \
	  printf '#define FUBOOT_DTB_OFF      %sUL\n' $(FUBOOT_DTB_OFF); \
	  printf '#define FUBOOT_DTB_SIZE     %sUL\n' $$(stat -c%s $<); } > $(SBI_REBOOT_DIR)/boot-$*/fuboot_blobs.h
	$(XCHAIN)gcc $(VCU118_FUBOOT_CFLAGS) -DFUBOOT_AUTOBOOT -o $(SBI_REBOOT_DIR)/boot-$*/fuboot_rom.elf \
		$(addprefix $(SBI_REBOOT_DIR)/boot-$*/,$(notdir $(VCU118_FUBOOT_SRCS)))
	$(XCHAIN)objcopy -O binary $(SBI_REBOOT_DIR)/boot-$*/fuboot_rom.elf $(SBI_REBOOT_DIR)/boot-$*/fuboot_rom.bin
	flow/build_fuboot_rom.sh $(SBI_REBOOT_DIR)/boot-$*/fuboot_rom.bin \
		$(KARUDEB_OPENSBI) $(FUBOOT_OPENSBI_OFF) \
		$(SBI_REBOOT_DIR)/payload.bin $(FUBOOT_UBOOT_OFF) \
		$< $(FUBOOT_DTB_OFF) $@

.PHONY: sbi-reboot-test sbi-reboot-sim
sbi-reboot-sim:
	$(MAKE) DDR_SIM_DIR=$(SBI_REBOOT_DIR)/obj \
		KARU_DEFINES='$(filter-out KARU_ICACHE,$(RVA23_SHIP_SYN_DEFINES))' \
		DDR_VFLAGS_EXTRA='-GRAM_XADR=25 -GRESET_PC=4096 -GCPU_CLK_HZ=1000000' \
		DDR_RTL='$(DDR_RTL) $(ZVK_RTL)' \
		$(SBI_REBOOT_SIM)

sbi-reboot-test:	sbi-reboot-sim $(SBI_REBOOT_DIR)/reboot.rom.hex $(SBI_REBOOT_DIR)/noreboot.rom.hex
	: > $(SBI_REBOOT_DIR)/empty.hex
	$(SBI_REBOOT_SIM) $(SBI_REBOOT_RUN) +rom=$(SBI_REBOOT_DIR)/reboot.rom.hex > $(SBI_REBOOT_DIR)/run.log 2>&1 \
		|| { tail -12 $(SBI_REBOOT_DIR)/run.log; exit 1; }
	grep '\[sbi-reboot\] PASS' $(SBI_REBOOT_DIR)/run.log
	grep -q '\[HTIF\] exit 0 ' $(SBI_REBOOT_DIR)/run.log
	test "$$(grep -c 'fu-boot: copying boot chain' $(SBI_REBOOT_DIR)/run.log)" = 2
	test "$$(grep -c '^OpenSBI v' $(SBI_REBOOT_DIR)/run.log)" = 2
	! grep -Eq 'ASSERT|FATAL' $(SBI_REBOOT_DIR)/run.log
	@echo "sbi-reboot-test: $$(grep -m1 '^OpenSBI v' $(SBI_REBOOT_DIR)/run.log) booted twice; reset through $$(grep -m1 -i 'Platform Reboot Device' $(SBI_REBOOT_DIR)/run.log | sed 's/ *: */: /')"
	$(SBI_REBOOT_SIM) $(SBI_REBOOT_RUN) +rom=$(SBI_REBOOT_DIR)/noreboot.rom.hex > $(SBI_REBOOT_DIR)/noreboot.log 2>&1; true
	! grep -q '\[sbi-reboot\] PASS' $(SBI_REBOOT_DIR)/noreboot.log
	grep '\[sbi-reboot\] FAIL: OpenSBI does not offer system reset' $(SBI_REBOOT_DIR)/noreboot.log

#	Post-synth write-path ILA insertion. This starts from an existing
#	vcu118_ddr_synth.dcp so the protected board-top RTL does not need edits.
#	Set ILA_IMPL=1 to continue through P&R and emit vcu118_ddr_ila.bit/.ltx.
#	Default is the lean threshold catcher: mig_awaddr/handshake plus context
#	flags, 2 ILA input pipe stages, 1024 samples. Set ILA_PROFILE=full for
#	c_* + data/strobe correlation after threshold capture closes timing.
vcu118-ddr-ila-writepath:	| $(BUILD)
	$(VIVADO_RUN) ILA_IN_DCP="$(if $(ILA_IN_DCP),$(ILA_IN_DCP),vcu118_ddr_synth.dcp)" \
		ILA_OUT_DCP="$(if $(ILA_OUT_DCP),$(ILA_OUT_DCP),vcu118_ddr_ila_synth.dcp)" \
		ILA_DEPTH="$(if $(ILA_DEPTH),$(ILA_DEPTH),1024)" \
		ILA_INPUT_PIPE_STAGES="$(if $(ILA_INPUT_PIPE_STAGES),$(ILA_INPUT_PIPE_STAGES),2)" \
		ILA_PROFILE="$(if $(ILA_PROFILE),$(ILA_PROFILE),threshold)" \
		ILA_MIG_WDATA_BITS="$(if $(ILA_MIG_WDATA_BITS),$(ILA_MIG_WDATA_BITS),64)" \
		ILA_IMPL="$(ILA_IMPL)" \
		vivado -mode batch -log vcu118_ddr_ila_writepath.log -journal vcu118_ddr_ila_writepath.jou \
			-source "$(VIVADO_FPGA_SRC)/ila_writepath_insert.tcl"

#	Ethernet hardware timing probes. These stop after synth by default and archive
#	timing summary plus full expanded worst-path reports under
#	_build/fpga_rpt/<tag>__*. Use DDR_ETH_PROBE_SYNTH_ONLY= to force full P&R.
DDR_ETH_PROBE_SYNTH_ONLY ?= 1
DDR_ETH_PROBE_DIRECTIVE ?= RuntimeOptimized
vcu118-ddr-eth-probe-75:
	$(MAKE) vcu118_ddr.bit \
		KARU_DEFINES="KARU_NO_V KARU_DDR_CPU_DIV=4" \
		SYNTH_ONLY="$(DDR_ETH_PROBE_SYNTH_ONLY)" \
		SYNTH_DIRECTIVE="$(if $(SYNTH_DIRECTIVE),$(SYNTH_DIRECTIVE),$(DDR_ETH_PROBE_DIRECTIVE))" \
		KARU_REPORT_TAG="$(if $(KARU_REPORT_TAG),$(KARU_REPORT_TAG),ddr_eth_75)"

vcu118-ddr-eth-probe-100:
	$(MAKE) vcu118_ddr.bit \
		KARU_DEFINES="KARU_NO_V KARU_DDR_CPU_DIV=3" \
		SYNTH_ONLY="$(DDR_ETH_PROBE_SYNTH_ONLY)" \
		SYNTH_DIRECTIVE="$(if $(SYNTH_DIRECTIVE),$(SYNTH_DIRECTIVE),$(DDR_ETH_PROBE_DIRECTIVE))" \
		KARU_REPORT_TAG="$(if $(KARU_REPORT_TAG),$(KARU_REPORT_TAG),ddr_eth_100)"

#	Transfer bundle for programming an already-built image on another host.
#	The member names retain their _build/... paths. The .ltx debug-probes file
#	is optional, matching prog_vcu118_ddr.tcl; the .bit file is mandatory.
#	For a U-Boot-in-ROM image (2 MiB = 262144 words in vcu118_fuboot.hex) the
#	bundle also carries a manifest and the control DTB, both read back from the
#	packed ROM by flow/rom_manifest.py, so the host that serves the board can
#	check its TFTP/NFS setup against what the bitstream contains. A ROM image
#	newer than the bitstream was repacked after the build and no longer
#	describes it; that is an error rather than a wrong manifest.
VCU118_PROGRAM_TGZ ?= $(BUILD)/vcu118_programming.tgz
#	the bitstream the bundle is for: the image, or a strap variant of it
#	(vcu118-strap-bundle)
VCU118_BIT ?= $(BUILD)/vcu118_ddr.bit
#	further members (a strap variant's record)
VCU118_BUNDLE_EXTRA ?=
#	the bitstream that the boot ROM record names: the image itself, also for a
#	strap variant's bundle, whose ROM is the image's
VCU118_ROM_PARENT_BIT ?= $(BUILD)/vcu118_ddr.bit
VCU118_ROM_MANIFEST ?= $(BUILD)/vcu118_rom_manifest.txt
VCU118_ROM_DTB ?= $(BUILD)/vcu118_rom_board.dtb
vcu118-program-bundle: | $(BUILD)
	@test -s "$(VCU118_BIT)" || { echo "ERROR: $(VCU118_BIT) not found -- build the bitstream first"; exit 1; }
	@set -e; files="$(VCU118_BIT) $(VCU118_BUNDLE_EXTRA)"; \
		if test -s "$(BUILD)/vcu118_ddr.ltx"; then files="$$files $(BUILD)/vcu118_ddr.ltx"; fi; \
		if test -s "$(VCU118_ROM_RECORD)"; then \
			test -s "$(VCU118_FUBOOT_HEX)" || { echo "ERROR: $(VCU118_FUBOOT_HEX) is missing or empty: the bundle would have no ROM manifest and no DTB"; exit 1; }; \
			python3 flow/rom_record.py verify --record "$(VCU118_ROM_RECORD)" --bit "$(VCU118_ROM_PARENT_BIT)" --rom "$(VCU118_FUBOOT_HEX)" || exit 1; \
			files="$$files $(VCU118_ROM_RECORD)"; \
		elif test -n "$(VCU118_ROM_RECORD_REQUIRED)"; then \
			echo "ERROR: no $(VCU118_ROM_RECORD): nothing ties $(VCU118_FUBOOT_HEX) to the image by hash"; exit 1; \
		fi; \
		if test -s "$(VCU118_FUBOOT_HEX)" && test "$$(wc -l < "$(VCU118_FUBOOT_HEX)")" -eq 262144; then \
			if test "$(VCU118_FUBOOT_HEX)" -nt "$(VCU118_BIT)"; then \
				echo "ERROR: $(VCU118_FUBOOT_HEX) is newer than the bitstream -- the ROM was repacked after the build, so it cannot describe this bitstream; rebuild"; exit 1; \
			fi; \
			if ! test -s "$(VCU118_ROM_RECORD)"; then \
				echo "NOTE: no $(VCU118_ROM_RECORD) (an image built before the record existed): the ROM image is tied to the bitstream by its time stamp only"; \
			fi; \
			python3 flow/rom_manifest.py --rom-hex "$(VCU118_FUBOOT_HEX)" --blobs flow/boot/fuboot_blobs.h \
				--bit "$(VCU118_BIT)" --manifest "$(VCU118_ROM_MANIFEST)" --dtb "$(VCU118_ROM_DTB)" \
				--toolchain "$(VCU118_FUBOOT_TOOLCHAIN)" \
				--repo karu64=. --repo karudeb="$(KARUDEB)"; \
			files="$$files $(VCU118_ROM_MANIFEST) $(VCU118_ROM_DTB)"; \
		else \
			echo "NOTE: $(VCU118_FUBOOT_HEX) is not a packed boot ROM -- no ROM manifest or DTB in the bundle"; \
		fi; \
		if test -e "$(VCU118_AUTH_RECORD)"; then \
			auth=$$(python3 flow/auth_record.py verify --record "$(VCU118_AUTH_RECORD)" --bit "$(VCU118_BIT)" \
				--rom "$(VCU118_AUTH_ROM_HEX)" --key "$(VCU118_AUTH_KEY)") || exit 1; \
			files="$$files $(VCU118_AUTH_RECORD)"; \
			if test "$$auth" = key; then \
				files="$$files $(VCU118_AUTH_KEY)"; \
				echo "NOTE: the bundle holds the debug authentication key ($(VCU118_AUTH_KEY)): keep it as private as the bitstream, which holds it too"; \
			fi; \
		else \
			echo "NOTE: no $(VCU118_AUTH_RECORD): no authentication record or key in the bundle"; \
		fi; \
		rm -f "$(VCU118_PROGRAM_TGZ).tmp"; \
		(umask 077; tar --mode=go-rwx -czf "$(VCU118_PROGRAM_TGZ).tmp" $$files); \
		chmod 600 "$(VCU118_PROGRAM_TGZ).tmp"; mv -f "$(VCU118_PROGRAM_TGZ).tmp" "$(VCU118_PROGRAM_TGZ)"; \
		echo "Wrote $(VCU118_PROGRAM_TGZ) (mode 600): $$files"

#	KARU_BITFILE names another bitstream in the build directory, a strap
#	variant for instance; the rule looks for the file it will program.
PROG_BITFILE = $(if $(KARU_BITFILE),$(KARU_BITFILE),vcu118_ddr.bit)
prog_vcu118_ddr:
	@test -f "$(VIVADO_BUILD_DIR)/$(PROG_BITFILE)" || { echo "ERROR: $(VIVADO_BUILD_DIR)/$(PROG_BITFILE) not found -- build the image, or unpack its bundle, first"; exit 1; }
	$(VIVADO_RUN) vivado -nolog -mode batch -source "$(VIVADO_FPGA_SRC)/prog_vcu118_ddr.tcl"

load_vcu118_ddr:	| $(BUILD)
	@test -n "$(KARU_LOAD_BIN)" || { echo "ERROR: set KARU_LOAD_BIN=/path/to/image"; exit 1; }
	$(VIVADO_RUN) KARU_LOAD_BIN="$(KARU_LOAD_BIN)" KARU_LOAD_ADDR="$(KARU_LOAD_ADDR)" KARU_LOAD_MAX="$(KARU_LOAD_MAX)" \
		KARU_LOAD_BURST="$(KARU_LOAD_BURST)" \
		vivado -nolog -mode batch -source "$(VIVADO_FPGA_SRC)/load_vcu118_ddr.tcl"

release_vcu118_ddr:	| $(BUILD)
	$(VIVADO_RUN) vivado -nolog -mode batch -source "$(VIVADO_FPGA_SRC)/release_vcu118_ddr.tcl"

#	Payload-only cfgmem image (no bitstream) + program it. Used to exercise the
#	monitor `flashgz` path: payload must sit in the low 16 MiB (3-byte flash read).
flash_data_mcs:	| $(BUILD)
	@test -n "$(KARU_FLASH_PAYLOAD)" || { echo "ERROR: set KARU_FLASH_PAYLOAD=/path/to/payload"; exit 1; }
	@test -n "$(KARU_FLASH_OFFSET)" || { echo "ERROR: set KARU_FLASH_OFFSET=0x..."; exit 1; }
	@test -n "$(KARU_CFGMEM_SIZE_MB)" || { echo "ERROR: set KARU_CFGMEM_SIZE_MB=<power-of-two MiB>"; exit 1; }
	$(VIVADO_RUN) KARU_FLASH_PAYLOAD="$(KARU_FLASH_PAYLOAD)" KARU_FLASH_OFFSET="$(KARU_FLASH_OFFSET)" \
		KARU_CFGMEM_SIZE_MB="$(KARU_CFGMEM_SIZE_MB)" KARU_FLASH_MCS="$(KARU_FLASH_MCS)" \
		KARU_CFGMEM_INTERFACE="$(KARU_CFGMEM_INTERFACE)" \
		vivado -nolog -mode batch -source "$(VIVADO_FPGA_SRC)/write_vcu118_flash_data.tcl"

prog_cfgmem:	| $(BUILD)
	@test -n "$(KARU_FLASH_MCS)" || { echo "ERROR: set KARU_FLASH_MCS=/path/to/file.mcs"; exit 1; }
	$(VIVADO_RUN) KARU_FLASH_MCS="$(KARU_FLASH_MCS)" KARU_CFGMEM_PART="$(KARU_CFGMEM_PART)" \
		vivado -nolog -mode batch -source "$(VIVADO_FPGA_SRC)/prog_vcu118_cfgmem.tcl"

flash_payload_mcs:	| $(BUILD)
	@test -n "$(KARU_FLASH_PAYLOAD)" || { echo "ERROR: set KARU_FLASH_PAYLOAD=/path/to/payload"; exit 1; }
	@test -n "$(KARU_FLASH_OFFSET)" || { echo "ERROR: set KARU_FLASH_OFFSET=0x..."; exit 1; }
	@test -n "$(KARU_CFGMEM_SIZE_MB)" || { echo "ERROR: set KARU_CFGMEM_SIZE_MB=<power-of-two MiB>"; exit 1; }
	$(VIVADO_RUN) KARU_FLASH_PAYLOAD="$(KARU_FLASH_PAYLOAD)" KARU_FLASH_OFFSET="$(KARU_FLASH_OFFSET)" \
		KARU_CFGMEM_SIZE_MB="$(KARU_CFGMEM_SIZE_MB)" KARU_BITFILE="$(KARU_BITFILE)" \
		KARU_FLASH_MCS="$(KARU_FLASH_MCS)" KARU_CFGMEM_INTERFACE="$(KARU_CFGMEM_INTERFACE)" \
		vivado -nolog -mode batch -source "$(VIVADO_FPGA_SRC)/write_vcu118_flash_payload.tcl"

#	==========================================================
#	Out-of-tree PQC/FN-DSA benchmark harnesses
#	==========================================================
PQC_TOOLS_DIR ?= ../karudeb/tools/pqc

.PHONY: pqc-board-hex pqc-sim-hex fpga-sim-pqc fpga-sim-pqc-reset vcu118-pqc \
		fp-board-hex fp-board-spike vcu118-fp

pqc-board-hex pqc-sim-hex fpga-sim-pqc fpga-sim-pqc-reset vcu118-pqc \
fp-board-hex fp-board-spike vcu118-fp:
	@echo "ERROR: the PQC/FN-DSA board benchmark harnesses moved out of this repo." >&2
	@echo "       Algorithm sources are now under $(PQC_TOOLS_DIR); no in-tree board harness remains." >&2
	@exit 1

#	==========================================================
#	misc
#	==========================================================

$(BUILD):
	mkdir -p $(BUILD)

clean:
	$(RM) -f  hello.elf hello.bin hello.hex karu.log
	$(RM) -f  hello_uart.elf hello_uart.bin hello_uart.hex firmware.hex vcu118_fuboot.hex
	$(RM) -f  vcu118_ddr*.bit vcu118_ddr*.log
	$(RM) -f  vcu118_*.rpt *.dcp
	$(RM) -f  vivado*.jou vivado*.log *.jou *.pb usage_statistics_webtalk.*
	$(RM) -f  hs_err_pid*.log *.backup.log
	$(RM) -f  clockInfo.txt tight_setup_hold_pins.txt
	$(RM) -rf $(BUILD) obj_dir .Xil cong flow/syn/syn_out
	@#	flow/syn/syn_out is the legacy pre-_build location (now _build/syn_out, under $(BUILD))

#	---- Zfa: additional scalar FP (fli/fminm/fmaxm/fleq/fltq/fround/fcvtmod) ----
ZFA_ISA		=	rv64gc_zfa
ZFA_CFLAGS	=	-O2 -Wall -g -mabi=lp64d -march=$(ZFA_ISA) -mcmodel=medany \
				-ffreestanding -fno-builtin -nostdlib -static -Itest/fw
ZFA_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/zfa_subj.c
$(BUILD)/zfa_subj.elf: $(ZFA_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(ZFA_CFLAGS) -T flow/fp_subj.ld -o $@ $(ZFA_SRCS)
$(BUILD)/zfa_subj.hex: $(BUILD)/zfa_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/zfa_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/zfa_subj.bin > $@
zfa-test:	$(VERI_FP_BIN) $(BUILD)/zfa_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/zfa_subj.hex +tohost=8000 +max_cycles=4000000
zfa-test-spike:	$(BUILD)/zfa_subj.elf
	spike --isa=$(ZFA_ISA)_zicntr $(BUILD)/zfa_subj.elf

# Compare the complete result/flags digest, not only the directed anchors.
.PHONY: zfa-test zfa-test-spike zfa-test-all
zfa-test-all: $(VERI_FP_BIN) $(BUILD)/zfa_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/zfa_subj.hex +tohost=8000 +max_cycles=4000000 > $(BUILD)/zfa.log 2>&1
	spike --isa=$(ZFA_ISA)_zicntr $(BUILD)/zfa_subj.elf > $(BUILD)/zfa.spike.log 2>&1
	@cat $(BUILD)/zfa.log $(BUILD)/zfa.spike.log
	@grep -q '\[HTIF\] exit 0 ' $(BUILD)/zfa.log && grep -q '\[ZFA\] ALL PASS' $(BUILD)/zfa.spike.log
	@zfa_dut=$$(sed -n 's/^\[ZFA\] digest=//p' $(BUILD)/zfa.log); \
	 zfa_ref=$$(sed -n 's/^\[ZFA\] digest=//p' $(BUILD)/zfa.spike.log); \
	 test -n "$$zfa_dut" && test "$$zfa_dut" = "$$zfa_ref" && echo 'Zfa result/flags digest matches Spike'

#	---- FMA rs3 hazard test (1W2R FP regfile: port B time-shared for rs3) ----
#	Every producer of an f-register feeds the rs3 of an immediately following
#	FMA (LSU, FPU multi-cycle/immediate, vector vfmv.f.s), plus chains, register
#	aliasing, malformed boxes and FMAs accepted as busy units drain; digest
#	compared with Spike.
#	The karu_assert INV38 group (port-B ownership + shadow-regfile sequencing)
#	is active during the run.
FMAH_ISA	=	rv64gcv_zfhmin
FMAH_CFLAGS	=	-O2 -Wall -g -mabi=lp64d -march=$(FMAH_ISA)_zicntr -mcmodel=medany \
				-ffreestanding -fno-builtin -nostdlib -static -Itest/fw
FMAH_SRCS	=	test/fw/htif_start.S test/fw/htif.c test/fw/fma_hazard_subj.c
$(BUILD)/fma_hazard_subj.elf: $(FMAH_SRCS) flow/fp_subj.ld | $(BUILD)
	$(XCHAIN)gcc $(FMAH_CFLAGS) -T flow/fp_subj.ld -o $@ $(FMAH_SRCS)
$(BUILD)/fma_hazard_subj.hex: $(BUILD)/fma_hazard_subj.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/fma_hazard_subj.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/fma_hazard_subj.bin > $@
.PHONY: fma-hazard-test fma-hazard-test-spike fma-hazard-test-all
fma-hazard-test:	$(VERI_FP_BIN) $(BUILD)/fma_hazard_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/fma_hazard_subj.hex +tohost=8000 +max_cycles=4000000
fma-hazard-test-spike:	$(BUILD)/fma_hazard_subj.elf
	spike --isa=$(FMAH_ISA)_zvl256b_zicntr $(BUILD)/fma_hazard_subj.elf
fma-hazard-test-all: $(VERI_FP_BIN) $(BUILD)/fma_hazard_subj.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/fma_hazard_subj.hex +tohost=8000 +max_cycles=4000000 > $(BUILD)/fma_hazard.log 2>&1
	spike --isa=$(FMAH_ISA)_zvl256b_zicntr $(BUILD)/fma_hazard_subj.elf > $(BUILD)/fma_hazard.spike.log 2>&1
	@cat $(BUILD)/fma_hazard.log
	@grep -q '\[HTIF\] exit 0 ' $(BUILD)/fma_hazard.log && grep -q '\[FMA rs3 hazard\] ALL PASS' $(BUILD)/fma_hazard.spike.log
	@grep '=0x' $(BUILD)/fma_hazard.spike.log > $(BUILD)/fma_hazard.spike.digest; \
	 grep '=0x' $(BUILD)/fma_hazard.log > $(BUILD)/fma_hazard.digest; \
	 diff $(BUILD)/fma_hazard.spike.digest $(BUILD)/fma_hazard.digest \
	 && echo 'FMA rs3 hazard digest matches Spike'

#	---- Supm: pointer masking (Smnpm S-mode + Ssnpm U-mode) ----
$(BUILD)/karu_supm_test.elf: test/karu_supm_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc_ssnpm_smnpm -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_supm_test.S
$(BUILD)/karu_supm_test.hex: $(BUILD)/karu_supm_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_supm_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_supm_test.bin > $@
supm-test:	$(VERI_FP_BIN) $(BUILD)/karu_supm_test.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/karu_supm_test.hex +tohost=1000 +max_cycles=2000000
supm-test-spike:	$(BUILD)/karu_supm_test.elf
	spike --isa=rv64gc_ssnpm_smnpm $(BUILD)/karu_supm_test.elf

#	---- Zihpm/Zicntr counter-enable (mcounteren/scounteren) gating ----
$(BUILD)/karu_zihpm_test.elf: test/karu_zihpm_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc_zicntr_zihpm -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_zihpm_test.S
$(BUILD)/karu_zihpm_test.hex: $(BUILD)/karu_zihpm_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_zihpm_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_zihpm_test.bin > $@
zihpm-test:	$(VERI_FP_BIN) $(BUILD)/karu_zihpm_test.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/karu_zihpm_test.hex +tohost=1000 +max_cycles=2000000
zihpm-test-spike:	$(BUILD)/karu_zihpm_test.elf
	spike --isa=rv64gc_zicntr_zihpm $(BUILD)/karu_zihpm_test.elf

#	---- Zicbom/Zicboz privilege+envcfg gating ----
$(BUILD)/karu_cbogate_test.elf: test/karu_cbogate_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc_zicbom_zicboz -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_cbogate_test.S
$(BUILD)/karu_cbogate_test.hex: $(BUILD)/karu_cbogate_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_cbogate_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_cbogate_test.bin > $@
cbogate-test:	$(VERI_FP_BIN) $(BUILD)/karu_cbogate_test.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/karu_cbogate_test.hex +tohost=1000 +max_cycles=2000000
cbogate-test-spike:	$(BUILD)/karu_cbogate_test.elf
	spike --isa=rv64gc_zicbom_zicboz $(BUILD)/karu_cbogate_test.elf

#	---- mstatus TVM/TW/TSR trap-virtualization ----
$(BUILD)/karu_tvm_test.elf: test/karu_tvm_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc_svinval -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_tvm_test.S
$(BUILD)/karu_tvm_test.hex: $(BUILD)/karu_tvm_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_tvm_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_tvm_test.bin > $@
tvm-test:	$(VERI_FP_BIN) $(BUILD)/karu_tvm_test.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/karu_tvm_test.hex +tohost=1000 +max_cycles=2000000
tvm-test-spike:	$(BUILD)/karu_tvm_test.elf
	spike --isa=rv64gc_svinval $(BUILD)/karu_tvm_test.elf

#	---- Supm pointer masking of vector (VLSU) accesses ----
$(BUILD)/karu_vsupm_test.elf: test/karu_vsupm_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gcv_smnpm_ssnpm -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_vsupm_test.S
$(BUILD)/karu_vsupm_test.hex: $(BUILD)/karu_vsupm_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_vsupm_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_vsupm_test.bin > $@
#	Match the 256-bit VRF in both models. Mask final element addresses after
#	stride/index arithmetic; also check MXR, vstart and precise fault addresses.
vsupm-test:	$(VERI_FP_BIN) $(BUILD)/karu_vsupm_test.hex
	$(VERI_FP_BIN) +hex=$(BUILD)/karu_vsupm_test.hex +tohost=1000 +max_cycles=2000000
vsupm-test-spike:	$(BUILD)/karu_vsupm_test.elf
	spike --isa=rv64gcv_zvl256b_zicclsm_smnpm_ssnpm_svade $(BUILD)/karu_vsupm_test.elf

#	---- Smstateen / Ssstateen state-enable (KARU_SSTATEEN, default-off) ----
#	mstateen0[62]=ENVCFG gates S-mode senvcfg; [63]=SE0 gates S-mode sstateen0.
#	The knob is default-OFF (byte-identical alternates), so the test needs a
#	dedicated -DKARU_SSTATEEN verilator binary (the Vhtif_vpipe precedent).
VERI_STATEEN_DIR	=	$(BUILD)/Vhtif_stateen
VERI_STATEEN_BIN	=	$(VERI_STATEEN_DIR)/Vhtif_tb
$(VERI_STATEEN_BIN): $(VERI_STATEEN_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_STATEEN_DIR) -f Vhtif_tb.mk
$(VERI_STATEEN_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_STATEEN_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 -DKARU_SSTATEEN \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp
#	full build (-DSTATEEN_FULL): mstateen0 WARL + senvcfg(ENVCFG) + sstateen0(SE0).
$(BUILD)/karu_stateen_test.elf: test/karu_stateen_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc -mabi=lp64d -nostdlib -nostartfiles -static -DSTATEEN_FULL \
		-T test/karu_priv_test.ld -o $@ test/karu_stateen_test.S
$(BUILD)/karu_stateen_test.hex: $(BUILD)/karu_stateen_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_stateen_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_stateen_test.bin > $@
#	cross-check subset (no -DSTATEEN_FULL): senvcfg/Smstateen only, so it runs
#	identically on karu64 and spike (bundled spike supports smstateen, not ssstateen).
$(BUILD)/karu_stateen_xchk.elf: test/karu_stateen_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_stateen_test.S
$(BUILD)/karu_stateen_xchk.hex: $(BUILD)/karu_stateen_xchk.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_stateen_xchk.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_stateen_xchk.bin > $@
.PHONY: veri-stateen stateen-test stateen-test-spike
veri-stateen:	$(VERI_STATEEN_BIN)
stateen-test:	$(VERI_STATEEN_BIN) $(BUILD)/karu_stateen_test.hex
	$(VERI_STATEEN_BIN) +hex=$(BUILD)/karu_stateen_test.hex +tohost=1000 +max_cycles=2000000
#	the senvcfg/Smstateen subset must match spike bit-for-bit (run on both); the
#	sstateen0/Ssstateen phases + WARL mask are karu64-only (covered by stateen-test).
stateen-test-spike:	$(VERI_STATEEN_BIN) $(BUILD)/karu_stateen_xchk.hex $(BUILD)/karu_stateen_xchk.elf
	$(VERI_STATEEN_BIN) +hex=$(BUILD)/karu_stateen_xchk.hex +tohost=1000 +max_cycles=2000000
	spike --isa=rv64gc_smstateen_smnpm_ssnpm $(BUILD)/karu_stateen_xchk.elf

#	---- Zkr entropy source (KARU_ZKR, default-off) ----
#	rtl/karu_entropy.v behind the seed CSR, with the FPGA noise source
#	flow/fpga/karu_rosc_rng.v (a behavioural model in simulation).
#	  entropy-test	unit test of karu_entropy with driven symbols, and its
#			one-mechanism mutants (test/entropy_mutants.py); then the health
#			tests against their reference model
#			(test/dbg/board/entropy_health.py) on the same symbols
#			(test/entropy_replay.py), and the model against the criteria
#			of SP 800-90B section 4.5 and the source's failure modes.
#			ENTROPY_DATA=<files of 4-bit symbols> replays board captures
#			too, and ENTROPY_RESTART=<files> restart data, row by row;
#			ENTROPY_LANE=<0..3> is the lane of them that is the source (0)
#	  zkr-test	the seed access table, mseccfg, word delivery and the custom
#			CSRs on the core, with and without H, and with the strap low;
#			then mutants of the access rules in rtl/karu_csr.v
#	  zkr-test-spike	the access table on Spike, as a cross-check
#	  zkr-loop-test	no combinational loop between the CSR file and the
#			entropy block (Yosys), with a control
#	  noise-burst-test	the FPGA entropy source with its burst capture
#			(flow/fpga/karu_noise_burst.v): sampling period, captures and
#			what test mode confines, and one-mechanism mutants
#			(test/noise_burst_mutants.py)
#	  ddr-noise-burst-test	the capture's registers through the DDR SoC:
#			the decode in the system-control block, with its mutants
ZKR_RTL		=	rtl/karu_entropy.v flow/fpga/karu_rosc_rng.v flow/fpga/karu_noise_burst.v flow/fpga/karu_rosc_meter.v \
			flow/fpga/karu_softstrap.v flow/fpga/karu_entropy_src.v
ZKR_SPIKE_ISA	=	rv64gch_zkr
.PHONY: entropy-test zkr-test zkr-test-spike
entropy-test: | $(BUILD)
	mkdir -p $(BUILD)/entropy
	verilator --binary --timing -Wno-fatal --top-module tb_entropy -Mdir $(BUILD)/entropy/obj -o tb \
		test/tb_entropy.sv rtl/karu_entropy.v > $(BUILD)/entropy/build.log 2>&1 || { tail -20 $(BUILD)/entropy/build.log; exit 1; }
	$(BUILD)/entropy/obj/tb > $(BUILD)/entropy/run.log 2>&1 || { tail -5 $(BUILD)/entropy/run.log; exit 1; }
	grep 'entropy test: PASS' $(BUILD)/entropy/run.log
	grep 'first ES16' $(BUILD)/entropy/run.log
	python3 test/entropy_mutants.py --out $(BUILD)/entropy/mut > $(BUILD)/entropy/mutants.log 2>&1 || { cat $(BUILD)/entropy/mutants.log; exit 1; }
	tail -1 $(BUILD)/entropy/mutants.log
	python3 test/entropy_replay.py --out $(BUILD)/entropy/replay $(if $(ENTROPY_LANE),--lane $(ENTROPY_LANE)) $(if $(ENTROPY_DATA),--data $(ENTROPY_DATA)) \
		$(if $(ENTROPY_RESTART),--restart $(ENTROPY_RESTART)) > $(BUILD)/entropy/replay.log 2>&1 || { grep -v '^ok ' $(BUILD)/entropy/replay.log; exit 1; }
	tail -1 $(BUILD)/entropy/replay.log
	python3 test/dbg/board/entropy_health.py criteria > $(BUILD)/entropy/criteria.json || { cat $(BUILD)/entropy/criteria.json; exit 1; }
	grep '"verdict": "PASS"' $(BUILD)/entropy/criteria.json

#	No combinational loop between the CSR file and the entropy block. A CSR
#	set or clear instruction computes the value it writes from the value it
#	reads, so nothing that the entropy block lets the core read may depend
#	combinationally on what the core writes. Simulation does not notice such a
#	loop; Vivado refuses to write a bitstream with it, two hours into a build.
#	Yosys elaborates two wrappers from test/zkr_loop_wrap.v and reports logic
#	loops:
#	  zkr_loop_wrap		karu_csr and karu_entropy connected as in the SoC
#	  zkr_loop_strict	karu_entropy alone, every output fed back into the
#				write strobes, the written value and the acknowledge
#	The control puts back the dependence that the first image build was refused
#	for (a restart, which depends on the written value, suppressing the value
#	read); both wrappers must then report a loop.
.PHONY: zkr-loop-test
ZKR_LOOP_READ = read_verilog -sv -Irtl -DKARU_ZKR -DKARU_H -DKARU_NO_ASSERT rtl/karu_csr.v
ZKR_LOOP_PASS = proc; flatten; opt -fast; check
zkr-loop-test: | $(BUILD)
	mkdir -p $(BUILD)/zkr-loop
	yosys -q -l $(BUILD)/zkr-loop/zkr_loop_wrap.log -p '$(ZKR_LOOP_READ) rtl/karu_entropy.v test/zkr_loop_wrap.v; hierarchy -top zkr_loop_wrap; $(ZKR_LOOP_PASS)' > /dev/null 2>&1
	grep -q 'Executing CHECK pass' $(BUILD)/zkr-loop/zkr_loop_wrap.log
	! grep 'found logic loop' $(BUILD)/zkr-loop/zkr_loop_wrap.log
	yosys -q -l $(BUILD)/zkr-loop/zkr_loop_strict.log -p '$(ZKR_LOOP_READ) rtl/karu_entropy.v test/zkr_loop_wrap.v; hierarchy -top zkr_loop_strict; $(ZKR_LOOP_PASS)' > /dev/null 2>&1
	grep -q 'Executing CHECK pass' $(BUILD)/zkr-loop/zkr_loop_strict.log
	! grep 'found logic loop' $(BUILD)/zkr-loop/zkr_loop_strict.log
	sed 's/!test_q \&\& !fail \&\& !hold;/!test_q \&\& !clear;/' rtl/karu_entropy.v > $(BUILD)/zkr-loop/karu_entropy_mutant.v
	test "$$(diff rtl/karu_entropy.v $(BUILD)/zkr-loop/karu_entropy_mutant.v | grep -c '^>')" = 1
	yosys -q -l $(BUILD)/zkr-loop/zkr_loop_wrap_mutant.log -p '$(ZKR_LOOP_READ) $(BUILD)/zkr-loop/karu_entropy_mutant.v test/zkr_loop_wrap.v; hierarchy -top zkr_loop_wrap; $(ZKR_LOOP_PASS)' > /dev/null 2>&1
	grep -q 'found logic loop' $(BUILD)/zkr-loop/zkr_loop_wrap_mutant.log
	yosys -q -l $(BUILD)/zkr-loop/zkr_loop_strict_mutant.log -p '$(ZKR_LOOP_READ) $(BUILD)/zkr-loop/karu_entropy_mutant.v test/zkr_loop_wrap.v; hierarchy -top zkr_loop_strict; $(ZKR_LOOP_PASS)' > /dev/null 2>&1
	grep -q 'found logic loop' $(BUILD)/zkr-loop/zkr_loop_strict_mutant.log
	@echo 'zkr-loop-test: PASS (no logic loop: karu_csr with karu_entropy, and karu_entropy with its outputs fed back; the control is found by both)'

#	The burst capture of the FPGA entropy source. The bench drives
#	karu_entropy_src (noise model, entropy block, capture block) and records
#	every symbol of the source, so a burst is compared with what the source
#	emitted. The mutants are built without the modules' own assertions.
.PHONY: noise-burst-test
noise-burst-test: | $(BUILD)
	mkdir -p $(BUILD)/noise-burst
	verilator --binary --timing -Wno-fatal --top-module tb_noise_burst -Mdir $(BUILD)/noise-burst/obj -o tb \
		test/tb_noise_burst.sv $(ZKR_RTL) > $(BUILD)/noise-burst/build.log 2>&1 || { tail -20 $(BUILD)/noise-burst/build.log; exit 1; }
	$(BUILD)/noise-burst/obj/tb > $(BUILD)/noise-burst/run.log 2>&1 || { tail -5 $(BUILD)/noise-burst/run.log; exit 1; }
	grep 'noise burst test: PASS' $(BUILD)/noise-burst/run.log
	python3 test/noise_burst_mutants.py --out $(BUILD)/noise-burst/mut > $(BUILD)/noise-burst/mutants.log 2>&1 || { cat $(BUILD)/noise-burst/mutants.log; exit 1; }
	tail -1 $(BUILD)/noise-burst/mutants.log

#	The capture's registers in the SoC: 0x1000_0840 in the system-control
#	block of flow/fpga/karu_ddr_xbar.v, which passes on privileged 64-bit
#	accesses only. The firmware (test/fw/noise_burst_test.c) runs on the DDR
#	simulation top with the entropy source; a capture block of 4096 symbols
#	and a source period of 8 clocks keep the runs short. The mutants of the
#	decode (test/fw/noise_burst_mutants.txt: name, sed expression, expected
#	failure) must each fail with their own message. NB_SIM is also the bench
#	of dbg-getnoise-burst-test (dbg/board.mk).
NB_DIR		=	$(BUILD)/ddr-noise-burst
NB_SIM		=	$(NB_DIR)/obj/Vfpga_ddr_tb
NB_VFLAGS	=	-GZKR_SAMPLE_DIV=8 -GZKR_INTERVAL=1 -GZKR_BURST_LOG2=8
NB_BUILD	=	$(MAKE) --no-print-directory DDR_DEFINES='KARU_ICACHE KARU_ZKR' DDR_VFLAGS_EXTRA='$(NB_VFLAGS)'
NB_TEST_SRCS =	test/fw/htif_start.S test/fw/irq_trap.S test/fw/ns16550.c test/fw/noise_burst_test.c
#	The firmware is larger than 4 KB: its tohost page is one page up.
NB_RUN		=	+hex=$(BUILD)/noise_burst_test.hex +tohost=2000 +max_cycles=4000000
.PHONY: ddr-noise-burst-sim
ddr-noise-burst-sim:
	mkdir -p $(NB_DIR)
	$(NB_BUILD) DDR_SIM_DIR=$(NB_DIR)/obj DDR_RTL='$(DDR_RTL) $(ZKR_RTL)' $(NB_SIM) > $(NB_DIR)/build.log 2>&1 \
		|| { tail -20 $(NB_DIR)/build.log; exit 1; }
#	No unwind tables: with them the Linux-targeting compiler's image runs 24
#	bytes into the tohost page; the bare-metal compiler's image is the same
#	with or without the flags.
$(BUILD)/noise_burst_test.elf:	$(NB_TEST_SRCS) flow/spike.ld | $(BUILD)
	$(XCHAIN)gcc $(HTIF_CFLAGS) -Os -march=rv64gc_zicsr -fno-asynchronous-unwind-tables -fno-unwind-tables \
		-Wl,--defsym=TOHOST_ADDR=0x80002000 -T flow/spike.ld -o $@ $(NB_TEST_SRCS)
$(BUILD)/noise_burst_test.hex:	$(BUILD)/noise_burst_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/noise_burst_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/noise_burst_test.bin > $@

.PHONY: ddr-noise-burst-test
ddr-noise-burst-test:	ddr-noise-burst-sim $(BUILD)/noise_burst_test.hex
	mkdir -p $(NB_DIR)
	$(NB_SIM) $(NB_RUN) > $(NB_DIR)/run.log 2>&1 || { tail -8 $(NB_DIR)/run.log; exit 1; }
	grep '\[noise-burst-test\] PASS' $(NB_DIR)/run.log
	! grep -Eq 'ERROR|FATAL|ASSERT' $(NB_DIR)/run.log
	@set -e; while IFS='|' read -r name expr expect; do \
		mkdir -p $(NB_DIR)/$$name; \
		sed -e "$$expr" flow/fpga/karu_ddr_xbar.v > $(NB_DIR)/$$name/karu_ddr_xbar.v; \
		test "$$(diff flow/fpga/karu_ddr_xbar.v $(NB_DIR)/$$name/karu_ddr_xbar.v | grep -c '^>')" = 1 \
			|| { echo "noise-burst mutant $$name did not apply to exactly one line"; exit 1; }; \
		$(NB_BUILD) DDR_SIM_DIR=$(NB_DIR)/$$name/obj \
			DDR_RTL='$(subst flow/fpga/karu_ddr_xbar.v,$(NB_DIR)/'$$name'/karu_ddr_xbar.v,$(DDR_RTL)) $(ZKR_RTL)' \
			$(NB_DIR)/$$name/obj/Vfpga_ddr_tb > $(NB_DIR)/$$name/build.log 2>&1 \
			|| { tail -5 $(NB_DIR)/$$name/build.log; exit 1; }; \
		if $(NB_DIR)/$$name/obj/Vfpga_ddr_tb $(NB_RUN) > $(NB_DIR)/$$name/run.log 2>&1 \
			&& grep -q '\[noise-burst-test\] PASS' $(NB_DIR)/$$name/run.log; then \
			echo "noise-burst mutant $$name NOT detected"; exit 1; fi; \
		grep -q "$$expect" $(NB_DIR)/$$name/run.log \
			|| { echo "noise-burst mutant $$name failed for another reason:"; tail -4 $(NB_DIR)/$$name/run.log; exit 1; }; \
		echo "detected noise-burst mutant $$name: $$expect"; \
	done < test/fw/noise_burst_mutants.txt

#	The temperature readout (flow/fpga/karu_sysmon.v) against Xilinx's own
#	SYSMONE4 model, in Vivado's simulator: the monitor reads its analog values
#	from test/sysmon_design.txt, and the decoded readout must follow them. The
#	control swaps the temperature and VCCAUX registers and must fail. Needs
#	Vivado (flow/with_vivado.sh), so it is not in make dbg-test; about two
#	minutes.
SYSMON_XSIM_DIR = $(BUILD)/sysmon-xsim
SYSMON_XSIM_RUN = xvlog $(abspath test/tb_sysmon_xsim.v) karu_sysmon.v $$XILINX_VIVADO/data/verilog/src/glbl.v > xvlog.log 2>&1 \
	&& xelab -L unisims_ver tb_sysmon_xsim glbl -s tb > xelab.log 2>&1 && xsim tb -R > xsim.log 2>&1
.PHONY: sysmon-xsim-test
sysmon-xsim-test: | $(BUILD)
	mkdir -p $(SYSMON_XSIM_DIR)/good $(SYSMON_XSIM_DIR)/swapped
	cp test/sysmon_design.txt $(SYSMON_XSIM_DIR)/good/design.txt
	cp test/sysmon_design.txt $(SYSMON_XSIM_DIR)/swapped/design.txt
	cp flow/fpga/karu_sysmon.v $(SYSMON_XSIM_DIR)/good/karu_sysmon.v
	sed 's/A_TEMP = 8.h00, A_VCCINT = 8.h01, A_VCCAUX = 8.h02;/A_TEMP = 8'"'"'h02, A_VCCINT = 8'"'"'h01, A_VCCAUX = 8'"'"'h00;/' \
		flow/fpga/karu_sysmon.v > $(SYSMON_XSIM_DIR)/swapped/karu_sysmon.v
	test "$$(diff flow/fpga/karu_sysmon.v $(SYSMON_XSIM_DIR)/swapped/karu_sysmon.v | grep -c '^>')" = 1
	cd $(SYSMON_XSIM_DIR)/good && $(abspath flow/with_vivado.sh) sh -c '$(SYSMON_XSIM_RUN)'
	grep 'sysmon xsim test: PASS' $(SYSMON_XSIM_DIR)/good/xsim.log
	cd $(SYSMON_XSIM_DIR)/swapped && $(abspath flow/with_vivado.sh) sh -c '$(SYSMON_XSIM_RUN)'
	grep -q 'FAIL sysmon xsim' $(SYSMON_XSIM_DIR)/swapped/xsim.log
	@echo "sysmon-xsim-test: PASS (the readout follows the SYSMONE4 model; the swapped-register control fails)"

#	One HTIF bench per configuration; ZKR_TB_SRC lets the mutant runs swap karu_csr.v.
ZKR_TB_SRC	=	$(HTIF_SRC)
define ZKR_BENCH
$(1)/Vhtif_tb.mk: $$(ZKR_TB_SRC) $$(ZVK_RTL) $$(ZKR_RTL) $$(wildcard rtl/*.vh) flow/sim_tb.cpp Makefile
	@mkdir -p $(1)
	verilator $$(VFLAGS) -Mdir $(1) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 -DKARU_ZKR $(2) \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY -Wno-TIMESCALEMOD -Wno-VARHIDDEN \
		$$(ZKR_TB_SRC) $$(ZVK_RTL) $$(ZKR_RTL) flow/sim_tb.cpp
$(1)/Vhtif_tb: $(1)/Vhtif_tb.mk
	$$(MAKE) -C $(1) -f Vhtif_tb.mk
endef
ZKR_DIR		?=	$(BUILD)/zkr
$(eval $(call ZKR_BENCH,$(ZKR_DIR)/Vhtif,))
$(eval $(call ZKR_BENCH,$(ZKR_DIR)/Vhtif_h,-DKARU_H))
ZKR_TEST_CC	=	$(XCHAIN)gcc -mabi=lp64d -nostdlib -nostartfiles -static -T test/karu_priv_test.ld
$(ZKR_DIR)/%.hex: $(ZKR_DIR)/%.elf
	$(XCHAIN)objcopy -O binary $< $(ZKR_DIR)/$*.bin
	hexdump -v -e '1/8 "%016x\n"' $(ZKR_DIR)/$*.bin > $@
$(ZKR_DIR)/zkr.elf: test/karu_zkr_test.S test/karu_priv_test.ld
	mkdir -p $(ZKR_DIR)
	$(ZKR_TEST_CC) -march=rv64gc -DZKR_TEST_CUSTOM -o $@ test/karu_zkr_test.S
$(ZKR_DIR)/zkr_h.elf: test/karu_zkr_test.S test/karu_priv_test.ld
	mkdir -p $(ZKR_DIR)
	$(ZKR_TEST_CC) -march=rv64gch -DZKR_TEST_CUSTOM -DZKR_TEST_H=1 -o $@ test/karu_zkr_test.S
$(ZKR_DIR)/zkr_off.elf: test/karu_zkr_test.S test/karu_priv_test.ld
	mkdir -p $(ZKR_DIR)
	$(ZKR_TEST_CC) -march=rv64gch -DZKR_TEST_H=1 -DZKR_TEST_STRAP_OFF -o $@ test/karu_zkr_test.S
$(ZKR_DIR)/zkr_xchk.elf: test/karu_zkr_test.S test/karu_priv_test.ld
	mkdir -p $(ZKR_DIR)
	$(ZKR_TEST_CC) -march=rv64gch -DZKR_TEST_H=1 -DZKR_TEST_SPIKE -o $@ test/karu_zkr_test.S
ZKR_RUN		=	+tohost=1000 +max_cycles=6000000
zkr-test: $(ZKR_DIR)/Vhtif/Vhtif_tb $(ZKR_DIR)/Vhtif_h/Vhtif_tb \
		$(ZKR_DIR)/zkr.hex $(ZKR_DIR)/zkr_h.hex $(ZKR_DIR)/zkr_off.hex $(ZKR_DIR)/zkr_xchk.hex
	python3 test/zkr_run.py --dir $(ZKR_DIR)
	python3 test/zkr_mutants.py --out $(ZKR_DIR)/mut
zkr-test-spike: $(ZKR_DIR)/zkr_xchk.elf
	spike --isa=$(ZKR_SPIKE_ISA) $(ZKR_DIR)/zkr_xchk.elf

#	---- Smcntrpmf counter privilege-mode filtering (KARU_SMCNTRPMF, default-off) ----
#	minstretcfg/mcyclecfg MINH/SINH/UINH freeze the fixed counters per privilege.
#	Default-off knob -> dedicated -DKARU_SMCNTRPMF binary (the Vhtif_stateen precedent).
VERI_SMCNTR_DIR	=	$(BUILD)/Vhtif_smcntrpmf
VERI_SMCNTR_BIN	=	$(VERI_SMCNTR_DIR)/Vhtif_tb
$(VERI_SMCNTR_BIN): $(VERI_SMCNTR_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_SMCNTR_DIR) -f Vhtif_tb.mk
$(VERI_SMCNTR_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_SMCNTR_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 -DKARU_SMCNTRPMF \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp
#	full build (-DSMCNTRPMF_FULL): WARL + instret M/S/U + mcycle (karu64-only).
$(BUILD)/karu_smcntrpmf_test.elf: test/karu_smcntrpmf_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc -mabi=lp64d -nostdlib -nostartfiles -static -DSMCNTRPMF_FULL \
		-T test/karu_priv_test.ld -o $@ test/karu_smcntrpmf_test.S
$(BUILD)/karu_smcntrpmf_test.hex: $(BUILD)/karu_smcntrpmf_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_smcntrpmf_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_smcntrpmf_test.bin > $@
#	cross-check subset (no -DSMCNTRPMF_FULL): instret M/S/U filtering -> matches spike.
$(BUILD)/karu_smcntrpmf_xchk.elf: test/karu_smcntrpmf_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_smcntrpmf_test.S
$(BUILD)/karu_smcntrpmf_xchk.hex: $(BUILD)/karu_smcntrpmf_xchk.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_smcntrpmf_xchk.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_smcntrpmf_xchk.bin > $@
.PHONY: veri-smcntrpmf smcntrpmf-test smcntrpmf-test-spike
veri-smcntrpmf:	$(VERI_SMCNTR_BIN)
smcntrpmf-test:	$(VERI_SMCNTR_BIN) $(BUILD)/karu_smcntrpmf_test.hex
	$(VERI_SMCNTR_BIN) +hex=$(BUILD)/karu_smcntrpmf_test.hex +tohost=1000 +max_cycles=2000000
#	the instret M/S/U filtering subset must match spike (run on both); mcycle + the
#	WARL mask are karu64-only (covered by smcntrpmf-test).
smcntrpmf-test-spike:	$(VERI_SMCNTR_BIN) $(BUILD)/karu_smcntrpmf_xchk.hex $(BUILD)/karu_smcntrpmf_xchk.elf
	$(VERI_SMCNTR_BIN) +hex=$(BUILD)/karu_smcntrpmf_xchk.hex +tohost=1000 +max_cycles=2000000
	spike --isa=rv64gc_zicntr_smcntrpmf $(BUILD)/karu_smcntrpmf_xchk.elf
#	NO_S build: SINH(61) gates an unimplemented mode -> must read-only 0 (mask =
#	MINH|UINH = 0x5000...). Dedicated KARU_NO_S + KARU_SMCNTRPMF binary; M-only check.
VERI_SMCNTR_NOS_DIR	=	$(BUILD)/Vhtif_smcntrpmf_nos
VERI_SMCNTR_NOS_BIN	=	$(VERI_SMCNTR_NOS_DIR)/Vhtif_tb
$(VERI_SMCNTR_NOS_BIN): $(VERI_SMCNTR_NOS_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_SMCNTR_NOS_DIR) -f Vhtif_tb.mk
$(VERI_SMCNTR_NOS_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_SMCNTR_NOS_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 -DKARU_SMCNTRPMF -DKARU_NO_S \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp
$(BUILD)/karu_smcntrpmf_nos.elf: test/karu_smcntrpmf_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc -mabi=lp64d -nostdlib -nostartfiles -static -DSMCNTRPMF_NOS \
		-T test/karu_priv_test.ld -o $@ test/karu_smcntrpmf_test.S
$(BUILD)/karu_smcntrpmf_nos.hex: $(BUILD)/karu_smcntrpmf_nos.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_smcntrpmf_nos.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_smcntrpmf_nos.bin > $@
.PHONY: smcntrpmf-nos-test
smcntrpmf-nos-test:	$(VERI_SMCNTR_NOS_BIN) $(BUILD)/karu_smcntrpmf_nos.hex
	$(VERI_SMCNTR_NOS_BIN) +hex=$(BUILD)/karu_smcntrpmf_nos.hex +tohost=1000 +max_cycles=2000000

#	---- Sscofpmf 3a: counter-overflow CSR + LCOFI interrupt (KARU_SSCOFPMF, default-off) ----
#	Software-driven (matches spike): scountovf reflects SW-set OF; LCOFI (mip/mie 13)
#	delivers to M and (delegated) S. Default-off knob -> dedicated -DKARU_SSCOFPMF binary.
VERI_SSCOF_DIR	=	$(BUILD)/Vhtif_sscofpmf
VERI_SSCOF_BIN	=	$(VERI_SSCOF_DIR)/Vhtif_tb
$(VERI_SSCOF_BIN): $(VERI_SSCOF_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_SSCOF_DIR) -f Vhtif_tb.mk
$(VERI_SSCOF_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_SSCOF_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 -DKARU_SSCOFPMF \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp
#	full build (-DSSCOFPMF_FULL): adds the karu64-specific mhpmevent WARL-mask check.
$(BUILD)/karu_sscofpmf_test.elf: test/karu_sscofpmf_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc -mabi=lp64d -nostdlib -nostartfiles -static -DSSCOFPMF_FULL \
		-T test/karu_priv_test.ld -o $@ test/karu_sscofpmf_test.S
$(BUILD)/karu_sscofpmf_test.hex: $(BUILD)/karu_sscofpmf_test.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_sscofpmf_test.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_sscofpmf_test.bin > $@
#	cross-check subset (no -DSSCOFPMF_FULL): scountovf/OF + LCOFI M/S -> matches spike.
$(BUILD)/karu_sscofpmf_xchk.elf: test/karu_sscofpmf_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_sscofpmf_test.S
$(BUILD)/karu_sscofpmf_xchk.hex: $(BUILD)/karu_sscofpmf_xchk.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_sscofpmf_xchk.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_sscofpmf_xchk.bin > $@
.PHONY: veri-sscofpmf sscofpmf-test sscofpmf-test-spike
veri-sscofpmf:	$(VERI_SSCOF_BIN)
sscofpmf-test:	$(VERI_SSCOF_BIN) $(BUILD)/karu_sscofpmf_test.hex
	$(VERI_SSCOF_BIN) +hex=$(BUILD)/karu_sscofpmf_test.hex +tohost=1000 +max_cycles=2000000
#	scountovf/OF + LCOFI M/S must match spike (run on both).
sscofpmf-test-spike:	$(VERI_SSCOF_BIN) $(BUILD)/karu_sscofpmf_xchk.hex $(BUILD)/karu_sscofpmf_xchk.elf
	$(VERI_SSCOF_BIN) +hex=$(BUILD)/karu_sscofpmf_xchk.hex +tohost=1000 +max_cycles=2000000
	spike --isa=rv64gc_zicntr_zihpm_sscofpmf $(BUILD)/karu_sscofpmf_xchk.elf
#	Slice 3b: hardware counter overflow + per-privilege inhibit. karu64-only (spike has
#	no HW overflow); the htif_tb wires hpm_events[1]=retire under KARU_SSCOFPMF.
$(BUILD)/karu_sscofpmf_hw_test.elf: test/karu_sscofpmf_hw_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc -mabi=lp64d -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_sscofpmf_hw_test.S
$(BUILD)/karu_sscofpmf_hw_h_test.elf: test/karu_sscofpmf_hw_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gch_zicntr_zihpm_sscofpmf_smcntrpmf -mabi=lp64d \
		-DSSCOFPMF_H_GUEST=1 -nostdlib -nostartfiles -static \
		-T test/karu_priv_test.ld -o $@ test/karu_sscofpmf_hw_test.S
$(BUILD)/karu_sscofpmf_hw_test.hex $(BUILD)/karu_sscofpmf_hw_h_test.hex: $(BUILD)/%.hex: $(BUILD)/%.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/$*.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/$*.bin > $@
.PHONY: sscofpmf-hw-test
sscofpmf-hw-test:	$(VERI_SSCOF_BIN) $(BUILD)/karu_sscofpmf_hw_test.hex
	$(VERI_SSCOF_BIN) +hex=$(BUILD)/karu_sscofpmf_hw_test.hex +tohost=1000 +max_cycles=2000000
#	Integrated VS/VU hardware events require both H and the programmable PMU.
VERI_H_PMU_DIR ?= $(BUILD)/Vhtif_h_pmu
.PHONY: h-pmu-hw-test htif-ddr-stall-test
h-pmu-hw-test: $(BUILD)/karu_sscofpmf_hw_h_test.hex
	$(MAKE) h-sim VERI_H_DIR=$(VERI_H_PMU_DIR) \
		VFLAGS='$(VFLAGS) -DKARU_SSCOFPMF -DKARU_SMCNTRPMF'
	$(VERI_H_PMU_DIR)/Vhtif_tb +hex=$(BUILD)/karu_sscofpmf_hw_h_test.hex \
		+tohost=1000 +max_cycles=2000000 > $(BUILD)/karu_sscofpmf_hw_h_test.log 2>&1
	@cat $(BUILD)/karu_sscofpmf_hw_h_test.log
	@grep -q '\[HTIF\] exit 0 @' $(BUILD)/karu_sscofpmf_hw_h_test.log
	@! grep -Eq 'FAIL|ERROR|FATAL|\*\*TIMEOUT\*\*|\*\*TRAP\*\*' $(BUILD)/karu_sscofpmf_hw_h_test.log
# Reuse the PMU model and existing guest FP/vector preemption workload. No
# benchmark-specific model or duplicate memory firmware is required.
htif-ddr-stall-test: h-pmu-hw-test $(BUILD)/karu_hpreempt_test.hex
	@for delay in 0 1 2 5 17; do \
		coverage=''; test $$delay -eq 0 || coverage=+ddr_stall_check; \
		$(VERI_H_PMU_DIR)/Vhtif_tb +hex=$(BUILD)/karu_hpreempt_test.hex \
			+tohost=1000 +max_cycles=3000000 +hcontext_preemptcheck \
			+ddr_stall=$$delay $$coverage > $(BUILD)/htif-ddr-stall-$$delay.log 2>&1 || exit 1; \
		grep -q '\[HTIF\] exit 0 @' $(BUILD)/htif-ddr-stall-$$delay.log || exit 1; \
		! grep -Eq 'FAIL|ERROR|FATAL|HANG|\*\*TIMEOUT\*\*|\*\*TRAP\*\*' $(BUILD)/htif-ddr-stall-$$delay.log || exit 1; \
		grep -E '\[HTIF\]|\[ddr_stall\]|\[hcontext_preemptcheck\]' $(BUILD)/htif-ddr-stall-$$delay.log; \
	done
#	NO_S build: SINH(61) must be read-only 0 in mhpmevent (mask 0xD000...001F). M-only.
VERI_SSCOF_NOS_DIR	=	$(BUILD)/Vhtif_sscofpmf_nos
VERI_SSCOF_NOS_BIN	=	$(VERI_SSCOF_NOS_DIR)/Vhtif_tb
$(VERI_SSCOF_NOS_BIN): $(VERI_SSCOF_NOS_DIR)/Vhtif_tb.mk
	$(MAKE) -C $(VERI_SSCOF_NOS_DIR) -f Vhtif_tb.mk
$(VERI_SSCOF_NOS_DIR)/Vhtif_tb.mk: $(HTIF_SRC) flow/sim_tb.cpp Makefile
	verilator $(VFLAGS) -Mdir $(VERI_SSCOF_NOS_DIR) --cc --exe \
		--top-module htif_tb -DSIM_TB -DHTIF_TB_XADR=22 -DKARU_SSCOFPMF -DKARU_NO_S \
		-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
		-Wno-BLKANDNBLK -Wno-INITIALDLY \
		$(HTIF_SRC) flow/sim_tb.cpp
$(BUILD)/karu_sscofpmf_nos.elf: test/karu_sscofpmf_test.S test/karu_priv_test.ld | $(BUILD)
	$(XCHAIN)gcc -march=rv64gc -mabi=lp64d -nostdlib -nostartfiles -static -DSSCOFPMF_NOS \
		-T test/karu_priv_test.ld -o $@ test/karu_sscofpmf_test.S
$(BUILD)/karu_sscofpmf_nos.hex: $(BUILD)/karu_sscofpmf_nos.elf
	$(XCHAIN)objcopy -O binary $< $(BUILD)/karu_sscofpmf_nos.bin
	hexdump -v -e '1/8 "%016x\n"' $(BUILD)/karu_sscofpmf_nos.bin > $@
.PHONY: sscofpmf-nos-test
sscofpmf-nos-test:	$(VERI_SSCOF_NOS_BIN) $(BUILD)/karu_sscofpmf_nos.hex
	$(VERI_SSCOF_NOS_BIN) +hex=$(BUILD)/karu_sscofpmf_nos.hex +tohost=1000 +max_cycles=2000000

# The optional observer is textually included in htif_tb, not compiled as
# an independent design unit. Its changes must invalidate every HTIF model.
HTIF_MODEL_DIRS = $(VERI_DIR) $(VERI_FP_DIR) $(VERI_IC_DIR) $(VERI_VP_DIR) \
	$(VERI_CWB_DIR) $(VERI_PRAM_DIR) $(VERI_ZVK_DIR) $(VERI_ZVBB_DIR) \
	$(VERI_KEC_DIR) $(VERI_ZVKKEC_DIR) $(VERI_STATEEN_DIR) \
	$(VERI_SMCNTR_DIR) $(VERI_SMCNTR_NOS_DIR) $(VERI_SSCOF_DIR) $(VERI_SSCOF_NOS_DIR)
$(addsuffix /Vhtif_tb.mk,$(HTIF_MODEL_DIRS)) $(BUILD)/htif_tb.vvp: test/htif_pbmt_check.vh test/htif_ifu_fault_check.vh test/htif_hcontext_preempt_check.vh

# Opt-in debug and AXI protection validation; generated outputs stay in _build/dbg.
include dbg/axi.mk
include dbg/dm.mk
include dbg/auth.mk
include dbg/sba.mk
include dbg/jtag.mk
include dbg/core-test.mk
include dbg/trigger.mk
include dbg/synthesis.mk
include dbg/checks.mk
include dbg/isa.mk
include flow/fpga/rosc.mk
include dbg/fpga.mk
include dbg/board.mk
