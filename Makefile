APP := build/Picky.app
CONTENTS := $(APP)/Contents
SWIFTC := xcrun swiftc

.PHONY: all run clean
all:
	mkdir -p $(CONTENTS)/MacOS build/module-cache build/tmp
	TMPDIR="$(CURDIR)/build/tmp" $(SWIFTC) -O -whole-module-optimization -target $(shell uname -m)-apple-macosx12.0 -module-cache-path build/module-cache -framework AppKit Sources/*.swift -o $(CONTENTS)/MacOS/Picky
	mkdir -p $(CONTENTS)/Resources
	cp Info.plist $(CONTENTS)/Info.plist
	cp Assets/AppIcon.icns $(CONTENTS)/Resources/AppIcon.icns
	# iCloud Drive (Documents) re-attaches FinderInfo / fileprovider xattrs.
	xattr -cr $(APP) || true
	codesign --force --deep -s - $(APP) || (sleep 0.3; xattr -cr $(APP); codesign --force --deep -s - $(APP))

run: all
	open $(APP)

clean:
	rm -rf build
