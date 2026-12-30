JUST := just --justfile just.md

.DEFAULT_GOAL := help

.PHONY: install
install:
	mise install

.PHONY: doctor
doctor:
	mise doctor

.PHONY: help
help:
	@$(JUST) --list --unsorted

%:
	@$(JUST) $@
