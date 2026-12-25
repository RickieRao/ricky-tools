.PHONY: build run test debug release clean

APP_OUTPUT_ROOT ?= release
export APP_OUTPUT_ROOT
DEBUG_APP := $(APP_OUTPUT_ROOT)/Screenshot-Debug.app

build:
	@/bin/zsh scripts/build-app.sh debug

run: build
	open "$(DEBUG_APP)"

test:
	@/bin/zsh scripts/test.sh

debug: build
	xcrun lldb "$(DEBUG_APP)/Contents/MacOS/ScreenshotApp"

release:
	@/bin/zsh scripts/build-app.sh release

clean:
	xcrun swift package clean
	@set -e; test ! -L release; \
	for app in release/Screenshot-Debug.app release/Screenshot.app; do \
		if [ -d "$$app" ]; then rm -r -- "$$app"; fi; \
	done
	@rmdir release 2>/dev/null || true
