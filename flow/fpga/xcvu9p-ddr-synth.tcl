#	xcvu9p-ddr-synth.tcl
#	=== Vivado non-project batch flow: karu64 DDR4 top -> VCU118 bitstream.

source [file join [file dirname [file normalize [info script]]] vivado_paths.tcl]

set part	xcvu9p-flga2104-2L-e
set top		vcu118_ddr_top
set ipdir	[karu_build_path ip]

#	Shared report-archiving helper (config-tagged copies into
#	_build/fpga_rpt/ so each run's worst paths are retained, not clobbered).
source [karu_repo_path flow fpga karu_reports.tcl]

create_project -in_memory -part $part
catch {
	set bp [lindex [get_board_parts -quiet *vcu118*] 0]
	if {$bp ne ""} {
		set_property board_part $bp [current_project]
		puts "board_part: $bp"
	}
}

if {[info exists ::env(VIVADO_THREADS)]} {
	set_param general.maxThreads $::env(VIVADO_THREADS)
	puts "VIVADO_THREADS: $::env(VIVADO_THREADS)"
}

proc env_directive_args {env_name cmd_name} {
	if {[info exists ::env($env_name)] && $::env($env_name) ne ""} {
		puts "$env_name: $::env($env_name) ($cmd_name -directive)"
		return [list -directive $::env($env_name)]
	}
	return {}
}

proc env_truthy {env_name} {
	if {![info exists ::env($env_name)] || $::env($env_name) eq ""} {
		return 0
	}
	set v [string tolower $::env($env_name)]
	return [expr {$v ne "0" && $v ne "false" && $v ne "no"}]
}

set ddr4_custom_2133 [env_truthy KARU_DDR4_CUSTOM_2133]
if {$ddr4_custom_2133} {
	puts "KARU_DDR4_CUSTOM_2133: experimental custom-mode DDR4-2133 MIG enabled"
}

#	Optional DP83867 MDIO management front-end. KARU_ETH_PHY adds its RTL and pin
#	constraints; KARU_ETH_SGMII below adds the PCS/PMA and MAC datapath.
set eth_phy 0
if {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_ETH_PHY] >= 0} {
	set eth_phy 1
	puts "KARU_ETH_PHY: DP83867 MDIO front-end enabled"
}

#	Optional full SGMII datapath: the 1G PCS/PMA (SelectIO/LVDS) + LiteEth GMII
#	core. KARU_ETH_SGMII REQUIRES KARU_ETH_PHY (the MDIO/reset front-end manages the PHY).
set eth_sgmii 0
if {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_ETH_SGMII] >= 0} {
	set eth_sgmii 1
	if {!$eth_phy} {
		puts "ERROR: KARU_ETH_SGMII requires KARU_ETH_PHY (DP83867 MDIO/reset front-end)"
		exit 1
	}
	puts "KARU_ETH_SGMII: 1G PCS/PMA + LiteEth GMII datapath enabled"
}

#	Optional DDR4-debug scaffold: VIO CPU-hold + JTAG-AXI host loader. Off by
#	default (the CPU auto-boots). Only included when KARU_DDR_HOST_DBG is in
#	KARU_DEFINES -- the same flag makes vcu118_ddr_top instantiate the VIO/loader/
#	mux, so the RTL design and the IP read list stay in lock-step. (Generate the
#	IPs with `KARU_DDR_HOST_DBG=1 make mig-vcu118`.)
set host_dbg 0
if {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_DDR_HOST_DBG] >= 0} {
	set host_dbg 1
	puts "KARU_DDR_HOST_DBG: VIO hold + JTAG-AXI host loader included"
}

set hart_dbg 0
if {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_DBG] >= 0} {
	set hart_dbg 1
	if {$host_dbg} {
		error "KARU_DBG reserves USER4; KARU_DDR_HOST_DBG JTAG-AXI coexistence is not configured"
	}
	puts "KARU_DBG: single-hart DM and USER4 nested-TAP transport enabled"
}
#	Debug authentication guards the Debug Module only. A second path into the
#	system that it does not see, such as the JTAG-AXI host loader, would make
#	it pointless, and it needs the Debug Module it guards.
if {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_DBG_AUTH] >= 0} {
	if {!$hart_dbg} {
		error "KARU_DBG_AUTH needs KARU_DBG"
	}
	if {$host_dbg} {
		error "KARU_DBG_AUTH excludes KARU_DDR_HOST_DBG: the JTAG-AXI host loader bypasses the authentication gate"
	}
	if {![file exists vcu118_auth_rom.hex]} {
		error "KARU_DBG_AUTH: vcu118_auth_rom.hex is missing from [pwd] (make vcu118-auth-rom-hex)"
	}
	puts "KARU_DBG_AUTH: debug authentication enabled; lifecycle and hold on the DIP switches; island ROM vcu118_auth_rom.hex"
}

#	A design with debug authentication has the key in its island ROM, and so
#	in every checkpoint and in the bitstream. Those four files are made
#	private (mode 0600), like the key file and the ROM image. The make recipe
#	runs Vivado with umask 077 for such a design, so that they are private
#	while they are written too; setting the mode here covers a file that an
#	earlier build left with a wider one. A KARU_PRIVATE line reports each.
set karu_private [expr {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_DBG_AUTH] >= 0}]
proc karu_private_file {path} {
	if {!$::karu_private} { return }
	file attributes $path -permissions 0600
	set mode [file attributes $path -permissions]
	if {![string match *0600 $mode]} {
		error "KARU_PRIVATE: $path has mode $mode, not 0600"
	}
	puts "KARU_PRIVATE [file tail $path] mode $mode"
}

set ip_list [list \
	$ipdir/ddr4_0/ddr4_0.xci \
	$ipdir/axi_clock_converter_0/axi_clock_converter_0.xci \
	$ipdir/axi_dwidth_converter_0/axi_dwidth_converter_0.xci \
]
if {$host_dbg} {
	lappend ip_list $ipdir/vio_0/vio_0.xci
	lappend ip_list $ipdir/jtag_axi_0/jtag_axi_0.xci
}
if {$eth_sgmii} {
	lappend ip_list $ipdir/gig_ethernet_pcs_pma_0/gig_ethernet_pcs_pma_0.xci
}
foreach ip $ip_list {
	if {![file exists $ip]} {
		puts "ERROR: missing IP $ip -- run `make mig-vcu118` (+ `make gen-pcspma` for SGMII) first"
		exit 1
	}
	read_ip $ip
}
generate_target all [get_ips]
synth_ip [get_ips]

#	core RTL (rtl/ plus optional rtl/zvk/) minus simulation-only files.
foreach fn [glob -type f [file join $::karu_repo_dir rtl *.v]] {
	if {[string match "*htif_tb.v"    $fn]} { continue }
	if {[string match "*_assert.v" $fn]} { continue }
	read_verilog $fn
}
foreach fn [glob -nocomplain -type f [file join $::karu_repo_dir rtl zvk *.v]] {
	read_verilog $fn
}
if {$hart_dbg} {
	foreach fn [glob -type f [file join $::karu_repo_dir dbg *.v]] {
		read_verilog $fn
	}
}

#	FPGA RTL (flow/fpga/) minus simulation-only testbenches.
foreach fn [glob -type f [file join $::karu_repo_dir flow fpga *.v]] {
	if {[string match "*_tb.v"         $fn]} { continue }
	read_verilog $fn
}
#	LiteEth hardware MAC wrapper. Keep sim-only DPI/checker primitive shims out of
#	Vivado; the DDR board probe has no external MDIO pin, so the define below
#	removes the generated internal MDIO IOBUF from this build.
read_verilog [karu_repo_path flow fpga eth karu_eth.v]
if {$eth_sgmii} {
	#	SGMII datapath: the GMII LiteEth core (exactly one core; no MII loopback).
	read_verilog [karu_repo_path flow fpga eth liteeth_core_gmii.v]
} else {
	#	MII loopback core (sim/loopback bring-up).
	read_verilog [karu_repo_path flow fpga eth liteeth_core.v]
	read_verilog [karu_repo_path flow fpga eth eth_mii_loopback.v]
}
if {$eth_phy} {
	read_verilog [karu_repo_path flow fpga eth karu_dp83867_mdio.v]
	read_verilog [karu_repo_path flow fpga eth karu_eth_phy_fe.v]
}

read_xdc [karu_repo_path flow fpga vcu118_ddr.xdc]
if {$ddr4_custom_2133} {
	read_xdc [karu_repo_path flow fpga ddr4_custom vcu118_ddr4_c1_custom_2133.xdc]
}
if {$eth_phy} {
	read_xdc [karu_repo_path flow fpga eth dp83867_mdio_pins.xdc]
}
if {$eth_sgmii} {
	read_xdc [karu_repo_path flow fpga eth sgmii_pins.xdc]
	#	LiteEth GMII CDC, scoped to the MAC instance (sys<->eth async + multireg
	#	false-paths). NO create_clock here -- clk125 comes from the PCS.
	read_xdc -ref liteeth_core [karu_repo_path flow fpga eth liteeth_gmii_cdc.xdc]
}

#	DDR hardware builds always pay real instruction-memory latency, so keep the
#	IFU-side cache enabled by default. Testbench builds remain opt-in.
set vdefs {KARU_ETH_NO_MDIO_IOBUF KARU_ICACHE}
if {$ddr4_custom_2133} {
	lappend vdefs KARU_DDR4_CUSTOM_2133
}
if {[info exists ::env(KARU_DEFINES)]} {
	foreach d $::env(KARU_DEFINES) { lappend vdefs $d }
}

set dargs {}
if {[info exists ::env(KARU_SYNTH_DIRECTIVE)] && $::env(KARU_SYNTH_DIRECTIVE) ne ""} {
	set dargs [list -directive $::env(KARU_SYNTH_DIRECTIVE)]
	puts "KARU_SYNTH_DIRECTIVE: $::env(KARU_SYNTH_DIRECTIVE)"
}

if {[llength $vdefs] > 0} {
	puts "KARU_DEFINES: $vdefs"
	synth_design -part $part -top $top \
		-include_dirs [list [karu_repo_path rtl] [karu_repo_path rtl zvk] [karu_repo_path flow fpga] [karu_repo_path dbg]] \
		-verilog_define $vdefs {*}$dargs
} else {
	synth_design -part $part -top $top \
		-include_dirs [list [karu_repo_path rtl] [karu_repo_path rtl zvk] [karu_repo_path flow fpga] [karu_repo_path dbg]] \
		{*}$dargs
}

if {$hart_dbg} {
	source [karu_repo_path dbg fpga_constraints.tcl]
	karudbg_constrain_bscan
}
if {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_ZKR] >= 0} {
	source [karu_repo_path flow fpga rosc_constraints.tcl]
	karu_constrain_rosc
}
#	The system monitor of the temperature readout (karu_sysmon.v): in the SLR
#	of the ring oscillators when there are rings, so that it reads their die.
source [karu_repo_path flow fpga sysmon_constraints.tcl]
karu_constrain_sysmon
#	Combinational loops are refused at bitstream generation, two hours from
#	here. Look for them now. The ring oscillators and the latches of their
#	counters' dividers are loops by design and are marked as allowed (24: six
#	rings, three per divider), so they are not among these violations.
report_drc -checks {LUTLP-1} -name karu_loops -file [karu_rpt_path vcu118_ddr_loops.rpt]
set karu_loop_violations [get_drc_violations -quiet -name karu_loops]
if {[llength $karu_loop_violations] > 0} {
	foreach v $karu_loop_violations { puts "KARU_LOOP [get_property DESCRIPTION $v]" }
	error "combinational loop in the synthesised design (not a ring oscillator or a divider latch): see vcu118_ddr_loops.rpt"
}
puts "KARU_LOOP_CHECK no combinational loop outside the ring oscillators and their dividers' latches"

if {$eth_sgmii} {
	puts "=== SGMII clock check (post-synth): expect the 625 MHz refclk + 125 MHz GMII ==="
	report_clocks            -file [karu_rpt_path vcu118_ddr_sgmii_clocks.rpt]
	report_clock_interaction -file [karu_rpt_path vcu118_ddr_sgmii_clock_interaction.rpt]
	check_timing -verbose    -file [karu_rpt_path vcu118_ddr_sgmii_check_timing.rpt]
}

set synth_reports [list \
	[karu_rpt_path vcu118_ddr_synth_util.rpt] \
	[karu_rpt_path vcu118_ddr_synth_timing.rpt] \
	[karu_rpt_path vcu118_ddr_synth_worstpaths.rpt] \
	[karu_rpt_path vcu118_ddr_synth_longest_paths.rpt] \
]

report_utilization              -file [lindex $synth_reports 0]
report_timing_summary           -file [lindex $synth_reports 1]
report_timing -max_paths 30 -nworst 30 -path_type full_clock_expanded \
                                -file [lindex $synth_reports 2]
report_timing -max_paths 100 -nworst 100 -sort_by slack -path_type full_clock_expanded \
                                -file [lindex $synth_reports 3]
write_checkpoint -force [karu_build_path vcu118_ddr_synth.dcp]
karu_private_file [karu_build_path vcu118_ddr_synth.dcp]

#	Retain this run's post-synth reports under a config tag (KARU_REPORT_TAG,
#	else the design top). Done here too so SYNTH_ONLY feasibility runs archive.
set rtag [karu_report_tag $top]
karu_archive_reports $rtag $synth_reports

if {[info exists ::env(KARU_SYNTH_ONLY)] && $::env(KARU_SYNTH_ONLY) ne ""} {
	puts "KARU_SYNTH_ONLY set -- stopping after synthesis (skipping P&R)."
	return
}

set opt_args      [env_directive_args KARU_OPT_DIRECTIVE      opt_design]
set place_args    [env_directive_args KARU_PLACE_DIRECTIVE    place_design]
set phys_opt_args [env_directive_args KARU_PHYS_OPT_DIRECTIVE phys_opt_design]
set route_args    [env_directive_args KARU_ROUTE_DIRECTIVE    route_design]

opt_design {*}$opt_args
#	The soft straps of the image (karu_softstrap.v), read here as well as
#	after routing: a strap that synthesis or opt_design did not keep stops
#	the build now, not at the report in front of the routed checkpoint.
if {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_ZKR] >= 0} {
	source [karu_repo_path flow fpga strap_variant.tcl]
	puts "KARU_STRAP after opt_design:"
	karu_strap_report
}
#	Optional floorplan, applied after opt (cells exist) and before place. KARU_FLOORPLAN=mig
#	fences the vector mass out of SLR2 to de-congest the MIG's 300 MHz domain (see
#	flow/fpga/floorplan_mig.tcl). Unset => not sourced => byte-identical placement.
if {[info exists ::env(KARU_FLOORPLAN)] && $::env(KARU_FLOORPLAN) eq "mig"} {
	set fp [karu_repo_path flow fpga floorplan_mig.tcl]
	puts "KARU_FLOORPLAN=mig -- sourcing $fp"
	source $fp
}
place_design {*}$place_args
#	every ring stage where the constraints put it, and no ring slice shared
if {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_ZKR] >= 0} {
	karu_check_rosc_placement
}
#	Save the placed checkpoint so a route failure (e.g. the native-LVDS SGMII bitslice)
#	is diagnosable (report_route_status / report_io) without re-placing.
write_checkpoint -force [karu_build_path vcu118_ddr_postplace.dcp]
karu_private_file [karu_build_path vcu118_ddr_postplace.dcp]
phys_opt_design {*}$phys_opt_args
#	the rings and their dividers' latches routed first and fixed
if {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_ZKR] >= 0} {
	karu_route_rosc
}
route_design {*}$route_args
set route_slack [get_property SLACK [get_timing_paths -delay_type min_max]]
if {$route_slack < 0 || [env_truthy KARU_POST_ROUTE_PHYS_OPT]} {
	if {$route_slack >= 0} {
		puts "KARU_POST_ROUTE_PHYS_OPT set -- running post-route phys_opt_design despite non-negative slack ($route_slack ns)."
	}
	phys_opt_design {*}$phys_opt_args
}

set route_reports [list \
	[karu_rpt_path vcu118_ddr_utilization.rpt] \
	[karu_rpt_path vcu118_ddr_timing.rpt] \
	[karu_rpt_path vcu118_ddr_route_worstpaths.rpt] \
	[karu_rpt_path vcu118_ddr_route_longest_paths.rpt] \
	[karu_rpt_path vcu118_ddr_bus_skew.rpt] \
]

report_utilization              -file [lindex $route_reports 0]
report_timing_summary           -file [lindex $route_reports 1]
report_timing -max_paths 30 -nworst 30 -path_type full_clock_expanded \
                                -file [lindex $route_reports 2]
report_timing -max_paths 100 -nworst 100 -sort_by slack -path_type full_clock_expanded \
                                -file [lindex $route_reports 3]
report_bus_skew                 -file [lindex $route_reports 4]
#	By module, two levels down: which block a change in the totals belongs to.
report_utilization -hierarchical -hierarchical_depth 2 -file [karu_rpt_path vcu118_ddr_utilization_hier.rpt]
#	The entropy source as routed: each ring's period from its loop delays and
#	its counter's paths against it (the build stops if a counter is outside
#	its limits), and the straps this image has (strap_variant.tcl makes an
#	image with other straps from the checkpoint written below).
if {[info exists ::env(KARU_DEFINES)] && [lsearch -exact $::env(KARU_DEFINES) KARU_ZKR] >= 0} {
	karu_check_rosc_routes
	karu_check_rosc_count [get_property PERIOD [get_clocks cpu_clk]]
	source [karu_repo_path flow fpga strap_variant.tcl]
	karu_strap_report
}
write_checkpoint -force [karu_build_path vcu118_ddr_route.dcp]
karu_private_file [karu_build_path vcu118_ddr_route.dcp]
write_debug_probes -force [karu_build_path vcu118_ddr.ltx]

#	Retain this run's post-route reports under the same config tag.
karu_archive_reports $rtag $route_reports

write_bitstream -force [karu_build_path vcu118_ddr.bit]
karu_private_file [karu_build_path vcu118_ddr.bit]
