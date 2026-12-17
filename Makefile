TESTING_PLUGINS := $(wildcard /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing)
ifeq ($(shell xcode-select -p),/Library/Developer/CommandLineTools)
TEST_FLAGS := $(if $(TESTING_PLUGINS),-Xswiftc -plugin-path -Xswiftc $(TESTING_PLUGINS))
endif

FILTER ?=
APP := build/VibeDiff.app
STAGING := build/staging

.PHONY: build test app run

build:
	swift build

test:
	swift test $(TEST_FLAGS) $(if $(FILTER),--filter $(FILTER))

# Signed in build/staging and renamed afterwards: iCloud tags .app folders with attributes codesign rejects.
app:
	swift build -c release --product VibeDiff
	rm -rf $(STAGING) $(APP)
	mkdir -p $(STAGING)/Contents/MacOS
	cp .build/release/VibeDiff $(STAGING)/Contents/MacOS/VibeDiff
	cp Info.plist $(STAGING)/Contents/Info.plist
	xattr -cr $(STAGING)
	codesign --force --sign - $(STAGING)
	mv $(STAGING) $(APP)

run: app
	open $(APP)
