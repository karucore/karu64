# SPDX-License-Identifier: BSD-2-Clause
# flow/fpga/strap_variant.tcl against a command model, without Vivado
# (make strap-flow-test runs it): the strap report of the image build and the
# conversion to a variant, with the soft switches. This checks the script's
# Tcl, its guards and the lines it prints, on cells named as the RTL names
# them. It does not check that Vivado finds those cells in a real design.
#
#     tclsh test/test_strap_variant.tcl OUTDIR
#
# The model: a design is a dict from the name of a strap's look-up table to
# its INIT. get_cells matches the NAME pattern of the script's filter, with
# brackets literal as in Vivado; write_bitstream writes an empty file.
# OUTDIR gets the log of each conversion, as Vivado's log would have its
# KARU_STRAP lines; test/test_strap_flow.py gives one of them to
# flow/strap_diff.py, so that the lines printed here are the lines read there.

if {$argc != 1} { puts stderr "usage: tclsh test_strap_variant.tcl OUTDIR"; exit 2 }
set out [file normalize [lindex $argv 0]]
file mkdir $out
set root [file normalize [file join [file dirname [info script]] ..]]
set script [file join $root flow fpga strap_variant.tcl]
#	vivado_paths.tcl makes its build directory: keep it inside OUTDIR
set ::env(KARU_BUILD_DIR) [file join $out build]

# ---- the command model ----
proc design {{lane 0} {kshift 0} {rings 0x0f} {sw 0} {with_sw 1}} {
	global m_cells m_place
	set m_cells [dict create]
	set m_place [dict create]
	foreach {name width value prefix} [list lane 2 $lane u_entropy/ k 2 $kshift u_entropy/ ring 6 $rings u_entropy/ sw 4 $sw ""] {
		if {$name eq "sw" && !$with_sw} continue
		for {set i 0} {$i < $width} {incr i} {
			dict set m_cells "${prefix}g_strap_${name}\[$i\].s/g_lut.strap" [expr {(($value >> $i) & 1) ? "2'h3" : "2'h0"}]
		}
	}
}
proc get_cells {args} {
	global m_cells
	set filter [lindex $args end]
	if {![regexp {^REF_NAME == LUT1 && NAME =~ (\S+)$} $filter -> pattern]} { error "model: unexpected cell filter: $filter" }
	set pattern [string map [list \[ \\\[ \] \\\]] $pattern]
	set found {}
	foreach name [dict keys $m_cells] { if {[string match $pattern $name]} { lappend found $name } }
	return $found
}
#	get_cells gives a collection; the script passes a collection of one cell on.
proc one_cell {collection} {
	if {[llength $collection] != 1} { error "model: a property of [llength $collection] cells" }
	return [lindex $collection 0]
}
#	LOC and BEL: only of a cell that the test has placed (proc place); the
#	others give an error, as a tool without the property would.
proc get_property {property collection} {
	global m_cells m_place
	set cell [one_cell $collection]
	if {$property eq "LOC" || $property eq "BEL"} { return [dict get $m_place $cell $property] }
	if {$property ne "INIT"} { error "model: unexpected property $property" }
	return [dict get $m_cells $cell]
}
proc place {cell loc bel} {
	global m_place
	dict set m_place $cell [dict create LOC $loc BEL $bel]
}
proc set_property {property value collection} {
	global m_cells
	set cell [one_cell $collection]
	if {$property ne "INIT" || ![dict exists $m_cells $cell]} { error "model: unexpected set_property $property $cell" }
	dict set m_cells $cell $value
}
proc get_nets {args} { return {} }
proc open_checkpoint {dcp} { global m_opened; set opened $dcp }
proc write_bitstream {args} {
	global m_written
	set path [lindex $args end]
	close [open $path w]
	lappend m_written [file tail $path]
}
rename puts real_puts
proc puts {args} {
	global m_printed
	if {[llength $args] == 1} { lappend m_printed [lindex $args 0] } else { real_puts {*}$args }
}

set checks 0
#	condition: an expression, evaluated where check is called
proc check {condition what {detail ""}} {
	global checks
	incr checks
	if {![uplevel 1 [list expr $condition]]} { real_puts "FAIL strap variant Tcl model check $checks: $what $detail"; exit 1 }
	real_puts "ok   $what"
}

#	One conversion: the environment as make vcu118-strap-variant sets it. The
#	script runs at global level, as in Vivado, so its variables are globals:
#	the model's own are named m_*.
#	Returns {status message lines files}; the lines also go to OUTDIR/NAME.log.
proc convert {name settings} {
	global m_printed m_written out script
	foreach v {KARU_STRAP_LANE KARU_STRAP_KSHIFT KARU_STRAP_RINGS KARU_STRAP_SW} { set ::env($v) "" }
	foreach {v value} $settings { set ::env($v) $value }
	set ::env(KARU_STRAP_OUT) [file join $out $name.bit]
	set ::env(KARU_STRAP_DCP) [file join $out route.dcp]
	set m_printed {}; set m_written {}
	set status [catch { uplevel #0 [list source $script] } message]
	if {$status == 0} { set message "" }
	set lines {}
	foreach line $m_printed { if {[string match "KARU_STRAP*" $line]} { lappend lines $line } }
	set f [open [file join $out $name.log] w]; real_puts $f [join $m_printed "\n"]; close $f
	set ::env(KARU_STRAP_OUT) ""
	return [list $status $message $lines $m_written]
}

# ---- the report of the image build: the script sourced for its procedures ----
set ::env(KARU_STRAP_OUT) ""
source $script
design
set m_printed {}
set got [karu_strap_report]
check {$got eq {0 0 15 0} && $m_printed eq [list "KARU_STRAP lane=0 kshift=0 (k at least 16) rings=0x0f sw=0000"]} \
	"the image build's report: the straps as built, the soft switches all off" $m_printed
design 2 1 0x3f 5
set m_printed {}
set got [karu_strap_report]
check {$got eq {2 1 63 5} && $m_printed eq [list "KARU_STRAP lane=2 kshift=1 (k at least 32) rings=0x3f sw=1010"]} \
	"soft switches 0 and 2 read as SW12 on, off, on, off" $m_printed
check {[karu_strap_sw_text 8] eq "0001" && [karu_strap_sw_value 0001] == 8 && [karu_strap_sw_value 1100] == 3} \
	"the fourth digit is position 4, bit 3; 1100 is bits 0 and 1"
design 0 0 0x0f 0 0
set status [catch {karu_strap_report} message]
check {$status && [string match "*expected one cell for strap sw\\\[0\\\], found 0*" $message]} \
	"refused: a design without the soft switches" $message
design
dict set m_cells {g_strap_sw[1].s/g_lut.strap} "2'h1"
set status [catch {karu_strap_report} message]
check {$status && [string match "*neither 2'h0 nor 2'h3*" $message]} \
	"refused: a soft switch whose table is not all zeros or all ones" $message

# ---- conversions ----
design
lassign [convert sw0010 {KARU_STRAP_SW 0010}] status message lines files
check {$status == 0 && $lines eq [list \
	"KARU_STRAP checkpoint [file join $out route.dcp], as built:" \
	"KARU_STRAP lane=0 kshift=0 (k at least 16) rings=0x0f sw=0000" \
	"KARU_STRAP as written:" \
	"KARU_STRAP lane=0 kshift=0 (k at least 16) rings=0x0f sw=0010" \
	"KARU_STRAP_CHANGED 1" \
	"KARU_STRAP_VARIANT sw0010.bit lane=0 kshift=0 rings=0x0f sw=0010 from route.dcp"] \
	&& $files eq {sw0010.bit.base.bit sw0010.bit}} \
	"one soft switch: the hold alone, one strap bit changed, base and variant written" "$message $lines $files"
check {[dict get $m_cells {g_strap_sw[2].s/g_lut.strap}] eq "2'h3" && [dict get $m_cells {g_strap_sw[0].s/g_lut.strap}] eq "2'h0"
	&& [dict get $m_cells {u_entropy/g_strap_ring[0].s/g_lut.strap}] eq "2'h3"} \
	"the third position is the table of bit 2; the other straps are as built"
design
lassign [convert sw1010 {KARU_STRAP_SW 1010}] status message lines files
check {$status == 0 && [lindex $lines 3] eq "KARU_STRAP lane=0 kshift=0 (k at least 16) rings=0x0f sw=1010"
	&& [lindex $lines 4] eq "KARU_STRAP_CHANGED 2"
	&& [lindex $lines 5] eq "KARU_STRAP_VARIANT sw1010.bit lane=0 kshift=0 rings=0x0f sw=1010 from route.dcp"} \
	"AUTH with the hold: two strap bits changed" "$message $lines"
design
lassign [convert k2-sw0001 {KARU_STRAP_KSHIFT 2 KARU_STRAP_SW 0001}] status message lines files
check {$status == 0 && [lindex $lines 3] eq "KARU_STRAP lane=0 kshift=2 (k at least 64) rings=0x0f sw=0001"
	&& [lindex $lines 4] eq "KARU_STRAP_CHANGED 2" && [dict get $m_cells {g_strap_sw[3].s/g_lut.strap}] eq "2'h3"} \
	"a soft switch with another strap: the spacing floor and the entropy source off" "$message $lines"
design
lassign [convert k2 {KARU_STRAP_KSHIFT 2}] status message lines files
check {$status == 0 && [lindex $lines 3] eq "KARU_STRAP lane=0 kshift=2 (k at least 64) rings=0x0f sw=0000"
	&& [lindex $lines 4] eq "KARU_STRAP_CHANGED 1"} \
	"a strap of the entropy source alone leaves the soft switches off" "$message $lines"

# ---- where the changed straps are placed: reported for the checker, for the cells that have a place ----
design
place {g_strap_sw[0].s/g_lut.strap} SLICE_X96Y240 SLICEL.A5LUT
place {g_strap_sw[2].s/g_lut.strap} SLICE_X96Y240 SLICEL.A6LUT
place {g_strap_sw[1].s/g_lut.strap} SLICE_X96Y241 SLICEL.B6LUT
lassign [convert sw1010-shared {KARU_STRAP_SW 1010}] status message lines files
check {$status == 0 && [lrange $lines 3 end] eq [list \
	"KARU_STRAP lane=0 kshift=0 (k at least 16) rings=0x0f sw=1010" \
	{KARU_STRAP_CELL sw[0] to=1 loc=SLICE_X96Y240 bel=SLICEL.A5LUT} \
	{KARU_STRAP_CELL sw[2] to=1 loc=SLICE_X96Y240 bel=SLICEL.A6LUT} \
	"KARU_STRAP_CHANGED 2" \
	"KARU_STRAP_VARIANT sw1010-shared.bit lane=0 kshift=0 rings=0x0f sw=1010 from route.dcp"]} \
	"the place of each changed strap is reported, and of no other: two soft switches in one LUT site" "$message $lines"
design
place {g_strap_sw[0].s/g_lut.strap} SLICE_X96Y240 SLICEL.A6LUT
lassign [convert sw1010-half-placed {KARU_STRAP_SW 1010}] status message lines files
check {$status == 0 && [lrange $lines 4 end] eq [list \
	{KARU_STRAP_CELL sw[0] to=1 loc=SLICE_X96Y240 bel=SLICEL.A6LUT} \
	"KARU_STRAP_CHANGED 2" \
	"KARU_STRAP_VARIANT sw1010-half-placed.bit lane=0 kshift=0 rings=0x0f sw=1010 from route.dcp"]} \
	"a changed strap whose place the tool does not give has no line, and the conversion goes on" "$message $lines"

# ---- refusals: nothing may be written ----
foreach {name settings pattern what} {
	none     {KARU_STRAP_SW 0000}                 "*nothing to write*"          "the switches of the checkpoint asked for again"
	digits   {KARU_STRAP_SW 12}                   "*not four digits 0 or 1*"    "a setting that is not four digits"
	five     {KARU_STRAP_SW 10100}                "*not four digits 0 or 1*"    "a setting of five digits"
	hexmask  {KARU_STRAP_SW 0x5}                  "*not four digits 0 or 1*"    "a mask in place of the four digits"
	lane     {KARU_STRAP_SW 1000 KARU_STRAP_RINGS 0x0e} "*not among the rings*" "a ring mask without the lane, with a soft switch"
} {
	design
	lassign [convert refuse-$name $settings] status message lines files
	check {$status == 1 && [string match $pattern $message] && $files eq {}} "refused: $what" "$status $message $files"
}
design 0 0 0x0f 0 0
lassign [convert refuse-old {KARU_STRAP_SW 1000}] status message lines files
check {$status == 1 && [string match "*expected one cell for strap sw*" $message] && $files eq {}} \
	"refused: a checkpoint of an image without the soft switches" "$status $message $files"

real_puts "strap variant Tcl model: PASS ($checks checks)"
