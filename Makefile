# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2027 Orgwide Contributors

CARGO ?= cargo
MANDOC ?= mandoc
SHELLCHECK ?= shellcheck
PREFIX ?= /usr/local
PLATFORMS ?=
VERSION ?=
export CARGO MAKE PLATFORMS VERSION

.PHONY: help all check clippy test ci format install uninstall package release clean

help: ## Show this help
	@awk -F ':[^#]*## ?' '/^[a-z]+:[^#]*##/ { printf "  make %-12s %s\n", $$1, $$2 }' Makefile

all: ## Build Orgwide
	$(CARGO) build --locked

check: ## Check formatting, packaging scripts and documentation
	$(CARGO) fmt --all --check
	$(SHELLCHECK) -x scripts/*.sh scripts/host/linux/*.sh
	cd examples/landstrip/scripts && $(SHELLCHECK) -x integration.sh check-release.sh version.sh integrity.sh
	$(MANDOC) -T lint man/man1/orgwide.1
	@awk 'length > 80 { print FILENAME ":" FNR ": over 80 columns"; bad = 1 } \
		END { exit bad }' README.md docs/build.md examples/landstrip/README.md

clippy: ## Lint all Rust targets
	$(CARGO) clippy --locked --all-targets -- -D warnings

test: ## Run Cargo tests
	$(CARGO) test --locked

ci: check clippy test all ## Run checks and exercise the CLI
	$(CARGO) run --locked --quiet -- --version
	$(CARGO) run --locked --quiet -- --help >/dev/null

format: ## Format Rust sources
	$(CARGO) fmt --all

install: ## Install the executable and manual under PREFIX
	$(CARGO) build --locked --release --target-dir target
	install -d "$(DESTDIR)$(PREFIX)/bin" "$(DESTDIR)$(PREFIX)/share/man/man1"
	install -m 755 target/release/orgwide "$(DESTDIR)$(PREFIX)/bin/"
	install -m 644 man/man1/orgwide.1 "$(DESTDIR)$(PREFIX)/share/man/man1/"

uninstall: ## Remove the installed executable and manual
	rm -f "$(DESTDIR)$(PREFIX)/bin/orgwide" "$(DESTDIR)$(PREFIX)/share/man/man1/orgwide.1"

package: ## Package native binaries from HEAD for PLATFORMS
	bash scripts/package.sh

release: ## Validate and sign VERSION=X.Y.Z locally
	bash scripts/release.sh

clean: ## Remove build outputs and artifacts
	$(CARGO) clean
	rm -rf artifacts
