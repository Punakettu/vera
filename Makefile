PHONY :=
PROJECT_DIR := $(dir $(lastword $(MAKEFILE_LIST)))

# Colors
NO_COLOR=\033[0m
CYAN=\033[36m
GREEN=\033[0;32m
RED=\033[0;31m
YELLOW=\033[0;33m

ENV := local

# Default the in-container www-data uid/gid to the host user's so bind-mounted
# files (compose mounts .:/app) are writable from inside the container.
# Override via .env if needed.
USER_UID ?= $(shell id -u)
USER_GID ?= $(shell id -g)
export USER_UID
export USER_GID

# Include project env vars (if exists)
-include .env
-include .env.local

define step
	@printf "\n⭐ ${YELLOW}${1}${NO_COLOR}\n"
endef

PHONY += help
help: ## List all make commands
	$(call step,Available make commands:\n)
	@cat $(MAKEFILE_LIST) | grep -e "^[a-zA-Z_\-]*: *.*## *" | awk 'BEGIN {FS = ":.*?## "}; {printf "${CYAN}%-30s${NO_COLOR} %s\n", $$1, $$2}'

include make/docker.mk
include make/composer.mk
include make/drupal.mk
include make/qa.mk

.PHONY: $(PHONY)
