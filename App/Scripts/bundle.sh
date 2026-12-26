#!/bin/zsh
# Builds App/.build/DarwinScope.app, signed ad hoc for this Mac only.
set -euo pipefail
cd "${0:A:h}/.."
Scripts/swift.sh build -c release --product DarwinScope
products=$(Scripts/swift.sh build -c release --product DarwinScope --show-bin-path)
# The test programs that the Profile screen starts. The app looks for them next to itself.
programs=(SyntheticWorkload PhaseWorkload AlgorithmWorkload)
for program in $programs; do Scripts/swift.sh build -c release --product $program; done
app=.build/DarwinScope.app
rm -rf $app
mkdir -p $app/Contents/MacOS
for program in DarwinScope $programs; do cp $products/$program $app/Contents/MacOS/; done
cat > $app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>DarwinScope</string>
    <key>CFBundleIdentifier</key><string>io.github.saadcoder28.darwinscope</string>
    <key>CFBundleName</key><string>DarwinScope</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
for program in $programs; do codesign --force --sign - $app/Contents/MacOS/$program; done
codesign --force --sign - $app
print "Built ${app:A}"
