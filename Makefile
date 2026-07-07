BUILD_DIR ?= /tmp/light-iso9660-build
SWIFT ?= swift

.PHONY: build test clean

build:
	$(SWIFT) build --scratch-path $(BUILD_DIR)

test:
	$(SWIFT) test --scratch-path $(BUILD_DIR)

clean:
	rm -rf $(BUILD_DIR)
