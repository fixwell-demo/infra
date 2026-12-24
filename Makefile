.DEFAULT_GOAL := help
.NOTPARALLEL:
SHELL := /bin/bash

PYTHON ?= python3.12
VENV := .venv
STAMP := $(VENV)/.installed

export RUN_AS := $(shell id -u):$(shell id -g)
TOOL := docker compose -f tools/compose.yml run --rm -T

.PHONY: help venv check test fmt fmt-fix validate tftest tf-init tf-plan tf-apply inventory tflint ansible-lint shellcheck trivy gitleaks audit test-traefik test-deploy-policy provision

help: ## Show this help
	@awk -F':.*## ' '/^[a-z-]+:.*## / {printf "  %-14s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

venv: $(STAMP) ## Create the Python virtualenv with the pinned tools

$(STAMP): requirements.txt
	$(PYTHON) -m venv --clear $(VENV)
	$(VENV)/bin/pip install --quiet --require-hashes -r requirements.txt
	touch $@

check: fmt validate tftest tflint ansible-lint shellcheck trivy gitleaks audit ## Run every static check

test: test-deploy-policy test-traefik test-backup test-backup-demo test-ansible ## Run every test that starts containers

fmt: ## Check Terraform formatting
	$(TOOL) terraform fmt -check -recursive -diff

fmt-fix: ## Rewrite Terraform files to the canonical format
	$(TOOL) terraform fmt -recursive

validate: ## Validate the Terraform configuration
	$(TOOL) terraform init -backend=false -input=false -lockfile=readonly
	$(TOOL) terraform validate

tftest: ## Test the Terraform code against mocked providers
	$(TOOL) terraform init -backend=false -input=false -lockfile=readonly
	$(TOOL) terraform test

tf-init: ## Connect Terraform to the remote state (needs terraform/backend.hcl)
	@test -f terraform/backend.hcl || { \
		echo "terraform/backend.hcl is missing: copy terraform/backend.example.hcl and fill it in." >&2; exit 1; }
	$(TOOL) terraform init -input=false -lockfile=readonly -backend-config=backend.hcl

# The old plan is removed first and after a successful apply, so a plan that
# failed to build can never leave an earlier one behind to be applied.
tf-plan: ## Save a plan to terraform/fixwell.tfplan
	rm -f terraform/fixwell.tfplan
	$(TOOL) terraform plan -input=false -out=fixwell.tfplan

tf-apply: ## Apply the saved plan
	$(TOOL) terraform apply -input=false fixwell.tfplan
	rm -f terraform/fixwell.tfplan

# Assigned first, so a failed or empty output leaves no half-written inventory.
inventory: ## Write the Ansible inventory from the Terraform outputs
	ip="$$($(TOOL) terraform output -raw server_ipv4)" \
		&& user="$$($(TOOL) terraform output -raw admin_user)" \
		&& [ -n "$$ip" ] && [ -n "$$user" ] \
		&& printf '[fixwell]\nfixwell-server ansible_host=%s ansible_user=%s fixwell_admin_user=%s\n' \
			"$$ip" "$$user" "$$user" \
			> ansible/inventory/hosts.ini

# .env is read line by line and never evaluated, so no value is run by a shell or
# shows up in Make's output. Extra ansible-playbook arguments go in ARGS.
provision: $(STAMP) ## Configure the real server with Ansible (needs the inventory and .env)
	@test -f ansible/inventory/hosts.ini || { \
		echo "ansible/inventory/hosts.ini is missing: run 'make inventory' (or copy hosts.example.ini)." >&2; exit 1; }
	@if [ -f .env ]; then \
		while IFS= read -r line || [ -n "$$line" ]; do \
			line="$${line%$$'\r'}"; name="$${line%%=*}"; value="$${line#*=}"; \
			[[ "$$line" == *=* && "$$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$$ && -n "$$value" ]] || continue; \
			if [[ "$$value" == \"*\" || "$$value" == \'*\' ]]; then value="$${value:1:$${#value}-2}"; fi; \
			export "$$name=$$value"; \
		done < .env; \
	fi; \
	cd ansible && PATH="$(CURDIR)/$(VENV)/bin:$$PATH" ansible-playbook site.yml $(ARGS)

tflint: ## Lint Terraform
	$(TOOL) tflint --init --config=/workspace/terraform/.tflint.hcl
	$(TOOL) tflint --recursive --config=/workspace/terraform/.tflint.hcl

# Run from the root so .ansible-lint applies; syntax checks need the venv on PATH.
ansible-lint: $(STAMP) ## Lint the Ansible code
	PATH="$(CURDIR)/$(VENV)/bin:$$PATH" ANSIBLE_CONFIG=ansible/ansible.cfg ansible-lint ansible

shellcheck: ## Lint the shell scripts
	git ls-files -z --cached --others --exclude-standard '*.sh' 'ansible/roles/*/files/fixwell-*' 'backups/fixwell-*' | xargs -0 $(TOOL) shellcheck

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
			--exit-code 1 --severity HIGH,CRITICAL \
			--ignorefile .trivyignore.yaml .'

# A linked worktree keeps its history outside the mounted directory: say that the
# history scan is skipped there instead of reporting zero commits as clean.
gitleaks: ## Scan the git history and the working tree for secrets
	@if [ -d .git ]; then \
		$(TOOL) gitleaks git --redact --no-banner --verbose .; \
	else \
		echo "gitleaks: linked worktree, history scan skipped (CI scans the history)" >&2; \
	fi
	set -o pipefail; $(TREE) \
		| $(TOOL) --entrypoint sh gitleaks -c '$(UNPACK) && gitleaks dir --redact --no-banner --verbose .'

audit: $(STAMP) ## Check the Python dependencies for known vulnerabilities
	$(VENV)/bin/pip-audit -r requirements.txt

test-deploy-policy: ## Check which Compose files the deploy script accepts (no containers)
	bash ansible/roles/deploy/tests/policy.sh

test-traefik: ## Start the local Traefik stack and check headers, rate limit and exposure
	bash traefik/tests/headers.sh

.PHONY: test-ansible test-backup test-backup-demo

test-backup: ## Back up a seeded database, destroy it, restore it and compare
	bash backups/tests/restore.sh

test-backup-demo: ## Run the reset and backup services of the backup-demo example
	bash examples/backup-demo/tests/run.sh

# Molecule and its playbooks call ansible tools by name, hence the venv on PATH.
test-ansible: $(STAMP) ## Converge the Ansible roles twice in a throwaway container and verify it
	cd ansible && PATH="$(CURDIR)/$(VENV)/bin:$$PATH" molecule test
