#!/bin/zsh
# Runs SwiftPM on the app package, for example `App/Scripts/swift.sh test`.
#
# With Xcode selected this is plain `swift`. With only the Command Line Tools, two things
# need help: the 27 SDK declares @State as a macro whose plugin ships only with Xcode, so
# this uses the newest 26 SDK; and Swift Testing's plugin is outside the default search path.
set -euo pipefail
command=${1:?usage: swift.sh build|test|run [arguments]}
shift
cd "${0:A:h}/.."
developer_dir=$(xcode-select -p)
flags=()
if [[ $developer_dir == */CommandLineTools ]]; then
    sdks=($developer_dir/SDKs/MacOSX26.*.sdk(Nn))
    (( $#sdks )) || { print -u2 "No macOS 26 SDK found. Install Xcode to build the app."; exit 1 }
    export SDKROOT=${sdks[-1]}
    flags=(-Xswiftc -plugin-path -Xswiftc $developer_dir/usr/lib/swift/host/plugins/testing)
fi
exec swift $command $flags "$@"
