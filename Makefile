APP_NAME = Whiteboard
BUNDLE = build/$(APP_NAME).app
BIN = .build/release/Whiteboard

.PHONY: build bundle run test clean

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

clean:
	rm -rf .build build
