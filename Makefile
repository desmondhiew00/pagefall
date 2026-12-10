APP        := build/PageFall.app
DEST       := /Applications/PageFall.app
ARCHFLAGS  ?=
BIN        ?= .build/release/PageFall
VERSION    ?= $(shell /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
ZIP        := dist/PageFall-$(VERSION).zip
export VERSION   # dist validates it from the environment before make interpolates it anywhere
ICONSET    := .build/AppIcon.iconset
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

.PHONY: all app run install uninstall dist icon clean

all: app

## app: release build, bundled and ad-hoc signed → build/PageFall.app
app:
	swift build -c release $(ARCHFLAGS)
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp $(BIN) $(APP)/Contents/MacOS/
	cp Info.plist $(APP)/Contents/
	cp Icon/AppIcon.icns $(APP)/Contents/Resources/
	codesign --force --sign - $(APP)
	@echo "Built $(APP)"

## run: build and launch
run: app
	open $(APP)

## install: build, quit the running copy, replace /Applications/PageFall.app
install: app
	-pkill -x PageFall
	rm -rf $(DEST)
	ditto $(APP) $(DEST)
	$(LSREGISTER) -f $(DEST)
	@echo "Installed $(DEST)"

## uninstall: remove the app (settings and cache are kept; see README)
uninstall:
	-pkill -x PageFall
	rm -rf $(DEST)

## dist: universal (Apple Silicon + Intel) app, version-stamped, zipped → dist/PageFall-<version>.zip
##       make dist VERSION=1.2.0
dist:
	@printf '%s' "$$VERSION" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+' || { echo "VERSION must look like 1.2.3"; exit 1; }
	$(MAKE) app ARCHFLAGS="--arch arm64 --arch x86_64" BIN=.build/apple/Products/Release/PageFall
	/usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString $(VERSION)" -c "Set CFBundleVersion $(VERSION)" $(APP)/Contents/Info.plist
	codesign --force --sign - $(APP)   # re-sign: Info.plist changed
	mkdir -p dist && rm -f $(ZIP)
	ditto -c -k --keepParent $(APP) $(ZIP)   # ditto keeps the signature intact; Finder/zip can break it
	shasum -a 256 $(ZIP) | tee $(ZIP).sha256
	@lipo -archs $(APP)/Contents/MacOS/PageFall

## icon: redraw Icon/AppIcon.icns and Icon/icon.png from Icon/make-icon.swift
icon:
	mkdir -p .build
	swift Icon/make-icon.swift .build/icon-1024.png
	rm -rf $(ICONSET) && mkdir -p $(ICONSET)
	for s in 16 32 128 256 512; do \
		sips -z $$s $$s .build/icon-1024.png --out $(ICONSET)/icon_$${s}x$${s}.png >/dev/null; \
		sips -z $$((s*2)) $$((s*2)) .build/icon-1024.png --out $(ICONSET)/icon_$${s}x$${s}@2x.png >/dev/null; \
	done
	iconutil -c icns $(ICONSET) -o Icon/AppIcon.icns
	sips -z 512 512 .build/icon-1024.png --out Icon/icon.png >/dev/null
	@echo "Updated Icon/AppIcon.icns and Icon/icon.png"

clean:
	rm -rf .build build dist
