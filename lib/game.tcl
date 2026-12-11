# game.tcl -- Klondike Solitaire rules engine (pure Tcl, no Tk).
#
# A card is a 3-element list {rank suit faceUp}:
#   rank   1..13 (Ace..King)
#   suit   one of s h d c
#   faceUp 0 or 1
#
# The whole game lives in one dict, ::sol::S, with these keys:
#   stock waste f0 f1 f2 f3 t0 t1 t2 t3 t4 t5 t6   -- piles (lists, top = end)
#   score moves passes draw seed
#
# Undo is implemented by snapshotting that dict before every change.

namespace eval ::sol {
    variable S       [dict create]
    variable history {}
    variable foundations {f0 f1 f2 f3}
    variable tableaus    {t0 t1 t2 t3 t4 t5 t6}
}

# ---------------------------------------------------------------- card helpers

proc ::sol::rank  {card} { lindex $card 0 }
proc ::sol::suit  {card} { lindex $card 1 }
proc ::sol::isUp  {card} { lindex $card 2 }
proc ::sol::color {card} {
    expr {[lindex $card 1] in {h d} ? "red" : "black"}
}
proc ::sol::faceUp   {card} { lreplace $card 2 2 1 }
proc ::sol::faceDown {card} { lreplace $card 2 2 0 }

proc ::sol::rankLabel {rank} {
    lindex {? A 2 3 4 5 6 7 8 9 10 J Q K} $rank
}

proc ::sol::cardName {card} {
    set names {? Ace 2 3 4 5 6 7 8 9 10 Jack Queen King}
    set suits {s Spades h Hearts d Diamonds c Clubs}
    return "[lindex $names [rank $card]] of [dict get $suits [suit $card]]"
}

# ---------------------------------------------------------------- deck / deal

proc ::sol::newDeck {} {
    set deck {}
    foreach s {s h d c} {
        for {set r 1} {$r <= 13} {incr r} {
            lappend deck [list $r $s 0]
        }
    }
    return $deck
}

# Deterministic shuffle: the same seed always gives the same deal.
# Uses a private LCG so it doesn't disturb (or depend on) Tcl's rand().
proc ::sol::shuffle {deck seed} {
    set state [expr {$seed & 0x7fffffff}]
    for {set i [expr {[llength $deck] - 1}]} {$i > 0} {incr i -1} {
        set state [expr {(1103515245 * $state + 12345) & 0x7fffffff}]
        set j [expr {($state >> 8) % ($i + 1)}]
        set tmp [lindex $deck $i]
        lset deck $i [lindex $deck $j]
        lset deck $j $tmp
    }
    return $deck
}

proc ::sol::randomSeed {} {
    expr {(([clock microseconds] ^ ([pid] << 16)) % 999999) + 1}
}

# Start a new game. draw is 1 or 3.
proc ::sol::newGame {{seed ""} {draw 1}} {
    variable S
    variable history
    if {$seed eq ""} { set seed [randomSeed] }
    if {$draw ni {1 3}} { error "draw must be 1 or 3" }

    set deck [shuffle [newDeck] $seed]
    set S [dict create stock {} waste {} score 0 moves 0 passes 0 \
               draw $draw seed $seed]
    foreach p {f0 f1 f2 f3 t0 t1 t2 t3 t4 t5 t6} { dict set S $p {} }

    # Deal row by row: column i gets i+1 cards, the last one face up.
    set n 0
    for {set row 0} {$row < 7} {incr row} {
        for {set col $row} {$col < 7} {incr col} {
            set card [lindex $deck $n]
            incr n
            if {$col == $row} { set card [faceUp $card] }
            dict lappend S t$col $card
        }
    }
    dict set S stock [lrange $deck $n end]
    set history {}
    return $seed
}

# ---------------------------------------------------------------- accessors

proc ::sol::pile {name}  { variable S; dict get $S $name }
proc ::sol::get  {key}   { variable S; dict get $S $key }
proc ::sol::top  {name}  { lindex [pile $name] end }
proc ::sol::canUndo {}   { variable history; expr {[llength $history] > 0} }

proc ::sol::isFoundation {p} { string match {f[0-3]} $p }
proc ::sol::isTableau    {p} { string match {t[0-6]} $p }

# ---------------------------------------------------------------- undo

proc ::sol::checkpoint {} {
    variable S
    variable history
    lappend history $S
    # Keep memory bounded.
    if {[llength $history] > 1000} { set history [lrange $history end-999 end] }
}

proc ::sol::undo {} {
    variable S
    variable history
    if {![llength $history]} { return 0 }
    set S [lindex $history end]
    set history [lrange $history 0 end-1]
    return 1
}

proc ::sol::addScore {delta} {
    variable S
    set v [expr {[dict get $S score] + $delta}]
    dict set S score [expr {$v < 0 ? 0 : $v}]
}

# ---------------------------------------------------------------- rules

# Can the cards of pile $from, starting at index $idx, be moved onto $to?
proc ::sol::canMove {from idx to} {
    variable S
    if {$from eq $to} { return 0 }
    if {![dict exists $S $from] || ![dict exists $S $to]} { return 0 }
    if {$from eq "stock" || $to in {stock waste}} { return 0 }

    set src [dict get $S $from]
    set n [llength $src]
    if {$idx < 0 || $idx >= $n} { return 0 }
    # Only the top card may leave the waste or a foundation.
    if {($from eq "waste" || [isFoundation $from]) && $idx != $n - 1} { return 0 }

    set card [lindex $src $idx]
    if {![isUp $card]} { return 0 }
    set count [expr {$n - $idx}]
    set dst [dict get $S $to]

    if {[isFoundation $to]} {
        if {$count != 1} { return 0 }
        if {![llength $dst]} { return [expr {[rank $card] == 1}] }
        set t [lindex $dst end]
        return [expr {[suit $t] eq [suit $card] && [rank $card] == [rank $t] + 1}]
    }
    if {[isTableau $to]} {
        if {![llength $dst]} { return [expr {[rank $card] == 13}] }
        set t [lindex $dst end]
        return [expr {[isUp $t] && [color $t] ne [color $card]
                      && [rank $card] == [rank $t] - 1}]
    }
    return 0
}

# Perform a move. Returns 1 on success, 0 if illegal.
proc ::sol::move {from idx to} {
    variable S
    if {![canMove $from $idx $to]} { return 0 }
    checkpoint

    set src [dict get $S $from]
    set moving [lrange $src $idx end]
    dict set S $from [lrange $src 0 [expr {$idx - 1}]]
    dict set S $to [concat [dict get $S $to] $moving]

    # Standard (Windows-style) scoring.
    if {[isFoundation $to] && ![isFoundation $from]} {
        addScore 10
    } elseif {$from eq "waste" && [isTableau $to]} {
        addScore 5
    } elseif {[isFoundation $from] && [isTableau $to]} {
        addScore -15
    }

    # Turn over a newly exposed face-down tableau card.
    if {[isTableau $from]} {
        set rest [dict get $S $from]
        if {[llength $rest] && ![isUp [lindex $rest end]]} {
            lset rest end [faceUp [lindex $rest end]]
            dict set S $from $rest
            addScore 5
        }
    }
    dict incr S moves
    return 1
}

# Click on the stock: deal draw-count cards to the waste, or recycle the waste.
# Returns "draw", "recycle" or "" (nothing to do).
proc ::sol::drawStock {} {
    variable S
    set stock [dict get $S stock]
    set waste [dict get $S waste]
    if {![llength $stock]} {
        if {![llength $waste]} { return "" }
        checkpoint
        set new {}
        for {set i [expr {[llength $waste] - 1}]} {$i >= 0} {incr i -1} {
            lappend new [faceDown [lindex $waste $i]]
        }
        dict set S stock $new
        dict set S waste {}
        dict incr S passes
        addScore [expr {[dict get $S draw] == 1 ? -100 : -20}]
        dict incr S moves
        return recycle
    }
    checkpoint
    for {set i 0} {$i < [dict get $S draw] && [llength $stock]} {incr i} {
        lappend waste [faceUp [lindex $stock end]]
        set stock [lrange $stock 0 end-1]
    }
    dict set S stock $stock
    dict set S waste $waste
    dict incr S moves
    return draw
}

# ---------------------------------------------------------------- queries

proc ::sol::foundationCount {} {
    variable foundations
    set n 0
    foreach f $foundations { incr n [llength [pile $f]] }
    return $n
}

proc ::sol::isWon {} { expr {[foundationCount] == 52} }

# Which foundation (if any) will accept the top card of $from?
proc ::sol::foundationFor {from} {
    variable foundations
    set n [llength [pile $from]]
    if {!$n} { return "" }
    foreach f $foundations {
        if {[canMove $from [expr {$n - 1}] $f]} { return $f }
    }
    return ""
}

# Best destination for a "double-click" on card idx of pile $from.
# Prefers foundations, then non-empty tableau columns, then empty columns.
proc ::sol::bestTarget {from idx} {
    variable tableaus
    set n [llength [pile $from]]
    if {$idx == $n - 1 && ![isFoundation $from]} {
        set f [foundationFor $from]
        if {$f ne ""} { return $f }
    }
    set empty ""
    foreach t $tableaus {
        if {![canMove $from $idx $t]} continue
        if {[llength [pile $t]]} { return $t }
        # Moving a king that is already at the bottom of a column is pointless.
        if {$empty eq "" && !([isTableau $from] && $idx == 0)} { set empty $t }
    }
    return $empty
}

# True once nothing is hidden: the rest of the game can be played automatically.
proc ::sol::canAutoComplete {} {
    variable tableaus
    if {[isWon]} { return 0 }
    if {[llength [pile stock]] || [llength [pile waste]]} { return 0 }
    foreach t $tableaus {
        foreach card [pile $t] {
            if {![isUp $card]} { return 0 }
        }
    }
    return 1
}

# Move the lowest-ranked available card to a foundation. Returns the move
# made as {from to}, or "" if no card can go up.
proc ::sol::autoStep {} {
    variable tableaus
    set best ""
    set bestRank 99
    foreach p [list waste {*}$tableaus] {
        set f [foundationFor $p]
        if {$f eq ""} continue
        set r [rank [top $p]]
        if {$r < $bestRank} { set best [list $p $f]; set bestRank $r }
    }
    if {$best eq ""} { return "" }
    lassign $best p f
    move $p [expr {[llength [pile $p]] - 1}] $f
    return $best
}

# Suggest a useful move. Returns {from idx to}, {stock}, or "" if stuck.
proc ::sol::hint {} {
    variable tableaus
    # 1. Anything to a foundation.
    foreach p [list waste {*}$tableaus] {
        set f [foundationFor $p]
        if {$f ne ""} { return [list $p [expr {[llength [pile $p]] - 1}] $f] }
    }
    # 2. Tableau moves that reveal a face-down card, or free a column for a king.
    foreach p $tableaus {
        set cards [pile $p]
        for {set i 0} {$i < [llength $cards]} {incr i} {
            if {![isUp [lindex $cards $i]]} continue
            # i is the first face-up card in this column
            foreach t $tableaus {
                if {![canMove $p $i $t]} continue
                if {$i > 0} { return [list $p $i $t] }
                # Whole column moves: only worthwhile onto a non-empty column.
                if {[llength [pile $t]]} { return [list $p $i $t] }
            }
            break
        }
    }
    # 3. Waste card to the tableau.
    set n [llength [pile waste]]
    if {$n} {
        set t [bestTarget waste [expr {$n - 1}]]
        if {$t ne ""} { return [list waste [expr {$n - 1}] $t] }
    }
    # 4. Otherwise, turn the stock.
    if {[llength [pile stock]] || [llength [pile waste]]} { return stock }
    return ""
}
