# Klondike Solitaire (Tcl/Tk)

## Requirements

Tcl 8.6+ and Tk. On Fedora: `sudo dnf install tcl tk`

## Build & run

```sh
make                         # run tests + build dist/klondike
make run                     # build and play (make run ARGS="-draw 3")
make install                 # install game + icon + GNOME menu entry under ~/.local
make uninstall               # remove them again

# Without make:
tclsh build.tcl              # run tests + build dist/klondike
./dist/klondike              # play
./dist/klondike -draw 3      # Draw Three mode
./dist/klondike -seed 12345  # replay a specific deal

tclsh klondike.tcl           # or run straight from source
tclsh build.tcl install      # same as make install
```

## How to play

- **Drag** cards (or face-up runs) between piles.
- **Click the stock** to deal; click the empty stock to recycle the waste.
- **Double-click** a card to send it to a foundation, or the best column.
- **Right-click** to move every playable card to the foundations.
- **Keys:** F2 new game, Ctrl+Z undo, H hint, A auto-complete, Space deal, Ctrl+Q quit.

Auto-complete starts on its own once every card is face up. Scoring follows
the standard rules: +10 to a foundation, +5 from waste to tableau, +5 for
turning a card over, −15 for moving a card off a foundation, and −100 (Draw
One) or −20 (Draw Three) each time you recycle the waste.

## Layout

- `lib/game.tcl`: rules engine (pure Tcl, no Tk).
- `klondike.tcl`: Tk user interface.
- `tests/game.test`: tcltest suite for the engine.
- `icons/tcl-klondike.svg`: application icon, also used as the window icon.
- `data/tcl-klondike.desktop.in`: menu entry template (`@BIN@` is filled in at install).
- `build.tcl`: test, bundle, install and uninstall helper; `Makefile` wraps it.

## What `make install` puts where

| File | Purpose |
|---|---|
| `~/.local/bin/klondike` | the game (single self-contained script) |
| `~/.local/share/icons/hicolor/scalable/apps/tcl-klondike.svg` | menu icon |
| `~/.local/share/applications/tcl-klondike.desktop` | GNOME menu entry |

Use `make install PREFIX=/some/dir` to install elsewhere. The menu entry runs the
game by absolute path, so it works even if `~/.local/bin` isn't on your PATH.
