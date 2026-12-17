TESTING_PLUGINS := $(wildcard /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing)
ifeq ($(shell xcode-select -p),/Library/Developer/CommandLineTools)
TEST_FLAGS := $(if $(TESTING_PLUGINS),-Xswiftc -plugin-path -Xswiftc $(TESTING_PLUGINS))
endif

FILTER ?=
APP := build/VibeDiff.app
STAGING := build/staging
INSTALL_DIR ?= /Applications
INSTALLED := $(INSTALL_DIR)/VibeDiff.app
VERSION := $(shell plutil -extract CFBundleShortVersionString raw Info.plist)
DMG := build/VibeDiff-$(VERSION).dmg

.PHONY: build test app run install dmg icon clean

build:
	swift build

test:
	swift test $(TEST_FLAGS) $(if $(FILTER),--filter $(FILTER))

# Signed in build/staging and renamed afterwards: iCloud tags .app folders with attributes codesign rejects.
app:
	swift build -c release --product VibeDiff
	rm -rf $(STAGING) $(APP)
	mkdir -p $(STAGING)/Contents/MacOS $(STAGING)/Contents/Resources
	cp .build/release/VibeDiff $(STAGING)/Contents/MacOS/VibeDiff
	cp Info.plist $(STAGING)/Contents/Info.plist
	cp Resources/AppIcon.icns $(STAGING)/Contents/Resources/AppIcon.icns
	cp LICENSE $(STAGING)/Contents/Resources/LICENSE.txt
	cp -R LICENSES $(STAGING)/Contents/Resources/LICENSES
	xattr -cr $(STAGING)
	codesign --force --sign - $(STAGING)
	mv $(STAGING) $(APP)

run: app
	open $(APP)

# The copy is checked next to its final place first, so a failed copy never costs the installed app.
install: app
	@if pgrep -qf '^$(INSTALLED)/Contents/MacOS/'; then \
		echo "$(INSTALLED) is running. Quit it, then run make install again." >&2; exit 1; fi
	rm -rf $(INSTALL_DIR)/.VibeDiff-new.app
	ditto --noextattr $(APP) $(INSTALL_DIR)/.VibeDiff-new.app
	codesign --verify --strict $(INSTALL_DIR)/.VibeDiff-new.app
	rm -rf $(INSTALLED)
	mv $(INSTALL_DIR)/.VibeDiff-new.app $(INSTALLED)
	@echo "Installed $(INSTALLED) $(VERSION)"

# Put together in a temporary folder, for the reason given at `app`; macOS clears that folder by itself.
dmg: app
	set -e; folder=$$(mktemp -d); \
	ditto --noextattr $(APP) "$$folder/VibeDiff.app"; \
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

clean:
	swift package clean
	rm -rf build
