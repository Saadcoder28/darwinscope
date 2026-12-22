#!/bin/sh
# Runs the test suite with either full Xcode or only the Command Line Tools installed.
# Extra arguments go to `swift test`, for example: scripts/test.sh --filter TelemetryModelTests
set -eu
cd "$(dirname "$0")/.."

developer_dir=$(xcode-select -p)
plugins="$developer_dir/usr/lib/swift/host/plugins/testing"
case "$developer_dir" in
*/CommandLineTools)
    # The Command Line Tools ship the Swift Testing macros, but SwiftPM does not look there.
    exec swift test -Xswiftc -plugin-path -Xswiftc "$plugins" "$@"
    ;;
*)
    exec swift test "$@"
    ;;
esac
