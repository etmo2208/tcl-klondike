# Thin wrapper around build.tcl (which works without make too).
TCLSH  ?= tclsh
PREFIX ?= $(HOME)/.local

.PHONY: all test build run install uninstall clean
all:
	$(TCLSH) build.tcl
test:
	$(TCLSH) build.tcl test
build:
	$(TCLSH) build.tcl build
run: build
	./dist/klondike $(ARGS)
install:
	$(TCLSH) build.tcl install $(PREFIX)
uninstall:
	$(TCLSH) build.tcl uninstall $(PREFIX)
clean:
	$(TCLSH) build.tcl clean
