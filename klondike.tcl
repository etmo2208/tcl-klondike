#!/usr/bin/env tclsh
# klondike.tcl -- Klondike Solitaire with a Tk user interface.
#
# Usage: tclsh klondike.tcl ?-draw 1|3? ?-seed N?
#
# Controls
#   Drag cards with the left mouse button.
#   Click the stock to deal; click the empty stock to recycle the waste.
#   Double-click a card to send it to a foundation (or the best legal column).
#   Right-click anywhere to move every playable card to the foundations.
#   F2 / Ctrl+N new game, Ctrl+Z undo, H hint, A auto-complete, Ctrl+Q quit.

# Fix the X11 window class to "Klondike" (whatever the script is called) so the
# desktop shell can match the window to klondike's .desktop entry. Tk strips
# its own options from argv when it loads, so this doesn't reach ::ui::main.
set ::argv [linsert $::argv 0 -name klondike]
package require Tk 8.6-

set ::klondikeDir [file dirname [file normalize [info script]]]
if {![namespace exists ::sol]} {
    source [file join $::klondikeDir lib game.tcl]
}

namespace eval ::ui {
    variable c .table
    # Geometry (recomputed on resize)
    variable W 90 H 126 gap 16 radius 7 topY 16 tabY 160
    # Drag state: dict with keys pile idx x y moved tags
    variable drag {}
    variable lastClick {tag "" time 0}
    variable cardInfo           ;# array: canvas tag -> {pile idx}
    array set cardInfo {}
    variable busy 0             ;# auto-complete / win animation running
    variable startTime 0
    variable elapsed 0
    variable timerRunning 0
    variable drawMode 1
    variable statusText ""
    variable animCards {}
    variable launchesLeft 0
    variable fontFamily Helvetica
    variable colors
    array set colors {
        table   #0b6b35  tableDark #08552a  slot #2e8b57
        face    #fdfdf8  edge #4a4a4a   red #c8102e  black #161616
        back    #1f4e9c  backInner #2f66c4 backLine #dfe8fb
        court   #f5ecd2  hint #ffd400
    }
}

# ================================================================ setup

proc ::ui::chooseFont {} {
    variable fontFamily
    set fams [font families]
    foreach f {"DejaVu Sans" "Noto Sans" "Liberation Sans" "Arial" "Helvetica"} {
        if {$f in $fams} { set fontFamily $f; return }
    }
}

# Window icon. The bundled build embeds the SVG in ::klondikeIconSVG; from the
# source tree it's read from icons/. SVG photos need Tk 8.7+, so this is
# best-effort and silently skipped on older Tk.
proc ::ui::setWindowIcon {} {
    set svg ""
    if {[info exists ::klondikeIconSVG]} {
        set svg $::klondikeIconSVG
    } else {
        set path [file join $::klondikeDir icons tcl-klondike.svg]
        if {[file readable $path]} {
            set f [open $path r]
            fconfigure $f -encoding utf-8
            set svg [read $f]
            close $f
        }
    }
    if {$svg eq ""} return
    set imgs {}
    foreach size {128 48 32} {
        if {[catch {image create photo -format [list svg -scaletoheight $size] \
                        -data $svg} img]} return
        lappend imgs $img
    }
    catch {wm iconphoto . -default {*}$imgs}
}

proc ::ui::build {} {
    variable c
    variable colors
    chooseFont
    if {[tk windowingsystem] eq "x11" && "clam" in [ttk::style theme names]} {
        ttk::style theme use clam
    }
    foreach f {Corner Pip Court Slot Banner} {
        font create Card$f -family $::ui::fontFamily -weight bold -size -12
    }

    wm title . "Klondike Solitaire"
    wm minsize . 640 460
    wm protocol . WM_DELETE_WINDOW exit
    setWindowIcon

    # Menus
    menu .mb
    . configure -menu .mb
    menu .mb.game -tearoff 0
    .mb add cascade -label Game -underline 0 -menu .mb.game
    .mb.game add command -label "New Game" -accelerator F2 -command ::ui::newGame
    .mb.game add command -label "Restart This Deal" -command ::ui::restart
    .mb.game add separator
    .mb.game add command -label Undo -accelerator Ctrl+Z -command ::ui::undo
    .mb.game add command -label Hint -accelerator H -command ::ui::hint
    .mb.game add command -label "Auto-Complete" -accelerator A -command ::ui::autoComplete
    .mb.game add separator
    .mb.game add radiobutton -label "Draw One" -variable ::ui::drawMode -value 1 \
        -command ::ui::drawModeChanged
    .mb.game add radiobutton -label "Draw Three" -variable ::ui::drawMode -value 3 \
        -command ::ui::drawModeChanged
    .mb.game add separator
    .mb.game add command -label Quit -accelerator Ctrl+Q -command exit
    menu .mb.help -tearoff 0
    .mb add cascade -label Help -underline 0 -menu .mb.help
    .mb.help add command -label "How to Play" -command ::ui::showHelp
    .mb.help add command -label About -command ::ui::showAbout

    # Table
    canvas $c -background $colors(table) -highlightthickness 0 -width 784 -height 620
    pack $c -fill both -expand 1

    # Bottom bar
    ttk::style configure Bar.TButton -width 0 -padding {8 2}
    ttk::frame .bar -padding {6 3}
    ttk::button .bar.new  -style Bar.TButton -text "New Game" -command ::ui::newGame
    ttk::button .bar.undo -style Bar.TButton -text "Undo"     -command ::ui::undo
    ttk::button .bar.hint -style Bar.TButton -text "Hint"     -command ::ui::hint
    ttk::button .bar.auto -style Bar.TButton -text "Auto-Complete" -command ::ui::autoComplete
    ttk::label  .bar.status -textvariable ::ui::statusText -anchor e
    pack .bar.new .bar.undo .bar.hint .bar.auto -side left -padx 2
    pack .bar.status -side right -fill x -expand 1
    pack .bar -fill x -side bottom -before $c

    # Mouse
    bind $c <ButtonPress-1>   {::ui::press %x %y %t}
    bind $c <B1-Motion>       {::ui::motion %x %y}
    bind $c <ButtonRelease-1> {::ui::release %x %y}
    bind $c <ButtonPress-3>   {::ui::collectAll}
    bind $c <Configure>       {::ui::resized %w %h}

    # Keyboard
    bind . <F2>        ::ui::newGame
    bind . <Control-n> ::ui::newGame
    bind . <Control-z> ::ui::undo
    bind . <Control-q> exit
    bind . <h>         ::ui::hint
    bind . <a>         ::ui::autoComplete
    bind . <space>     {::ui::clickStock}
}

# ================================================================ geometry

proc ::ui::resized {w h} {
    variable W; variable H; variable gap; variable radius
    variable topY; variable tabY
    # 7 columns + 8 gaps; gap is ~18% of card width.
    set cw [expr {int(($w - 8.0) / (7 + 8 * 0.18))}]
    set byHeight [expr {int(($h - 40) / 1.4 / 2.6)}]   ;# keep some room for columns
    if {$cw > $byHeight} { set cw $byHeight }
    if {$cw < 48} { set cw 48 }
    if {$cw > 150} { set cw 150 }
    set W $cw
    set H [expr {int($cw * 1.4)}]
    set gap [expr {max(6, int(($w - 7 * $W) / 8.0))}]
    set radius [expr {max(4, $W / 12)}]
    set topY [expr {max(8, int($gap * 0.8))}]
    set tabY [expr {$topY + $H + max(12, $gap)}]

    font configure CardCorner -size [expr {-max(10, int($H * 0.15))}]
    font configure CardPip    -size [expr {-max(14, int($H * 0.34))}]
    font configure CardCourt  -size [expr {-max(14, int($H * 0.30))}]
    font configure CardSlot   -size [expr {-max(12, int($H * 0.30))}]
    font configure CardBanner -size [expr {-max(18, int($W * 0.42))}]
    variable busy
    if {!$busy} { after cancel ::ui::redraw; after idle ::ui::redraw }
}

proc ::ui::colX {col} {
    variable W; variable gap
    expr {$gap + $col * ($W + $gap)}
}

# Top-left corner of the base of a pile.
proc ::ui::pileXY {pile} {
    variable topY; variable tabY
    switch -glob -- $pile {
        stock { list [colX 0] $topY }
        waste { list [colX 1] $topY }
        f?    { list [colX [expr {3 + [string index $pile 1]}]] $topY }
        t?    { list [colX [string index $pile 1]] $tabY }
    }
}

# Vertical offsets for face-down / face-up cards in a tableau column,
# squeezed if the column would run off the bottom of the table.
proc ::ui::tableauOffsets {cards} {
    variable H; variable tabY; variable c
    set down [expr {$H * 0.11}]
    set up   [expr {$H * 0.25}]
    set nd 0; set nu 0
    foreach card [lrange $cards 0 end-1] {
        if {[::sol::isUp $card]} { incr nu } else { incr nd }
    }
    set avail [expr {[winfo height $c] - $tabY - $H - 8}]
    set need [expr {$nd * $down + $nu * $up}]
    if {$need > $avail && $need > 0} {
        set k [expr {max(0.2, double($avail) / $need)}]
        set down [expr {$down * $k}]
        set up   [expr {$up * $k}]
    }
    list $down $up
}

# Canvas positions {x y} of every card in a pile.
proc ::ui::cardPositions {pile} {
    variable W
    set cards [::sol::pile $pile]
    lassign [pileXY $pile] x y
    set out {}
    if {[string match t? $pile]} {
        lassign [tableauOffsets $cards] down up
        foreach card $cards {
            lappend out [list $x $y]
            set y [expr {$y + ([::sol::isUp $card] ? $up : $down)}]
        }
    } elseif {$pile eq "waste"} {
        # Fan the top (up to) three cards in draw-three mode.
        set n [llength $cards]
        set fan [expr {[::sol::get draw] == 3 ? 3 : 1}]
        set first [expr {max(0, $n - $fan)}]
        for {set i 0} {$i < $n} {incr i} {
            set k [expr {$i < $first ? 0 : $i - $first}]
            lappend out [list [expr {$x + $k * $W * 0.32}] $y]
        }
    } else {
        foreach card $cards { lappend out [list $x $y] }
    }
    return $out
}

# ================================================================ drawing

proc ::ui::roundRect {x1 y1 x2 y2 r args} {
    variable c
    set pts [list \
        [expr {$x1+$r}] $y1 [expr {$x1+$r}] $y1 [expr {$x2-$r}] $y1 [expr {$x2-$r}] $y1 \
        $x2 $y1 $x2 [expr {$y1+$r}] $x2 [expr {$y1+$r}] $x2 [expr {$y2-$r}] \
        $x2 [expr {$y2-$r}] $x2 $y2 [expr {$x2-$r}] $y2 [expr {$x2-$r}] $y2 \
        [expr {$x1+$r}] $y2 [expr {$x1+$r}] $y2 $x1 $y2 $x1 [expr {$y2-$r}] \
        $x1 [expr {$y2-$r}] $x1 [expr {$y1+$r}] $x1 [expr {$y1+$r}] $x1 $y1]
    $c create polygon $pts -smooth 1 {*}$args
}

proc ::ui::suitSymbol {s} {
    dict get {s ♠ h ♥ d ♦ c ♣} $s
}

proc ::ui::drawSlot {pile label} {
    variable c; variable W; variable H; variable radius; variable colors
    lassign [pileXY $pile] x y
    set tags [list slot slot:$pile]
    roundRect $x $y [expr {$x+$W}] [expr {$y+$H}] $radius \
        -fill $colors(tableDark) -outline $colors(slot) -width 2 -tags $tags
    if {$label ne ""} {
        $c create text [expr {$x+$W/2.0}] [expr {$y+$H/2.0}] -text $label \
            -font CardSlot -fill $colors(slot) -tags $tags
    }
}

proc ::ui::drawCard {x y card tag} {
    variable c; variable W; variable H; variable radius; variable colors
    set tags [list card {*}$tag]
    set x2 [expr {$x + $W}]
    set y2 [expr {$y + $H}]
    if {![::sol::isUp $card]} {
        roundRect $x $y $x2 $y2 $radius -fill $colors(back) -outline $colors(edge) -tags $tags
        set m [expr {max(3, $W / 14)}]
        roundRect [expr {$x+$m}] [expr {$y+$m}] [expr {$x2-$m}] [expr {$y2-$m}] \
            [expr {max(2, $radius-2)}] -fill $colors(backInner) \
            -outline $colors(backLine) -tags $tags
        # simple lattice
        set step [expr {($W - 2*$m) / 4.0}]
        for {set i 1} {$i < 4} {incr i} {
            set lx [expr {$x + $m + $i*$step}]
            $c create line $lx [expr {$y+2*$m}] $lx [expr {$y2-2*$m}] \
                -fill $colors(back) -tags $tags
        }
        set vstep [expr {($H - 2*$m) / 6.0}]
        for {set i 1} {$i < 6} {incr i} {
            set ly [expr {$y + $m + $i*$vstep}]
            $c create line [expr {$x+2*$m}] $ly [expr {$x2-2*$m}] $ly \
                -fill $colors(back) -tags $tags
        }
        $c create text [expr {($x+$x2)/2.0}] [expr {($y+$y2)/2.0}] -text ✦ \
            -font CardCorner -fill $colors(backLine) -tags $tags
        return
    }

    set rank [::sol::rank $card]
    set sym  [suitSymbol [::sol::suit $card]]
    set fg   [expr {[::sol::color $card] eq "red" ? $colors(red) : $colors(black)}]
    set lbl  [::sol::rankLabel $rank]
    roundRect $x $y $x2 $y2 $radius -fill $colors(face) -outline $colors(edge) -tags $tags

    # Rank and suit on one line so both stay visible when cards overlap.
    set pad [expr {max(3, $W / 18)}]
    $c create text [expr {$x+$pad}] [expr {$y+1}] -anchor nw \
        -text "$lbl$sym" -font CardCorner -fill $fg -tags $tags
    $c create text [expr {$x2-$pad}] [expr {$y2-1}] -anchor se \
        -text "$lbl$sym" -font CardCorner -fill $fg -tags $tags

    set cx [expr {($x+$x2)/2.0}]
    set cy [expr {($y+$y2)/2.0}]
    if {$rank >= 11} {
        # Court card: framed panel with the letter and suit.
        set fx1 [expr {$x + $W*0.20}]; set fy1 [expr {$y + $H*0.22}]
        set fx2 [expr {$x2 - $W*0.20}]; set fy2 [expr {$y2 - $H*0.22}]
        $c create rectangle $fx1 $fy1 $fx2 $fy2 -fill $colors(court) -outline $fg -tags $tags
        set mx [expr {($fx1+$fx2)/2.0}]
        $c create text $mx [expr {$fy1 + ($fy2-$fy1)*0.36}] -text $lbl \
            -font CardCourt -fill $fg -tags $tags
        $c create text $mx [expr {$fy1 + ($fy2-$fy1)*0.74}] -text $sym \
            -font CardCorner -fill $fg -tags $tags
    } else {
        $c create text $cx $cy -text $sym -font CardPip -fill $fg -tags $tags
    }
}

proc ::ui::redraw {} {
    variable c; variable cardInfo; variable colors
    if {![winfo exists $c]} return
    $c delete all
    array unset cardInfo

    # Empty pile markers
    set stockLabel [expr {[llength [::sol::pile waste]] ? "↻" : ""}]
    drawSlot stock $stockLabel
    drawSlot waste ""
    foreach f {f0 f1 f2 f3} { drawSlot $f A }
    foreach t {t0 t1 t2 t3 t4 t5 t6} { drawSlot $t K }

    foreach pile {stock waste f0 f1 f2 f3 t0 t1 t2 t3 t4 t5 t6} {
        set cards [::sol::pile $pile]
        set n [llength $cards]
        # Stacks: only the top few cards matter visually.
        set first 0
        if {$pile in {stock f0 f1 f2 f3}} { set first [expr {max(0, $n - 2)}] }
        if {$pile eq "waste"} { set first [expr {max(0, $n - 4)}] }
        set i 0
        foreach card $cards pos [cardPositions $pile] {
            if {$i >= $first} {
                set tag "k:$pile:$i"
                set cardInfo($tag) [list $pile $i]
                drawCard {*}$pos $card $tag
            }
            incr i
        }
    }
    # Stock count badge
    set ns [llength [::sol::pile stock]]
    if {$ns} {
        lassign [pileXY stock] x y
        variable W; variable H
        set bx [expr {$x+$W/2.0}]
        set by [expr {$y+$H*0.80}]
        set id [$c create text $bx $by -text $ns -fill white \
                    -font TkSmallCaptionFont -tags [list badge slot:stock]]
        lassign [$c bbox $id] x1 y1 x2 y2
        set r [$c create rectangle [expr {$x1-4}] $y1 [expr {$x2+4}] $y2 \
                   -fill $colors(back) -outline $colors(backLine) \
                   -tags [list badge slot:stock]]
        $c raise $id $r
    }
    updateStatus
}

# ================================================================ status / timer

proc ::ui::fmtTime {secs} {
    format "%d:%02d" [expr {$secs / 60}] [expr {$secs % 60}]
}

proc ::ui::updateStatus {} {
    variable statusText; variable elapsed
    set mode [expr {[::sol::get draw] == 3 ? "Draw 3" : "Draw 1"}]
    set statusText [format "Game %d · %s · Score %d · Moves %d · %s" \
        [::sol::get seed] $mode [::sol::get score] [::sol::get moves] [fmtTime $elapsed]]
    .bar.undo state [expr {[::sol::canUndo] ? "!disabled" : "disabled"}]
    .bar.auto state [expr {[::sol::canAutoComplete] ? "!disabled" : "disabled"}]
}

proc ::ui::startTimer {} {
    variable timerRunning; variable startTime; variable elapsed
    if {$timerRunning} return
    set timerRunning 1
    set startTime [expr {[clock seconds] - $elapsed}]
    tick
}

proc ::ui::stopTimer {} {
    variable timerRunning
    set timerRunning 0
    after cancel ::ui::tick
}

proc ::ui::tick {} {
    variable timerRunning; variable startTime; variable elapsed
    if {!$timerRunning} return
    set elapsed [expr {[clock seconds] - $startTime}]
    updateStatus
    after 1000 ::ui::tick
}

# ================================================================ game commands

proc ::ui::startGame {seed} {
    variable drawMode; variable elapsed; variable busy; variable drag
    stopAnimation
    stopTimer
    set elapsed 0
    set busy 0
    set drag {}
    ::sol::newGame $seed $drawMode
    redraw
}

proc ::ui::newGame {} { startGame "" }
proc ::ui::restart {} { startGame [::sol::get seed] }

proc ::ui::drawModeChanged {} {
    # Changing draw mode mid-game would change the rules, so deal again.
    variable drawMode
    if {[::sol::get draw] != $drawMode} {
        if {[::sol::get moves] > 0} {
            set ans [tk_messageBox -parent . -icon question -type yesno \
                -title "Change Draw Mode" \
                -message "Changing the draw mode starts a new game. Continue?"]
            if {$ans ne "yes"} {
                set drawMode [::sol::get draw]
                return
            }
        }
        newGame
    }
}

proc ::ui::undo {} {
    variable busy
    if {$busy} return
    if {[::sol::undo]} { redraw }
}

proc ::ui::clickStock {} {
    variable busy
    if {$busy} return
    if {[::sol::drawStock] ne ""} {
        startTimer
        redraw
    }
}

proc ::ui::afterMove {} {
    startTimer
    redraw
    if {[::sol::isWon]} {
        victory
    } elseif {[::sol::canAutoComplete]} {
        after 250 ::ui::autoComplete
    }
}

# Right-click: move every card that can go to a foundation.
proc ::ui::collectAll {} {
    variable busy
    if {$busy} return
    set any 0
    while {[::sol::autoStep] ne ""} { set any 1 }
    if {$any} { afterMove }
}

proc ::ui::autoComplete {} {
    variable busy
    if {$busy || ![::sol::canAutoComplete]} return
    set busy 1
    startTimer
    autoCompleteStep
}

proc ::ui::autoCompleteStep {} {
    variable busy
    if {!$busy} return
    if {[::sol::autoStep] ne ""} {
        redraw
        after 45 ::ui::autoCompleteStep
    } else {
        set busy 0
        redraw
        if {[::sol::isWon]} victory
    }
}

proc ::ui::hint {} {
    variable busy; variable c; variable colors; variable W; variable H
    if {$busy} return
    $c delete hint
    set h [::sol::hint]
    if {$h eq ""} {
        tk_messageBox -parent . -icon info -title Hint \
            -message "No moves left. Try Undo or start a new game."
        return
    }
    if {$h eq "stock"} {
        set boxes [list [pileXY stock]]
    } else {
        lassign $h from idx to
        set boxes [list [lindex [cardPositions $from] $idx]]
        set tpos [cardPositions $to]
        if {[llength $tpos]} {
            lappend boxes [lindex $tpos end]
        } else {
            lappend boxes [pileXY $to]
        }
    }
    foreach b $boxes {
        lassign $b x y
        roundRect [expr {$x-3}] [expr {$y-3}] [expr {$x+$W+3}] [expr {$y+$H+3}] 8 \
            -fill "" -outline $colors(hint) -width 4 -tags hint
    }
    after 1400 [list $c delete hint]
}

# ================================================================ mouse

proc ::ui::itemAt {} {
    # Returns {card pile idx}, {slot pile}, or "".
    variable c; variable cardInfo
    foreach t [$c gettags current] {
        if {[string match k:* $t]} { return [list card {*}$cardInfo($t) $t] }
        if {[string match slot:* $t]} { return [list slot [string range $t 5 end]] }
    }
    return ""
}

proc ::ui::press {x y t} {
    variable busy; variable drag; variable lastClick; variable c
    if {$busy} return
    $c delete hint
    set drag {}
    set hit [itemAt]
    if {$hit eq ""} return
    lassign $hit kind pile idx tag
    if {$pile eq "stock"} { clickStock; return }
    if {$kind ne "card"} return

    set cards [::sol::pile $pile]
    set card [lindex $cards $idx]
    if {![::sol::isUp $card]} return
    if {$pile ne "waste" && ![string match t? $pile] && $idx != [llength $cards] - 1} return
    if {$pile eq "waste" && $idx != [llength $cards] - 1} return

    # Double-click: send the card to the best place.
    if {[dict get $lastClick tag] eq $tag && $t - [dict get $lastClick time] < 400} {
        dict set lastClick tag ""
        set to [::sol::bestTarget $pile $idx]
        if {$to ne "" && [::sol::move $pile $idx $to]} { afterMove }
        return
    }

    set tags {}
    for {set i $idx} {$i < [llength $cards]} {incr i} {
        lappend tags "k:$pile:$i"
        $c raise "k:$pile:$i"
    }
    set drag [dict create pile $pile idx $idx x $x y $y x0 $x y0 $y moved 0 tags $tags \
                  tag $tag time $t]
}

proc ::ui::motion {x y} {
    variable drag; variable c
    if {![llength $drag]} return
    set dx [expr {$x - [dict get $drag x]}]
    set dy [expr {$y - [dict get $drag y]}]
    foreach tg [dict get $drag tags] { $c move $tg $dx $dy }
    dict set drag x $x
    dict set drag y $y
    if {abs($x - [dict get $drag x0]) + abs($y - [dict get $drag y0]) > 4} {
        dict set drag moved 1
    }
}

proc ::ui::release {x y} {
    variable drag; variable lastClick; variable c
    if {![llength $drag]} return
    set d $drag
    set drag {}
    if {![dict get $d moved]} {
        # A plain click; remember it for double-click detection.
        set lastClick [dict create tag [dict get $d tag] time [dict get $d time]]
        redraw
        return
    }
    set lastClick {tag "" time 0}
    set from [dict get $d pile]
    set idx  [dict get $d idx]
    set target [dropTarget [$c bbox [lindex [dict get $d tags] 0]] $from $idx]
    if {$target ne "" && [::sol::move $from $idx $target]} {
        afterMove
    } else {
        redraw
    }
}

# Pick the legal destination that overlaps the dragged card the most.
proc ::ui::dropTarget {bbox from idx} {
    variable W; variable H; variable c
    if {![llength $bbox]} { return "" }
    lassign $bbox ax1 ay1 ax2 ay2
    set best ""; set bestArea 0
    foreach p {f0 f1 f2 f3 t0 t1 t2 t3 t4 t5 t6} {
        if {$p eq $from || ![::sol::canMove $from $idx $p]} continue
        lassign [pileXY $p] bx1 by1
        set bx2 [expr {$bx1 + $W}]
        set pos [cardPositions $p]
        set by2 [expr {([llength $pos] ? [lindex $pos end 1] : $by1) + $H}]
        set ox [expr {min($ax2, $bx2) - max($ax1, $bx1)}]
        set oy [expr {min($ay2, $by2) - max($ay1, $by1)}]
        if {$ox <= 0 || $oy <= 0} continue
        set area [expr {$ox * $oy}]
        if {$area > $bestArea} { set best $p; set bestArea $area }
    }
    return $best
}

# ================================================================ victory

proc ::ui::victory {} {
    variable busy; variable c; variable animCards; variable W; variable H
    stopTimer
    updateStatus
    set busy 1
    # Bouncing cards fly off the foundations, kings first.
    set animCards {}
    set queue {}
    for {set r 12} {$r >= 0} {incr r -1} {
        foreach f {f0 f1 f2 f3} { lappend queue [list $f $r] }
    }
    redraw
    # Replace the foundation stacks with single top cards the animation can peel.
    foreach f {f0 f1 f2 f3} {
        for {set i 0} {$i < 13} {incr i} { $c delete k:$f:$i }
        drawCard {*}[pileXY $f] [::sol::top $f] ftop:$f
        $c dtag ftop:$f card
    }
    launchCard $queue
    bind $c <ButtonPress-1> {::ui::stopAnimation; ::ui::victoryDialog}
}

proc ::ui::launchCard {queue} {
    variable c; variable animCards; variable busy; variable launchesLeft
    if {!$busy} return
    set launchesLeft [llength $queue]
    if {[llength $queue]} {
        lassign [lindex $queue 0] f r
        set card [lindex [::sol::pile $f] $r]
        lassign [pileXY $f] x y
        # Reveal the card underneath on the foundation, then launch this one.
        $c delete ftop:$f
        if {$r > 0} {
            drawCard $x $y [lindex [::sol::pile $f] [expr {$r - 1}]] ftop:$f
            $c dtag ftop:$f card
            if {[llength [$c find withtag fly]]} { $c lower ftop:$f fly }
        }
        set tag "fly[llength $queue]"
        drawCard $x $y $card [list fly $tag]
        $c dtag $tag card
        set vx [expr {(rand() < 0.5 ? -1 : 1) * (3 + rand() * 5)}]
        set vy [expr {-(rand() * 8)}]
        lappend animCards [list $tag $vx $vy]
        after 140 [list ::ui::launchCard [lrange $queue 1 end]]
    }
    if {[llength $queue] == 52} { animate }
}

proc ::ui::animate {} {
    variable c; variable animCards; variable busy; variable H
    if {!$busy} return
    set w [winfo width $c]; set h [winfo height $c]
    set keep {}
    foreach a $animCards {
        lassign $a tag vx vy
        set vy [expr {$vy + 0.9}]
        $c move $tag $vx $vy
        lassign [$c bbox $tag] x1 y1 x2 y2
        if {$y2 > $h} {
            $c move $tag 0 [expr {$h - $y2}]
            set vy [expr {-abs($vy) * 0.75}]
        }
        if {$x2 < 0 || $x1 > $w} {
            $c delete $tag
        } else {
            lappend keep [list $tag $vx $vy]
        }
    }
    set animCards $keep
    variable launchesLeft
    if {[llength $animCards] || $launchesLeft > 0} {
        after 25 ::ui::animate
    } else {
        after 600 ::ui::victoryDialog
    }
}

proc ::ui::stopAnimation {} {
    variable busy; variable c; variable animCards
    foreach id [after info] {
        set script [lindex [after info $id] 0]
        if {[string match "::ui::launchCard*" $script] || $script eq "::ui::animate"
            || $script eq "::ui::victoryDialog"} {
            after cancel $id
        }
    }
    set animCards {}
    set busy 0
    bind $c <ButtonPress-1> {::ui::press %x %y %t}
}

proc ::ui::victoryDialog {} {
    variable elapsed
    stopAnimation
    redraw
    set ans [tk_messageBox -parent . -icon info -type yesno -title "You Win!" \
        -message "Congratulations, you won!" \
        -detail [format "Score: %d\nMoves: %d\nTime: %s\n\nPlay again?" \
            [::sol::get score] [::sol::get moves] [fmtTime $elapsed]]]
    if {$ans eq "yes"} { newGame }
}

# ================================================================ help

proc ::ui::showHelp {} {
    tk_messageBox -parent . -icon info -title "How to Play" -message "Klondike Solitaire" -detail \
"Goal: build all four foundations (top right) up by suit from Ace to King.

Tableau: build down in alternating colours (red on black, black on red). \
Any face-up run of cards can be moved together. Only a King (or a run \
starting with a King) may fill an empty column. Face-down cards turn over \
when uncovered.

Stock: click it to deal one card (or three, in Draw Three mode) to the \
waste. When it is empty, click it again to turn the waste over.

Mouse:
  • Drag cards to move them.
  • Double-click a card to send it to a foundation or the best column.
  • Right-click to move every playable card to the foundations.

Keys: F2 new game, Ctrl+Z undo, H hint, A auto-complete, Space deal.

Scoring: +10 to foundation, +5 waste to tableau, +5 turning a card, \
-15 foundation to tableau, -100 (Draw One) or -20 (Draw Three) per \
recycle of the waste."
}

proc ::ui::showAbout {} {
    tk_messageBox -parent . -icon info -title About -message "Klondike Solitaire" \
        -detail "Written in Tcl/Tk [info patchlevel].\n\nTip: start a specific deal with\n  tclsh klondike.tcl -seed 12345 -draw 3"
}

# ================================================================ main

proc ::ui::main {argv} {
    variable drawMode
    set seed ""
    foreach {opt val} $argv {
        switch -- $opt {
            -draw {
                if {$val ni {1 3}} { puts stderr "-draw must be 1 or 3"; exit 1 }
                set drawMode $val
            }
            -seed {
                if {![string is integer -strict $val] || $val < 1} {
                    puts stderr "-seed must be a positive integer"; exit 1
                }
                set seed $val
            }
            default {
                puts stderr "usage: klondike.tcl ?-draw 1|3? ?-seed N?"
                exit 1
            }
        }
    }
    build
    startGame $seed
}

::ui::main $argv
