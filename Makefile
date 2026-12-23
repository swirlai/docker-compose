# Makefile for building migration tarball
# Usage:
#   make FROM=v4_0_0_0 TO=v4_4_1_1
#   make deployment
#
# This will produce:
#   migration_v4_0_0_0_to_v4_4_1_1.tar.gz
#   deployment_YYYY-MM-DD_HHMM.tar.gz
#
# The migration archive contains only migration/
# The deployment archive contains the working directory without what belongs
# to one installation: .env, certificates and keys, backups, logs, uploads,
# set-up flags and the files the migration scripts write.

FROM ?=
TO   ?=

# Fail fast if FROM or TO is not set (only when needed)
ifeq ($(filter deployment clean,$(MAKECMDGOALS)),)
  ifeq ($(FROM),)
    $(error FROM is not set. Usage: make FROM=v4_0_0_0 TO=v4_4_1_1)
  endif
  ifeq ($(TO),)
    $(error TO is not set. Usage: make FROM=v4_0_0_0 TO=v4_4_1_1)
  endif
endif

TAR_NAME := migration_$(FROM)_to_$(TO).tar.gz
UPGRADE_TAR_NAME := updaters/upgrade_$(FROM)_to_$(TO).tar.gz
DEPLOY_TS := $(shell date +"%Y-%m-%d_%H%M")
DEPLOY_TAR := deployment_$(DEPLOY_TS).tar.gz


# --no-xattrs: a tarball built on macOS otherwise carries extended attribute
# headers, and tar on Linux prints a warning for each file when it unpacks them.
.PHONY: all clean deployment

all: $(TAR_NAME)

$(TAR_NAME): migration/*
	tar --no-xattrs -czf $@ migration

deployment:
	tar --no-xattrs -czf $(DEPLOY_TAR) \
		--exclude=.git \
		--exclude='*.tar.gz' \
		--exclude=./.env \
		--exclude='./.env.*' \
		--exclude='./.swirl-*' \
		--exclude=./backups \
		--exclude=./certbot/conf \
		--exclude=./certbot/work \
		--exclude=./certbot/logs \
		--exclude=./certbot/run \
		--exclude=./nginx/certificates \
		--exclude=./nginx/nginx.template \
		--exclude=./logs \
		--exclude=./uploads \
		--exclude=./rollback \
		--exclude='./migration/env_*.bak' \
		--exclude='./migration/certs_*' \
		--exclude='./migration/*.json' \
		--exclude=./migration/logs \
		.
upgrade:
	tar --no-xattrs -czf $(UPGRADE_TAR_NAME) \
		--exclude=.git \
		--exclude='*.tar.gz' \
		updaters/swirl-upgrade-$(FROM)-to-$(TO)

clean:
	rm -f migration_*.tar.gz deployment_*.tar.gz upgrade_*.tar.gz
