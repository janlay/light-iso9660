BUILD_DIR ?= /tmp/light-iso9660-build
SWIFT ?= swift
RELEASE_VERSION := $(word 2,$(MAKECMDGOALS))

.PHONY: build test clean release

build:
	$(SWIFT) build --scratch-path $(BUILD_DIR)

test:
	$(SWIFT) test --scratch-path $(BUILD_DIR)

clean:
	rm -rf $(BUILD_DIR)

release:
	@if [ -z "$(RELEASE_VERSION)" ] || [ "$(words $(MAKECMDGOALS))" -ne 2 ]; then \
		echo "Usage: make release <version>"; \
		exit 1; \
	fi
	@case "$(RELEASE_VERSION)" in \
		v*) echo "Use version without v prefix"; exit 1 ;; \
	esac
	perl -0pi -e 's/public static let version = "[^"]+"/public static let version = "$(RELEASE_VERSION)"/' Sources/LightISO9660/LightISO9660.swift
	perl -0pi -e 's/Current version: `[^`]+`/Current version: `$(RELEASE_VERSION)`/' README.md
	git add README.md Sources/LightISO9660/LightISO9660.swift
	git commit -m "Bump version"
	git tag "v$(RELEASE_VERSION)"

%:
	@:
