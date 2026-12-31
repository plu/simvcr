#!/bin/bash
# Compiles simvcr-guest for the simulator. Xcode runs this before it links simvcr, which embeds the result.
set -euo pipefail

out="${DERIVED_FILE_DIR}/simvcr-guest"
mkdir -p "${DERIVED_FILE_DIR}"
sdk="$(env -u SDKROOT xcrun --sdk iphonesimulator --show-sdk-path)"
# Without Xcode's variables: they describe the macOS build and would confuse clang.
env -i PATH="${PATH}" DEVELOPER_DIR="${DEVELOPER_DIR}" xcrun clang \
  -target arm64-apple-ios17.0-simulator -isysroot "${sdk}" \
  -Os -Wall -Werror -fobjc-arc -framework Foundation \
  "${SRCROOT}/Guest/simvcr-guest.m" -o "${out}"
