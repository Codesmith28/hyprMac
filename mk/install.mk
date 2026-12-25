# Install / uninstall with exact rollback. Owned by the install workstream.
# `make sign-identity` is an opt-in local code-signing identity (see docs/LIMITATIONS.md).
# `make install DRY_RUN=1` / `make uninstall DRY_RUN=1` print every action
# without performing it.
.PHONY: install update uninstall verify-rollback scripts-test sign-identity
INSTALL_FLAGS := $(if $(filter 1 yes true,$(DRY_RUN)),--dry-run)

install: app                                   ## install to ~/Applications with recorded, reversible system changes (DRY_RUN=1: print only)
	APP_SRC=$(abspath $(APP_BUNDLE)) scripts/install.sh $(INSTALL_FLAGS)

update: app                                    ## update ~/Applications/hyprMac.app and reload
	APP_SRC=$(abspath $(APP_BUNDLE)) scripts/install.sh $(INSTALL_FLAGS)

uninstall:                                     ## reverse every recorded install action, then verify rollback (DRY_RUN=1: print only)
	scripts/uninstall.sh $(INSTALL_FLAGS)

verify-rollback:                               ## diff current state against the pre-install snapshot
	scripts/verify_rollback.sh

sign-identity:                                 ## opt-in: local signing identity so the Accessibility grant survives upgrades (REMOVE=1: delete it; DRY_RUN=1: print only)
	scripts/sign_identity.sh $(if $(filter 1 yes true,$(REMOVE)),remove,create) $(INSTALL_FLAGS)

scripts-test:
	scripts/tests/run.sh
	scripts/tests/release.sh
