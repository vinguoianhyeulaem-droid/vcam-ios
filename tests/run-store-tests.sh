#!/bin/sh
set -eu
# macOS host test: compiles the actual shared implementation, not a mock/store rewrite.
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    tests/store_image_test.m shared/VCStore.m \
    -framework Foundation -framework ImageIO -framework CoreGraphics \
    -o "$test_dir/store-test"
"$test_dir/store-test"
