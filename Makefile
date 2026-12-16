# Unpair. Needs only the Xcode Command Line Tools (Swift 6), no Xcode.
APP      := build/Unpair.app
DEST     ?= $(HOME)/Applications

.PHONY: build test app zip install uninstall run icon clean

build:
	swift build

test:
	swift test

# Ad-hoc signed build/Unpair.app (no zip).
app:
	scripts/build-app.sh --no-zip

# build/Unpair.app plus build/Unpair-<version>.zip for a release.
zip:
	scripts/build-app.sh

# Copy the app to ~/Applications (override with DEST=/Applications). Launch at login is only
# offered from an Applications folder.
install: app
	@mkdir -p "$(DEST)"
	@if pgrep -xq Unpair; then osascript -e 'quit app "Unpair"' >/dev/null 2>&1 || pkill -x Unpair || true; sleep 1; fi
	rm -rf "$(DEST)/Unpair.app"
	ditto "$(APP)" "$(DEST)/Unpair.app"
	@echo "Installed $(DEST)/Unpair.app"
	open "$(DEST)/Unpair.app"

uninstall:
	@if [ -x "$(DEST)/Unpair.app/Contents/MacOS/Unpair" ]; then "$(DEST)/Unpair.app/Contents/MacOS/Unpair" --unregister-login-item || true; fi
	@if pgrep -xq Unpair; then osascript -e 'quit app "Unpair"' >/dev/null 2>&1 || pkill -x Unpair || true; fi
	rm -rf "$(DEST)/Unpair.app"
	@echo "Removed $(DEST)/Unpair.app. Settings remain in ~/Library/Application Support/Unpair."

run: app
	open "$(APP)"

icon:
	swift scripts/make-icon.swift

clean:
	rm -rf .build build
