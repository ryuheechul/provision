JUST := just --justfile just.md

# It's too complicated to use Makefile syntax to achieve automatic cleaning of port-forwarding;
# so it's delegated to ./just.md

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
