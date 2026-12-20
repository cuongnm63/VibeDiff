TESTING_PLUGINS := $(wildcard /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing)
ifeq ($(shell xcode-select -p),/Library/Developer/CommandLineTools)
TEST_FLAGS := $(if $(TESTING_PLUGINS),-Xswiftc -plugin-path -Xswiftc $(TESTING_PLUGINS))
endif

FILTER ?=
# In a hidden folder: Spotlight would show a second VibeDiff next to the installed one.
APP := .build/app/VibeDiff.app
STAGING := .build/app/staging
# With an identity of its own every build is the same app to macOS, so permissions stay; see `make identity`. Without one it is signed ad hoc.
SIGNER := VibeDiff Local Signing
SIGN_WITH = $(shell security find-certificate -c "$(SIGNER)" >/dev/null 2>&1 && echo "$(SIGNER)" || echo "-")
INSTALL_DIR ?= /Applications
INSTALLED := $(INSTALL_DIR)/VibeDiff.app
NEW_COPY := $(INSTALL_DIR)/.VibeDiff-new.app
OLD_COPY := $(INSTALL_DIR)/.VibeDiff-old.app
VERSION := $(shell plutil -extract CFBundleShortVersionString raw Info.plist)
DMG := build/VibeDiff-$(VERSION).dmg

.PHONY: build test app run install dmg icon identity clean

build:
	swift build

# A run whose main run loop stops ends with status 0 and no summary, so every started run must print one.
TEST_LOG := .build/test.log

test:
	@mkdir -p .build
	@{ swift test $(TEST_FLAGS) $(if $(FILTER),--filter $(FILTER)); echo $$? > $(TEST_LOG).status; } 2>&1 | tee $(TEST_LOG)
	@started=$$(grep -c 'Test run started' $(TEST_LOG)); \
	ended=$$(grep -cE 'Test run with [0-9]+ tests? .*(passed|failed)' $(TEST_LOG)); \
	if [ "$$started" -ne "$$ended" ]; then echo "error: $$started test runs started but $$ended printed a summary" >&2; exit 1; fi; \
	exit $$(cat $(TEST_LOG).status)

# Signed in a staging folder and renamed afterwards: iCloud tags .app folders with attributes codesign rejects.
app:
	swift build -c release --product VibeDiff
	rm -rf $(STAGING) $(APP)
	mkdir -p $(STAGING)/Contents/MacOS $(STAGING)/Contents/Resources
	cp .build/release/VibeDiff $(STAGING)/Contents/MacOS/VibeDiff
	cp Info.plist $(STAGING)/Contents/Info.plist
	cp Resources/AppIcon.icns $(STAGING)/Contents/Resources/AppIcon.icns
	cp LICENSE $(STAGING)/Contents/Resources/LICENSE.txt
	cp -R LICENSES $(STAGING)/Contents/Resources/LICENSES
	# The debugging symbols name folders of the Mac it was built on.
	strip -S $(STAGING)/Contents/MacOS/VibeDiff
	xattr -cr $(STAGING)
	codesign --force --sign "$(SIGN_WITH)" $(STAGING)
	mv $(STAGING) $(APP)

run: app
	open $(APP)

# The copy is checked next to its final place first, and the old app is deleted last, so a failed step never costs the installed app.
install: app
	@if pgrep -qf "^$(INSTALLED)/Contents/MacOS/"; then \
		echo "$(INSTALLED) is running. Quit it, then run make install again." >&2; exit 1; fi
	rm -rf "$(NEW_COPY)"
	ditto --norsrc $(APP) "$(NEW_COPY)"
	codesign --verify --strict "$(NEW_COPY)"
	@set -e; \
	if [ -e "$(INSTALLED)" ]; then rm -rf "$(OLD_COPY)"; mv "$(INSTALLED)" "$(OLD_COPY)"; fi; \
	if ! mv "$(NEW_COPY)" "$(INSTALLED)"; then \
		if [ -e "$(OLD_COPY)" ]; then mv "$(OLD_COPY)" "$(INSTALLED)"; echo "The new app could not be moved in. The old one is back." >&2; fi; \
		exit 1; fi; \
	rm -rf "$(OLD_COPY)"
	@echo "Installed $(INSTALLED) $(VERSION)"

# Put together in a temporary folder, for the reason given at `app`; macOS clears that folder by itself.
dmg: app
	mkdir -p build
	set -e; folder=$$(mktemp -d); \
	ditto --norsrc $(APP) "$$folder/VibeDiff.app"; \
	ln -s /Applications "$$folder/Applications"; \
	codesign --verify --strict "$$folder/VibeDiff.app"; \
	hdiutil create -quiet -ov -volname VibeDiff -srcfolder "$$folder" -fs APFS -format UDZO $(DMG)
	@echo "Created $(DMG)"

# Needed only after a change to make-icon.swift; the result is in git.
icon:
	rm -rf build/AppIcon.iconset
	mkdir -p build
	swift Resources/make-icon.swift build/AppIcon.iconset
	iconutil -c icns -o Resources/AppIcon.icns build/AppIcon.iconset

# Once on each Mac. macOS remembers permissions by the signature, and an ad hoc one is new with every build.
identity:
	sh Resources/make-signing-identity.sh "$(SIGNER)"

clean:
	swift package clean
	rm -rf build
