SHELL := /bin/bash

override ROOT := $(realpath $(dir $(lastword $(MAKEFILE_LIST))))
override DIST := $(ROOT)/dist
override GUEST_DIST := $(DIST)/guest
override APP := $(DIST)/app.noindex/Try OmakaseBSD.app
override BUILD_CACHE := $(ROOT)/scripts/build-cache.py
override BUILD_STATE := $(ROOT)/.build/state
override DOWNLOAD_CACHE := $(ROOT)/.build/downloads

# A local factory image, raw (.img) or compressed (.img.zst), from the command
# line, local.mk, or the newest image in .build/factory (docs/factory-image.md).
-include $(ROOT)/local.mk
FACTORY_IMAGE ?= $(lastword $(sort $(wildcard $(ROOT)/.build/factory/*.img.zst)))

DEVELOPMENT_SIGN_IDENTITY ?= -
FORCE ?= 0
TEST_JOBS ?= 4

SHELL_TESTS := network-helper qemu-networking qemu-port-forwarding run-qemu-gpu \
  qemu-usb-passthrough qemu-monitor-ready
SHELL_TEST_TARGETS := $(addprefix test-shell-,$(SHELL_TESTS))

.DEFAULT_GOAL := help
.PHONY: help doctor test factory runtime firmware app build run run-ephemeral reset version-preflight clean clean-all
.PHONY: test-all test-contracts test-swift test-shell $(SHELL_TEST_TARGETS)

help:
	@printf '%s\n' \
	  'Try OmakaseBSD — native macOS build commands' \
	  '' \
	  '  make doctor         Check the local toolchain' \
	  '  make test           Run the native and contract tests' \
	  '  make test TEST_JOBS=1  Run test suites serially for debugging' \
	  '  make build          Build only changed factory, runtime, and app inputs' \
	  '  make build FORCE=1  Rebuild every component' \
	  '  make run            Build the app from existing artifacts and open it' \
	  '  make run DEVELOPMENT_SIGN_IDENTITY=auto' \
	  '                      Sign with your Apple Development certificate, so' \
	  '                      macOS keeps the Accessibility grant across rebuilds' \
	  '' \
	  'Factory image (docs/factory-image.md):' \
	  '  make build FACTORY_IMAGE=/path/to/disk.img.zst' \
	  '                      Use a local raw or zstd-compressed disk image' \
	  '                      (or set FACTORY_IMAGE in local.mk)' \
	  '' \
	  'Component builds:' \
	  '  make factory        Stage FACTORY_IMAGE into dist/guest' \
	  '  make runtime        Ensure macos/.build/qemu-gpu-runtime is current' \
	  '  make firmware       Build the UEFI firmware' \
	  '  make app            Ensure every artifact and the app are current' \
	  '' \
	  'Storage:' \
	  '  make run-ephemeral  Run without retaining VM changes' \
	  '  make reset          Open the confirmed factory-reset flow' \
	  '  make clean          Remove all project builds and build caches' \
	  '  make clean-all      Also remove VM data and stale temporary files'

doctor:
	@[[ "$$(uname -s)" == Darwin ]] || { echo 'error: macOS is required' >&2; exit 1; }
	@[[ "$$(uname -m)" == arm64 ]] || { echo 'error: an Apple Silicon Mac is required' >&2; exit 1; }
	@major=$$(sw_vers -productVersion | cut -d. -f1); (( major >= 15 )) || { echo 'error: macOS 15 or newer is required' >&2; exit 1; }
	@for tool in curl pkg-config python3 swift xcrun; do command -v "$$tool" >/dev/null || { echo "error: $$tool is required" >&2; exit 1; }; done
	@printf 'Toolchain ready: %s (%s)\n' "$$(sw_vers -productVersion)" "$$(uname -m)"

test:
	@[[ "$(TEST_JOBS)" =~ ^[1-9][0-9]*$$ ]] || { echo 'error: TEST_JOBS must be a positive integer' >&2; exit 1; }
	@$(MAKE) --no-print-directory -j$(TEST_JOBS) test-all

# Start Swift early; shell integration suites consume its helper binary. Each
# suite owns its temporary state, but SwiftPM has a single build directory.
test-all: test-swift test-contracts test-shell

test-contracts:
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-network-identity.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-libslirp-icmp.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-pinch.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-scroll.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-touch-scroll.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-iso-keyboard.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-host-keys.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-host-shortcuts.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-release-key.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-media-keys.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-korean-caps-lock.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-minimum-guest-size.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-no-app-nap.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-notch.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-top-bar.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-product-identity.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-pointer-mapping.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-injected-text.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-keyboard-focus.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-command-chord.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-pointer-modifiers.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-no-console.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-multi-display.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-cocoa-guest-layout.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-hvf-memory-reclaim.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-hvf-mapped-sections.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-runtime-capabilities.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/macos/Tests/test-runtime-patches.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/tests/test-build-cache.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/tests/test-stage-factory.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/tests/test-profile-process.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/tests/test-development-sign-identity.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/tests/test-app-version.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/tests/test-package-dmg.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/tests/test-split-factory-image.py"
	@PYTHONDONTWRITEBYTECODE=1 python3 "$(ROOT)/tests/test-pack-app-icon.py"
	@$(ROOT)/macos/Tests/macos-compatibility.test.sh
	@$(ROOT)/macos/Tests/runtime-relocation.test.sh

test-swift:
	@mkdir -p $(ROOT)/macos/.build/module-cache/swift $(ROOT)/macos/.build/module-cache/clang
	@cd $(ROOT)/macos && SWIFT_MODULECACHE_PATH=$(ROOT)/macos/.build/module-cache/swift CLANG_MODULE_CACHE_PATH=$(ROOT)/macos/.build/module-cache/clang swift test --disable-sandbox

test-shell: $(SHELL_TEST_TARGETS)

$(SHELL_TEST_TARGETS): test-shell-%: test-swift
	@bash "$(ROOT)/macos/Tests/$*.test.sh"

factory:
	@[[ -n "$(FACTORY_IMAGE)" ]] || { echo 'error: set FACTORY_IMAGE to a local .img or .img.zst (docs/factory-image.md)' >&2; exit 1; }
	@python3 "$(ROOT)/scripts/stage-factory.py" --image "$(FACTORY_IMAGE)" --output "$(GUEST_DIST)"

# Pinned downloads (QEMU and its dependencies' sources, Homebrew bottles) are
# kept here between builds and checksum-verified on every use.
runtime:
	@OMAKASEBSD_FORCE_BUILD="$(FORCE)" OMAKASEBSD_DOWNLOAD_CACHE="$(DOWNLOAD_CACHE)" "$(BUILD_CACHE)" \
	  --root "$(ROOT)" --state-dir "$(BUILD_STATE)" runtime -- \
	  "$(ROOT)/macos/build-qemu-gpu-runtime.sh"

firmware:
	@sums="$(ROOT)/macos/.build/firmware/SHA256SUMS"; \
	  [[ "$(FORCE)" != 1 && -f "$$sums" && "$$sums" -nt "$(ROOT)/macos/build-uefi-firmware.sh" && \
	     "$$sums" -nt "$(ROOT)/macos/patches/edk2-armvirt-qemu-video.patch" ]] || \
	  OMAKASEBSD_DOWNLOAD_CACHE="$(DOWNLOAD_CACHE)" "$(ROOT)/macos/build-uefi-firmware.sh"

app: factory runtime firmware
	@identity=$$(python3 "$(ROOT)/macos/development-sign-identity.py" "$(DEVELOPMENT_SIGN_IDENTITY)") || exit 1; \
	  OMAKASEBSD_FORCE_BUILD="$(FORCE)" \
	  OMAKASEBSD_CODESIGN_IDENTITY="$$identity" \
	  "$(BUILD_CACHE)" \
	  --root "$(ROOT)" --state-dir "$(BUILD_STATE)" app -- \
	  "$(ROOT)/macos/build-app.sh" --guest-dir "$(GUEST_DIST)"

build: doctor app
	@printf 'Build output: %s\n' "$(APP)"

run: app
	@$(ROOT)/macos/open-qemu-gpu.sh

run-ephemeral: app
	@$(ROOT)/macos/open-qemu-gpu.sh --ephemeral

reset: app
	@$(ROOT)/macos/open-qemu-gpu.sh --reset-storage

version-preflight:
	@python3 "$(ROOT)/scripts/app_version.py" --root "$(ROOT)" --require-release

clean:
	@echo 'Removing repository build output and caches...'
	@rm -rf -- \
	  "$(DIST)" \
	  "$(ROOT)/.build" \
	  "$(ROOT)/macos/.build" \
	  "$(ROOT)/macos/.swiftpm"
	@find "$(ROOT)" -type d \( -name __pycache__ -o -name .pytest_cache \) \
	  -prune -exec rm -rf -- {} +

clean-all:
	@[[ "$$(uname -s)" == Darwin ]] || { echo 'error: make clean-all requires macOS' >&2; exit 1; }
	@pgrep -f 'omakasebsd-[v]m|omakasebsd-[d]mg|Try OmakaseBSD[.]app/Contents/' >/dev/null 2>&1; status=$$?; \
	if (( status == 0 )); then \
	  echo 'error: Try OmakaseBSD or one of its build tools is running; close it before make clean-all' >&2; \
	  exit 1; \
	elif (( status != 1 )); then \
	  echo 'error: could not safely inspect running processes' >&2; \
	  exit 1; \
	fi
	@confirmation=''; \
	if ! { \
	  printf '%s\n%s' \
	    'This permanently deletes all Try OmakaseBSD builds, caches, VM disks, and app state.' \
	    'Type clean-all to continue: ' >/dev/tty && \
	  IFS= read -r confirmation </dev/tty; \
	}; then \
	  echo 'error: make clean-all requires an interactive terminal' >&2; \
	  exit 1; \
	fi; \
	[[ "$$confirmation" == clean-all ]] || { echo 'Cleanup cancelled.' >&2; exit 1; }
	@$(MAKE) --no-print-directory clean
	@user_home=$$(python3 -c 'import os,pwd; print(pwd.getpwuid(os.getuid()).pw_dir)'); \
	  [[ "$$user_home" == /* && "$$user_home" != / ]] || { echo 'error: could not resolve a safe user home' >&2; exit 1; }; \
	  app_support="$$user_home/Library/Application Support/Try OmakaseBSD"; \
	  cache="$$user_home/Library/Caches/org.omakasebsd.try"; \
	  preferences="$$user_home/Library/Preferences/org.omakasebsd.try.plist"; \
	  saved_state="$$user_home/Library/Saved Application State/org.omakasebsd.try.savedState"; \
	  development_cache="$$user_home/Library/Caches/org.omakasebsd.try.development"; \
	  development_preferences="$$user_home/Library/Preferences/org.omakasebsd.try.development.plist"; \
	  development_saved_state="$$user_home/Library/Saved Application State/org.omakasebsd.try.development.savedState"; \
	  echo "Removing persistent VM disks and app state from $$app_support..."; \
	  rm -rf -- "$$app_support" "$$cache" "$$preferences" "$$saved_state" \
	    "$$development_cache" "$$development_preferences" "$$development_saved_state"
	@user_id=$$(id -u); \
	  find /private/tmp -maxdepth 1 -user "$$user_id" \
	    \( -name 'omakasebsd-vm.??????' \
	       -o -name 'omakasebsd-vm-storage-test.??????' \
	       -o -name 'omakasebsd-dmg.*' \) \
	    -exec rm -rf -- {} +; \
	  user_tmp=$$(getconf DARWIN_USER_TEMP_DIR); \
	  [[ "$$user_tmp" == /* && "$$user_tmp" != / && "$$user_tmp" != /private/tmp/ ]] || { echo 'error: could not resolve a safe user temporary directory' >&2; exit 1; }; \
	  find "$$user_tmp" -maxdepth 1 -user "$$user_id" \
	    \( -name 'omakasebsd-vm-request-*' \
	       -o -name 'omakasebsd-vm-path-*' \
	       -o -name 'omakasebsd-space-estimate-*' \) \
	    -exec rm -rf -- {} +
	@echo 'Try OmakaseBSD deep cleanup complete.'
