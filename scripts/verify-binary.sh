#!/bin/bash
set -euo pipefail

binary=${1:-bin/mac-ocr}
xcrun lipo -archs "$binary"
otool -arch all -L "$binary"

check_target() {
	local actual
	actual=$(xcrun vtool -arch "$1" -show-build "$binary" | awk '$1 == "minos" {print $2}')
	if [[ $actual != "$2" ]]; then
		echo "$1: expected macOS $2, found ${actual:-no deployment target}" >&2
		exit 1
	fi
}

check_target x86_64 10.15
check_target arm64 11.0
"$binary" --version
