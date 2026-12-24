#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
VERSION="2.0.0"
BUILD_NUM="2"
DIST_DIR="$SCRIPT_DIR/dist"
APP_DIR="$DIST_DIR/Beacon.app"
STAGE_DIR="$DIST_DIR/dmg-stage"
DMG_PATH="$DIST_DIR/Beacon.dmg"
ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Error: swiftc not found. Install Xcode Command Line Tools first (xcode-select --install)."
  exit 1
fi

rm -rf "$DIST_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$ICONSET_DIR"

echo "1/5 Compiling universal binary (arm64 + x86_64)..."
swiftc -O -target arm64-apple-macos13.0 \
  -framework AppKit -framework CoreBluetooth -framework Foundation -framework ServiceManagement \
  "$SCRIPT_DIR/Beacon.swift" -o "$DIST_DIR/Beacon-arm64"

swiftc -O -target x86_64-apple-macos13.0 \
  -framework AppKit -framework CoreBluetooth -framework Foundation -framework ServiceManagement \
  "$SCRIPT_DIR/Beacon.swift" -o "$DIST_DIR/Beacon-x86_64"

lipo -create "$DIST_DIR/Beacon-arm64" "$DIST_DIR/Beacon-x86_64" -output "$APP_DIR/Contents/MacOS/Beacon"
rm -f "$DIST_DIR/Beacon-arm64" "$DIST_DIR/Beacon-x86_64"
chmod +x "$APP_DIR/Contents/MacOS/Beacon"

echo "2/5 Generating AppIcon.icns..."
cat > "$DIST_DIR/make_icon.swift" << 'SWIFT'
import AppKit
import CoreGraphics

let outDir = CommandLine.arguments[1]
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: px, height: px)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px)

    // macOS-style inset rounded tile
    let inset = s * 0.08
    let tileRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = tileRect.width * 0.225
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let colors = [
        CGColor(red: 0.08, green: 0.16, blue: 0.34, alpha: 1.0),
        CGColor(red: 0.11, green: 0.42, blue: 0.88, alpha: 1.0)
    ] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: s * 0.2, y: inset),
        end: CGPoint(x: s * 0.8, y: s - inset),
        options: []
    )
    ctx.restoreGState()

    // Subtle highlight border
    ctx.addPath(tilePath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()

    // Center beacon dot + radio waves (left & right arcs)
    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    let dotR = s * 0.075
    ctx.fillEllipse(in: CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2))

    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
    ctx.setLineCap(.round)

    let innerR = s * 0.175
    let outerR = s * 0.285
    let lineW = max(1.4, s * 0.052)
    ctx.setLineWidth(lineW)

    let arcSpan: CGFloat = .pi * 0.36
    for r in [innerR, outerR] {
        // Right arc
        ctx.addArc(center: center, radius: r, startAngle: -arcSpan, endAngle: arcSpan, clockwise: false)
        ctx.strokePath()
        // Left arc
        ctx.addArc(center: center, radius: r, startAngle: .pi - arcSpan, endAngle: .pi + arcSpan, clockwise: false)
        ctx.strokePath()
    }

    NSGraphicsContext.restoreGraphicsState()

    let png = rep.representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
}
SWIFT

swift "$DIST_DIR/make_icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET_DIR" "$DIST_DIR/make_icon.swift"

echo "3/5 Writing Info.plist..."
cat > "$APP_DIR/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key>
    <string>Beacon</string>
    <key>CFBundleExecutable</key>
    <string>Beacon</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.beacon.ble-keepalive</string>
    <key>CFBundleName</key>
    <string>Beacon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUM</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Pulses a 0.5-second BLE advertisement every few seconds to keep macOS NearbyInfo advertising active and prevent Universal Control disconnects.</string>
</dict>
</plist>
EOF

echo "4/5 Signing Beacon.app (identity: $SIGN_IDENTITY)..."
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DIR"

echo "5/5 Creating Beacon.dmg..."
mkdir -p "$STAGE_DIR"
cp -R "$APP_DIR" "$STAGE_DIR/Beacon.app"
ln -s /Applications "$STAGE_DIR/Applications"

cat > "$STAGE_DIR/How to Install.txt" << 'EOF'
Beacon - Universal Control Keep-Alive (macOS 13+)
=================================================

IMPORTANT: Install Beacon on your HOST Mac (the Mac your mouse, keyboard,
or trackpad are paired or plugged into).

1. Drag Beacon.app into the Applications folder.
2. Open Beacon from Applications.
   - Because Beacon is a free, unsigned open-source app, macOS Gatekeeper
     may say "Apple could not verify Beacon.app".
   - If you see that warning: click Done, open System Settings -> Privacy &
     Security, scroll down to Security, and click "Open Anyway" next to
     Beacon. (You only have to do this once.)
3. When macOS asks '"Beacon" would like to use Bluetooth', click Allow.
4. Click the radio-wave Beacon icon in your top menu bar and enable
   "Start at Login" so it runs automatically after reboots.

Need to troubleshoot?
Click the Beacon menu bar icon -> Diagnostics to check Universal Control
drops or export a sanitized debug report (no personal names, MAC addresses,
or IPs are included).

Source code & full instructions:
https://github.com/dhirnitish/beacon
EOF

hdiutil create -volname "Beacon" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$STAGE_DIR"

echo ""
echo "=== Build complete ==="
lipo -info "$APP_DIR/Contents/MacOS/Beacon"
ls -lh "$DMG_PATH"
shasum -a 256 "$DMG_PATH"
