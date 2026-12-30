SHELL := /bin/bash

default: help;
ROOT_DIR:=$(shell dirname $(realpath $(firstword $(MAKEFILE_LIST))))

PLAYBOOK := autobott-k8s.yaml

# The autobott repo, checked out next to this one: it installs the clusters this repo deploys to (k3s role) and
# owns the vagrant VMs with their sample inventory. Override it if it lives elsewhere: AUTOBOTT=<path>.
AUTOBOTT ?= ../autobott

# ======================================================================================

##@ Prepare
SOPS_VERSION ?= v3.13.3

# Interpreter used to build ./venv, defaulting to the system python3 (not pinned).
# 'make prepare' recreates the venv whenever it was built for a different Python
# version than the current one (e.g. after an OS upgrade bumps python3). Override
# only for a one-off, e.g. 'make prepare PYTHON=python3.12'.
PYTHON ?= python3

check-tools: ## Verify sops & age are installed; offer to install them if missing
	@missing=""; \
	for tool in sops age; do \
		command -v $$tool >/dev/null 2>&1 || missing="$$missing $$tool"; \
	done; \
	if [ -z "$$missing" ]; then \
		echo "Required tools found: sops, age."; \
		exit 0; \
	fi; \
	echo "Missing required tool(s):$$missing"; \
	if [ ! -t 0 ]; then \
		echo "Non-interactive shell; cannot prompt. Install manually:" >&2; \
		echo "  age  -> sudo apt install age" >&2; \
		echo "  sops -> https://github.com/getsops/sops/releases ($(SOPS_VERSION) .deb)" >&2; \
		exit 1; \
	fi; \
	read -r -p "Install the missing tool(s) now? [y/N] " ans; \
	case "$$ans" in \
		[yY]|[yY][eE][sS]) ;; \
		*) echo "Aborted. Install the tool(s) and re-run 'make prepare'."; exit 1 ;; \
	esac; \
	for tool in $$missing; do \
		case "$$tool" in \
			age) \
				echo ">> Installing age via apt ..."; \
				sudo apt-get update && sudo apt-get install -y age || exit 1; \
				;; \
			sops) \
				ver="$(SOPS_VERSION)"; arch=$$(dpkg --print-architecture); \
				deb="sops_$${ver#v}_$${arch}.deb"; \
				url="https://github.com/getsops/sops/releases/download/$${ver}/$${deb}"; \
				echo ">> Installing sops $${ver} ($${arch}) from GitHub releases ..."; \
				tmp=$$(mktemp -d); \
				if command -v curl >/dev/null 2>&1; then \
					curl -fLo "$$tmp/$$deb" "$$url"; \
				elif command -v wget >/dev/null 2>&1; then \
					wget -qO "$$tmp/$$deb" "$$url"; \
				else \
					echo "Error: need curl or wget to download sops." >&2; rm -rf "$$tmp"; exit 1; \
				fi && sudo apt-get install -y "$$tmp/$$deb" || { rm -rf "$$tmp"; echo "Error: sops install failed." >&2; exit 1; }; \
				rm -rf "$$tmp"; \
				;; \
		esac; \
	done; \
	for tool in sops age; do \
		command -v $$tool >/dev/null 2>&1 || { echo "Error: $$tool still not found after install." >&2; exit 1; }; \
	done; \
	echo "All required tools installed."

prepare: check-tools ## Prepare the ansible environment (recreates ./venv if it's incompatible with the current Python)
	@command -v $(PYTHON) >/dev/null 2>&1 || { \
		echo "Error: '$(PYTHON)' not found; install it or pass PYTHON=..., e.g. 'make prepare PYTHON=python3'." >&2; exit 1; }
	@cur=$$($(PYTHON) -c 'import sys; print("%d.%d" % sys.version_info[:2])'); \
	if [ -f ./venv/pyvenv.cfg ]; then \
		venvver=$$(sed -n 's/^version *= *\([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' ./venv/pyvenv.cfg); \
		if [ "$$venvver" != "$$cur" ]; then \
			echo ">> ./venv was built for Python $${venvver:-unknown}, current $(PYTHON) is $$cur; recreating"; \
			rm -rf ./venv; \
		fi; \
	elif [ -d ./venv ]; then \
		echo ">> ./venv is incomplete (no pyvenv.cfg); recreating"; \
		rm -rf ./venv; \
	fi; \
	if [ ! -d ./venv ]; then \
		echo ">> creating ./venv with $(PYTHON) ($$cur)"; \
		$(PYTHON) -m venv ./venv; \
	fi
	@source venv/bin/activate && pip install -r ./requirements.txt
	@source venv/bin/activate && ansible-galaxy collection install community.sops
	@echo
	@echo "Don't forget to activate the Venv with 'source venv/bin/activate'"


# INV: the same inventory as autobott, the one you run autobott with. Required, there is no default: autobott's
# vagrant VM has its own targets (see Vagrant below).


##@ Run
run: ## run playbook, env Vars: INV=inventory_path (required), HOST=<host>, TAG=<tag>
	@if [ -z "$(INV)" ]; then \
		echo "Error: Missing required parameter 'INV' (for autobott's k3s vagrant VM: make vagrant-run)" >&2; \
		exit 1; \
	fi && \
	echo "Running with inventory: $(INV)" && \
	. ./venv/bin/activate && \
	TAG_VAL=$$( [ -n "$$TAG" ] && echo "-t $$TAG" || echo "" ) && \
	HOST_VAL=$$( [ -n "$(HOST)" ] && echo "-l $(HOST)" || echo "" ) && \
	echo "Using tag: $$TAG_VAL" && \
	echo "Using host: $$HOST_VAL" && \
	ansible-playbook -i $(INV) $$TAG_VAL $$HOST_VAL $(PLAYBOOK)

run-verbose: ## run playbook in verbose mode, env Vars: INV=inventory_path (required), HOST=<host>, TAG=<tag>
	@if [ -z "$(INV)" ]; then \
		echo "Error: Missing required parameter 'INV' (for autobott's k3s vagrant VM: make vagrant-run-verbose)" >&2; \
		exit 1; \
	fi && \
	echo "Running with inventory: $(INV)" && \
	. ./venv/bin/activate && \
	TAG_VAL=$$( [ -n "$$TAG" ] && echo "-t $$TAG" || echo "" ) && \
	HOST_VAL=$$( [ -n "$(HOST)" ] && echo "-l $(HOST)" || echo "" ) && \
	echo "Using tag: $$TAG_VAL" && \
	echo "Using host: $$HOST_VAL" && \
	ansible-playbook -vvv -i $(INV) $$TAG_VAL $$HOST_VAL $(PLAYBOOK)

# 'run-local' reads INV/HOST/TAG (and optional EXTRA_ARGS / SOPS_AGE_KEY_FILE) from a
# git-ignored env file so you don't retype them on every 'make run'. Copy
# run-local.env.example -> run-local.env and edit it. Override the file: RUN_LOCAL_FILE=<path>.
# Any of INV/HOST/TAG/EXTRA_ARGS/SOPS_AGE_KEY_FILE passed on the command line
# (e.g. 'make run-local TAG=role_k8s_samplecontent') takes precedence over the env file.
RUN_LOCAL_FILE ?= run-local.env

run-local: ## run playbook with INV/HOST/TAG from a git-ignored env file (default: run-local.env)
	@if [ ! -f "$(RUN_LOCAL_FILE)" ]; then \
		echo "Error: '$(RUN_LOCAL_FILE)' not found." >&2; \
		echo "       Create it from the template:  cp run-local.env.example $(RUN_LOCAL_FILE)" >&2; \
		exit 1; \
	fi
	@_INV_CLI="$$INV"; _HOST_CLI="$$HOST"; _TAG_CLI="$$TAG"; _EXTRA_CLI="$$EXTRA_ARGS"; _SOPS_CLI="$(SOPS_AGE_KEY_FILE_CLI)"; \
	unset SOPS_AGE_KEY_FILE; \
	set -a; . "$(CURDIR)/$(RUN_LOCAL_FILE)"; set +a; \
	INV="$${_INV_CLI:-$$INV}"; HOST="$${_HOST_CLI:-$$HOST}"; TAG="$${_TAG_CLI:-$$TAG}"; \
	EXTRA_ARGS="$${_EXTRA_CLI:-$$EXTRA_ARGS}"; SOPS_AGE_KEY_FILE="$${_SOPS_CLI:-$$SOPS_AGE_KEY_FILE}"; \
	if [ -z "$$INV" ]; then \
		echo "Error: 'INV' is not set in $(RUN_LOCAL_FILE)" >&2; \
		exit 1; \
	fi; \
	if [ -z "$$SOPS_AGE_KEY_FILE" ]; then \
		if [ -d "$$INV" ]; then SOPS_AGE_KEY_FILE="$$INV/sops_key"; \
		else SOPS_AGE_KEY_FILE="$$(dirname "$$INV")/sops_key"; fi; \
	fi; \
	export SOPS_AGE_KEY_FILE; \
	echo "Running with inventory: $$INV" && \
	echo "Using sops key:         $$SOPS_AGE_KEY_FILE" && \
	. ./venv/bin/activate && \
	TAG_VAL=$$( [ -n "$$TAG" ] && echo "-t $$TAG" || echo "" ) && \
	HOST_VAL=$$( [ -n "$$HOST" ] && echo "-l $$HOST" || echo "" ) && \
	echo "Using tag:  $$TAG_VAL" && \
	echo "Using host: $$HOST_VAL" && \
	ansible-playbook -i "$$INV" $$TAG_VAL $$HOST_VAL $$EXTRA_ARGS $(PLAYBOOK)


##@ Vagrant

# autobott's vagrant VM with the k3s role, created in autobott ('make vagrant-up VER=13-k3s'). Ansible reaches it
# through three inventories: autobott's sample one (the hosts, their host_vars and sops secrets), the one vagrant
# generates (the address and SSH port of the VMs it runs) and this repo's overlay (the apps enabled on the VM), last
# so it wins. Vagrant's inventory logs in as 'vagrant' with vagrant's key: like 'make vagrant-run' in autobott, log
# in as autobott's Ansible user instead, with its key.
VAGRANT_VM := ansible-autobott2-linux-debian-13-k3s
autobott_dir := $(abspath $(AUTOBOTT))
vagrant_inv := $(autobott_dir)/vagrant/.vagrant/provisioners/ansible/inventory/vagrant_ansible_inventory
vagrant_playbook := SOPS_AGE_KEY_FILE=$(autobott_dir)/inventory/sops_key ansible-playbook \
	-i $(autobott_dir)/inventory/vagrant.yaml -i $(vagrant_inv) -i inventory/vagrant.yaml \
	-e ansible_ssh_user=ans -e ansible_ssh_private_key_file=$(autobott_dir)/vagrant/autobott-key \
	-l $(VAGRANT_VM)

# Without its line in vagrant's inventory, ssh takes the VM's name for a hostname and fails to resolve it.
.PHONY: check-vagrant-vm
check-vagrant-vm: # fail early, with a clear message, when vagrant's inventory doesn't say where the VM listens
	@grep -qs '^$(VAGRANT_VM) .*ansible_ssh_host=' "$(vagrant_inv)" || { \
		echo "Error: vagrant's inventory doesn't list the VM $(VAGRANT_VM): $(vagrant_inv)" >&2; \
		echo "       Vagrant writes it when it provisions a VM, listing the VMs running then: in autobott, start" >&2; \
		echo "       the VM ('make vagrant-up VER=13-k3s'), or provision it again if it already runs." >&2; \
		exit 1; \
	}

vagrant-run: check-vagrant-vm ## run playbook on autobott's k3s vagrant VM, env Vars: TAG=<tag>, EXTRA_ARGS=<args>
	@. ./venv/bin/activate && \
	TAG_VAL=$$( [ -n "$$TAG" ] && echo "-t $$TAG" || echo "" ) && \
	echo "Running on the vagrant VM: $(VAGRANT_VM)" && \
	echo "Using tag: $$TAG_VAL" && \
	$(vagrant_playbook) $$TAG_VAL $(EXTRA_ARGS) $(PLAYBOOK)

vagrant-run-verbose: check-vagrant-vm ## run playbook on autobott's k3s vagrant VM in verbose mode, env Vars: TAG=<tag>, EXTRA_ARGS=<args>
	@. ./venv/bin/activate && \
	TAG_VAL=$$( [ -n "$$TAG" ] && echo "-t $$TAG" || echo "" ) && \
	echo "Running on the vagrant VM: $(VAGRANT_VM)" && \
	echo "Using tag: $$TAG_VAL" && \
	$(vagrant_playbook) -vvv $$TAG_VAL $(EXTRA_ARGS) $(PLAYBOOK)


##@ Secrets

# The age private key sops uses lives in the inventory's own directory, as
# <inventory-dir>/sops_key. INV may be the inventory DIRECTORY (key goes inside
# it) or an inventory FILE (key goes in the file's directory). Or set
# SOPS_AGE_KEY_FILE=<path> to point directly at a key file.
sops_key_dir := $(if $(wildcard $(INV)/.),$(abspath $(INV))/,$(dir $(abspath $(INV))))
export SOPS_AGE_KEY_FILE ?= $(sops_key_dir)sops_key

# The default export above always sets SOPS_AGE_KEY_FILE (derived from INV, even
# when INV is unset), so run-local can't tell it apart from a user-supplied key.
# Capture the value ONLY when it actually came from the command line, so a bare
# 'make run-local' derives the key from the env-file INV instead of this default.
SOPS_AGE_KEY_FILE_CLI := $(if $(filter command line,$(origin SOPS_AGE_KEY_FILE)),$(SOPS_AGE_KEY_FILE),)

# A host's secrets file, and the check the secrets targets run before they touch it: a host that has none yet gets
# the steps that create one, not only "not found".
secrets_file = $(sops_key_dir)host_vars/$(HOST)/secrets.sops.yaml
check_secrets_file = if [ ! -f "$(secrets_file)" ]; then \
		echo "Error: the host $(HOST) has no secrets file: $(secrets_file)" >&2; \
		echo "       Not every host has one (a throwaway VM may keep its few credentials as plain values). To create it:" >&2; \
		echo "         1. write it as plain YAML, every value under one 'secrets:' mapping, e.g." >&2; \
		echo "              secrets:" >&2; \
		echo "                cloudflare:" >&2; \
		echo "                  api_token: \"\"" >&2; \
		echo "         2. encrypt it in place:  make seal-secrets INV=$(INV) HOST=$(HOST)" >&2; \
		echo "         3. edit it from then on: make edit-secrets INV=$(INV) HOST=$(HOST)" >&2; \
		echo "       The host's other host_vars read the values as \"{{ secrets.<key> }}\"." >&2; \
		exit 1; \
	fi

age-key: check-tools ## create the age key for an EXTERNAL inventory (<inv-dir>/sops_key); requires INV, never overwrites
	@if [ ! -e "$(INV)" ]; then \
		echo "Error: inventory '$(INV)' not found — pass INV=<inventory_path>." >&2; exit 1; \
	fi
	@if [ -n "$(filter $(ROOT_DIR)/%,$(abspath $(INV)))" ]; then \
		echo "Error: refusing to create a key for an in-repo inventory." >&2; \
		echo "       This repo's inventory/ is only the vagrant overlay: it holds no secrets." >&2; \
		echo "       age-key is for external inventories: INV=<path outside this repo>." >&2; \
		exit 1; \
	fi
	@if [ -f "$(SOPS_AGE_KEY_FILE)" ]; then \
		echo "Error: key already exists at $(SOPS_AGE_KEY_FILE) — refusing to overwrite." >&2; exit 1; \
	fi
	@echo "Creating age key at $(SOPS_AGE_KEY_FILE) ..."
	@mkdir -p "$(dir $(SOPS_AGE_KEY_FILE))"
	@age-keygen -o "$(SOPS_AGE_KEY_FILE)"
	@chmod 600 "$(SOPS_AGE_KEY_FILE)"
	@echo "Done. Add this public key to your .sops.yaml recipients:"
	@grep 'public key:' "$(SOPS_AGE_KEY_FILE)"

seal-secrets: ## first-time encrypt a plaintext secrets.sops.yaml in place (migration); vars: INV=inventory_path, HOST=hostname
	@if [ ! -e "$(INV)" ]; then echo "Error: inventory '$(INV)' not found (pass INV=<inventory_path>)" >&2; exit 1; fi
	@if [ -z "$(HOST)" ]; then echo "Error: Missing required parameter 'HOST'" >&2; exit 1; fi
	@$(check_secrets_file)
	cd $(sops_key_dir) && sops -e -i host_vars/$(HOST)/secrets.sops.yaml

edit-secrets: ## edit a host's sops secrets in your editor; vars: INV=inventory_path, HOST=hostname
	@if [ ! -e "$(INV)" ]; then echo "Error: inventory '$(INV)' not found (pass INV=<inventory_path>)" >&2; exit 1; fi
	@if [ -z "$(HOST)" ]; then echo "Error: Missing required parameter 'HOST'" >&2; exit 1; fi
	@$(check_secrets_file)
	@if ! sops filestatus "$(secrets_file)" 2>/dev/null | grep -q '"encrypted":true'; then echo "Error: $(secrets_file) is not sops-encrypted — seal it first: make seal-secrets INV=$(INV) HOST=$(HOST)" >&2; exit 1; fi
	cd $(sops_key_dir) && sops host_vars/$(HOST)/secrets.sops.yaml

edit-secrets-kate: ## edit a host's sops secrets in Kate (blocking GUI editor); vars: INV=inventory_path, HOST=hostname
	@if [ ! -e "$(INV)" ]; then echo "Error: inventory '$(INV)' not found (pass INV=<inventory_path>)" >&2; exit 1; fi
	@if [ -z "$(HOST)" ]; then echo "Error: Missing required parameter 'HOST'" >&2; exit 1; fi
	@$(check_secrets_file)
	@if ! sops filestatus "$(secrets_file)" 2>/dev/null | grep -q '"encrypted":true'; then echo "Error: $(secrets_file) is not sops-encrypted — seal it first: make seal-secrets INV=$(INV) HOST=$(HOST)" >&2; exit 1; fi
	cd $(sops_key_dir) && EDITOR='kate -b' sops host_vars/$(HOST)/secrets.sops.yaml

view-secrets: ## decrypt & print a host's sops secrets; vars: INV=inventory_path, HOST=hostname
	@if [ ! -e "$(INV)" ]; then echo "Error: inventory '$(INV)' not found (pass INV=<inventory_path>)" >&2; exit 1; fi
	@if [ -z "$(HOST)" ]; then echo "Error: Missing required parameter 'HOST'" >&2; exit 1; fi
	@$(check_secrets_file)
	cd $(sops_key_dir) && sops -d host_vars/$(HOST)/secrets.sops.yaml

rekey: ## re-encrypt all sops secrets after editing .sops.yaml recipients; vars: INV=inventory_path
	@if [ ! -e "$(INV)" ]; then echo "Error: inventory '$(INV)' not found (pass INV=<inventory_path>)" >&2; exit 1; fi
	cd $(sops_key_dir) && find host_vars -name 'secrets.sops.yaml' -exec sops updatekeys -y {} \;


##@ Release

.PHONY: check-git-clean
check-git-clean: # check if git repo is clean
	@git diff --quiet

.PHONY: check-branch
check-branch:
	@current_branch=$$(git symbolic-ref --short HEAD) && \
	if [ "$$current_branch" != "main" ]; then \
		echo "Error: You are on branch '$$current_branch'. Please switch to 'main'."; \
		exit 1; \
	fi

check-version:
	@[ "${version}" ] || ( echo ">> version is not set, usage: make tag version=\"v1.2.3\" "; exit 1 )
	@VERSION=$$(grep -E '^autobott_k8s_version:' ./group_vars/all/k8s.yaml | awk '{print $$2}') && \
	if [ "$$VERSION" != "$(version)" ]; then \
		echo "Error: autobott_k8s_version ($$VERSION) does not match the release version ($(version))"; \
		exit 1; \
	else \
		echo "autobott_k8s_version ($$VERSION) matches release version ($(version))"; \
	fi

.PHONY: tag
tag: check-branch check-git-clean check-version ## tag a release and push it; the release workflow then publishes it on GitHub. Usage: make tag version="v1.2.3"
	@[ "${version}" ] || ( echo ">> version is not set, usage: make tag version=\"v1.2.3\" "; exit 1 )
	@git tag -d $(version) || true
	@git tag -a $(version) -m "Release version: $(version)"
	@git push --delete origin $(version) || true
	@git push origin $(version) || true

##@ Test
lint: ## run strict ansible lint and the role-boundary check (same as CI)
	@. ./venv/bin/activate && \
	(cd roles && ansible-lint -s -v) && \
	python -I scripts/role_boundaries.py roles

lint-fix: ## auto-fix ansible lint violations where possible
	@. ./venv/bin/activate && \
	cd roles && \
	ansible-lint -s -v --fix

##@ Help
.PHONY: help
help: ## Display this help.
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} /^[a-zA-Z_0-9-]+:.*?##/ { printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)
