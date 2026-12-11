# linux-server-baseline — run `make` to list the targets.
#
# Tests run in Docker against the real openssh-server, ufw and fail2ban.
# Only `install`/`uninstall` (and harden.sh --apply) touch a real system,
# and you run those yourself with sudo.

SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

DESTDIR    ?=
PREFIX     ?= /opt/server-baseline
CONFDIR    ?= /etc/server-baseline
UNITDIR    ?= /etc/systemd/system
BACKUP_DIR ?= /var/backups/server-baseline

SHELLCHECK_IMAGE := koalaman/shellcheck:v0.11.0
GITLEAKS_IMAGE   := zricethezav/gitleaks:v8.30.1
ACTIONLINT_IMAGE := rhysd/actionlint:1.7.12
TEST_IMAGE       := server-baseline:test

# "=" (not ":=") defers running git until a target actually needs the list.
SHELL_FILES = $(shell git ls-files '*.sh' '*.bats')

.PHONY: help
help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

## --- Quality -------------------------------------------------------------

.PHONY: lint
lint: ## shellcheck (scripts + tests) and actionlint (CI workflow)
	docker run --rm -v "$(CURDIR):/mnt:ro" -w /mnt $(SHELLCHECK_IMAGE) -x $(SHELL_FILES)
	docker run --rm -v "$(CURDIR):/repo:ro" -w /repo $(ACTIONLINT_IMAGE) -no-color

.PHONY: secrets
secrets: ## Scan every commit in git history for leaked secrets (gitleaks)
	docker run --rm -v "$(CURDIR):/repo:ro" $(GITLEAKS_IMAGE) git /repo --redact --no-banner

.PHONY: test
test: ## bats tests: harden.sh, backup.sh, restore.sh (Ubuntu container)
	docker build -q --target test -t $(TEST_IMAGE) -f tests/Dockerfile . >/dev/null
	docker run --rm --cap-add NET_ADMIN $(TEST_IMAGE)

.PHONY: test-systemd
test-systemd: ## Boot systemd in a container: backup unit, SSH logins, fail2ban bans
	tests/systemd/run.sh

.PHONY: verify-units
verify-units: ## systemd-analyze verify + security score of the backup unit
	tests/verify_units.sh

.PHONY: check
check: lint secrets test verify-units test-systemd ## Everything CI runs

.PHONY: plan
plan: ## Show what harden.sh would change on THIS machine (dry run, no sudo)
	scripts/harden.sh --user "$$(id -un)"

## --- Real host (run with sudo) ---------------------------------------------

.PHONY: install
install: ## Install scripts, configs and the backup timer
	install -d -m 755 $(DESTDIR)$(PREFIX)/scripts/lib $(DESTDIR)$(PREFIX)/config/sshd $(DESTDIR)$(PREFIX)/config/fail2ban
	install -m 755 scripts/harden.sh scripts/backup.sh scripts/restore.sh $(DESTDIR)$(PREFIX)/scripts/
	install -m 644 scripts/lib/common.sh $(DESTDIR)$(PREFIX)/scripts/lib/
	install -m 644 config/sshd/*.conf $(DESTDIR)$(PREFIX)/config/sshd/
	install -m 644 config/fail2ban/*.local $(DESTDIR)$(PREFIX)/config/fail2ban/
	install -d -m 755 $(DESTDIR)$(UNITDIR)
	install -m 644 systemd/server-backup.service systemd/server-backup.timer $(DESTDIR)$(UNITDIR)/
	install -d -m 700 $(DESTDIR)$(BACKUP_DIR)
	install -d -m 755 $(DESTDIR)$(CONFDIR)
	@if [ ! -e $(DESTDIR)$(CONFDIR)/backup.env ]; then \
		install -m 644 .env.example $(DESTDIR)$(CONFDIR)/backup.env; \
	fi
	@# Under sudo, $$USER is root; SUDO_USER is the account that ran sudo.
	@echo "Next:"
	@echo "  sudo $(PREFIX)/scripts/harden.sh --user $${SUDO_USER:-YOUR_USER}           # review the plan"
	@echo "  sudo $(PREFIX)/scripts/harden.sh --user $${SUDO_USER:-YOUR_USER} --apply   # apply it"
	@echo "  sudo systemctl daemon-reload && sudo systemctl enable --now server-backup.timer"

.PHONY: uninstall
uninstall: ## Remove scripts and units (keeps config, backups and hardening)
	-systemctl disable --now server-backup.timer
	rm -f $(DESTDIR)$(UNITDIR)/server-backup.service $(DESTDIR)$(UNITDIR)/server-backup.timer
	rm -rf $(DESTDIR)$(PREFIX)
	@echo "Kept $(CONFDIR), $(BACKUP_DIR) and the installed SSH/fail2ban settings."
