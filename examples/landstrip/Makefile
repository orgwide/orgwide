# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2026 Orgwide Contributors

ORGWIDE ?= orgwide
WORKSPACE ?= ..
export MAKE ORGWIDE WORKSPACE
peers = "$(ORGWIDE)" -C "$(WORKSPACE)" --config "$(CURDIR)/peers.config"

.DEFAULT_GOAL := help
.PHONY: help init status verify issues prs automerge update pull push integration check-release release publish

help:
	@printf '%s\n' 'Set WORKSPACE to the directory containing the checkouts (default: ..).'
	@printf '  make %-23s  %s\n' \
		'init' 'Clone missing repositories' \
		'verify' 'Check local branches, remotes and working trees' \
		'status' 'Show local changes and missing checkouts' \
		'issues' 'Summarize issues across peer repositories' \
		'prs' 'Summarize pull requests across peer repositories' \
		'automerge' 'Cherry-pick eligible Dependabot PRs locally' \
		'update' 'Fast-forward clean checkouts' \
		'pull' 'Alias for make update' \
		'push' 'Push configured branches from clean checkouts' \
		'push VERSION=X.Y.Z' 'Push each release branch and signed tag together' \
		'integration' 'Test both extensions against a local build' \
		'check-release' 'Verify release versions and build the site' \
		'release VERSION=X.Y.Z' 'Check, commit and sign a local release' \
		'publish [VERSION=X.Y.Z]' 'Publish the pushed release' \
		'help' 'Show this help'

init status verify update pull issues prs automerge:
	@$(peers) $@

push:
ifdef VERSION
	bash scripts/integration.sh push
else
	@$(peers) push
endif

integration check-release release publish:
	bash scripts/integration.sh $@
