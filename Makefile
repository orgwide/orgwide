# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2026 Orgwide Contributors

export MAKE

.DEFAULT_GOAL := help
.PHONY: help init status issues prs automerge update pull push integration check-release release publish

help:
	@printf '%s\n' \
		'Run from orgwide/:' \
		'  make init           Clone missing repositories' \
		'  make status         Show local changes and missing checkouts' \
		'  make issues         Summarize issues across peer repositories' \
		'  make prs            Summarize pull requests across peer repositories' \
		'  make automerge      Cherry-pick eligible Dependabot PRs locally' \
		'  make update         Fast-forward clean checkouts' \
		'  make pull           Alias for make update' \
		'  make push           Push configured branches from clean checkouts' \
		'  make push VERSION=X.Y.Z  Push each release branch and signed tag together' \
		'  make integration    Test both extensions against a local build' \
		'  make check-release  Verify release versions and build the site' \
		'  make release VERSION=X.Y.Z  Check, commit and sign a local release' \
		'  make publish [VERSION=X.Y.Z]  Publish the pushed release' \
		'  make help           Show this help'

init status update pull push:
	./orgwide $@

issues prs automerge:
	@./orgwide $@

integration check-release release publish:
	bash scripts/integration.sh $@
