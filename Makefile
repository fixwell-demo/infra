.DEFAULT_GOAL := help
.NOTPARALLEL:
SHELL := /bin/bash

PYTHON ?= python3.12
VENV := .venv
STAMP := $(VENV)/.installed

export RUN_AS := $(shell id -u):$(shell id -g)
TOOL := docker compose -f tools/compose.yml run --rm -T

.PHONY: help venv check test fmt fmt-fix validate tflint ansible-lint shellcheck trivy gitleaks audit test-traefik

help: ## Show this help
	@awk -F':.*## ' '/^[a-z-]+:.*## / {printf "  %-14s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

venv: $(STAMP) ## Create the Python virtualenv with the pinned tools

$(STAMP): requirements.txt
	$(PYTHON) -m venv --clear $(VENV)
	$(VENV)/bin/pip install --quiet --require-hashes -r requirements.txt
	touch $@

check: fmt validate tflint ansible-lint shellcheck trivy gitleaks audit ## Run every static check

test: test-traefik ## Run every test that starts containers

fmt: ## Check Terraform formatting
	$(TOOL) terraform fmt -check -recursive -diff

fmt-fix: ## Rewrite Terraform files to the canonical format
	$(TOOL) terraform fmt -recursive

validate: ## Validate the Terraform configuration
	$(TOOL) terraform init -backend=false -input=false -lockfile=readonly
	$(TOOL) terraform validate

tflint: ## Lint Terraform
	$(TOOL) tflint --init --config=/workspace/terraform/.tflint.hcl
	$(TOOL) tflint --recursive --config=/workspace/terraform/.tflint.hcl

# Run from the root so .ansible-lint applies; syntax checks need the venv on PATH.
ansible-lint: $(STAMP) ## Lint the Ansible code
	PATH="$(CURDIR)/$(VENV)/bin:$$PATH" ANSIBLE_CONFIG=ansible/ansible.cfg ansible-lint ansible

shellcheck: ## Lint the shell scripts
	git ls-files -z --cached --others --exclude-standard '*.sh' | xargs -0 $(TOOL) shellcheck

# Scanners that walk a directory get a copy of the files that are tracked or not
# ignored, so files such as .env never reach them and a laptop sees what CI sees.
TREE = git ls-files -z --cached --others --exclude-standard \
	| while IFS= read -r -d '' f; do if [ -e "$$f" ]; then printf '%s\0' "$$f"; fi; done \
	| COPYFILE_DISABLE=1 tar --null -T - -cf -
UNPACK := mkdir /tmp/tree && tar -xf - -C /tmp/tree && cd /tmp/tree

trivy: ## Scan for insecure configuration
	set -o pipefail; $(TREE) \
		| $(TOOL) --entrypoint sh trivy -c '$(UNPACK) && trivy config \
			--skip-check-update --skip-version-check --disable-telemetry \
			--exit-code 1 --severity HIGH,CRITICAL .'

gitleaks: ## Scan the git history and the working tree for secrets
	$(TOOL) gitleaks git --redact --no-banner --verbose .
	set -o pipefail; $(TREE) \
		| $(TOOL) --entrypoint sh gitleaks -c '$(UNPACK) && gitleaks dir --redact --no-banner --verbose .'

audit: $(STAMP) ## Check the Python dependencies for known vulnerabilities
	$(VENV)/bin/pip-audit -r requirements.txt

test-traefik: ## Start the local Traefik stack and check headers, rate limit and exposure
	bash traefik/tests/headers.sh
