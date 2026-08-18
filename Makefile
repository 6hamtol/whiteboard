APP_NAME = Whiteboard
VERSION = 1.0.0
BUNDLE = build/$(APP_NAME).app
BIN = .build/release/Whiteboard
DMG = build/$(APP_NAME)-$(VERSION).dmg
ZIP = build/$(APP_NAME)-$(VERSION).zip

.PHONY: build bundle run test clean dmg zip release-assets

build:
	swift build -c release

bundle: build
	rm -rf $(BUNDLE)
	mkdir -p $(BUNDLE)/Contents/MacOS
	cp $(BIN) $(BUNDLE)/Contents/MacOS/$(APP_NAME)
	cp Resources/Info.plist $(BUNDLE)/Contents/Info.plist
	codesign --force --deep --sign - $(BUNDLE)

run: bundle
	open $(BUNDLE)

test:
	swift test

# Drag-to-Applications installer image.
dmg: bundle
	rm -rf build/dmgroot $(DMG)
	mkdir -p build/dmgroot
	cp -R $(BUNDLE) build/dmgroot/
	ln -s /Applications build/dmgroot/Applications
	hdiutil create -volname "$(APP_NAME)" -srcfolder build/dmgroot -ov -format UDZO $(DMG)
	rm -rf build/dmgroot

# ditto (not zip -r) preserves the ad-hoc code signature and resource forks.
zip: bundle
	rm -f $(ZIP)
	ditto -c -k --sequesterRsrc --keepParent $(BUNDLE) $(ZIP)

release-assets: dmg zip

clean:
	rm -rf .build build
