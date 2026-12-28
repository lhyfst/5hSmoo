#!/bin/bash
# Builds Resources/Brand/AppIcon.icns from Resources/Brand/AppIcon.svg (瓷白斜切, launch scope 12-26 §5).
# macOS icon grid: the artwork sits inside the canvas with ~10% margin so the system does not add a second rounding
# or crop it. Uses only built-in tools (sips, iconutil). Re-run after changing the SVG; the .icns is committed.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="Resources/Brand/AppIcon.svg"
OUT="Resources/Brand/AppIcon.icns"
WORK=".build/iconwork"
SET="$WORK/AppIcon.iconset"
mkdir -p "$SET"

# Render the artwork once at high resolution, then place it on a transparent canvas with margins.
sips -s format png -z 824 824 "$SRC" --out "$WORK/art.png" >/dev/null
# Place it on a transparent 1024 canvas with a 100 px margin and a soft system-like shadow.
swift - "$WORK/art.png" "$WORK/master.png" <<'SWIFT'
import AppKit
let args = CommandLine.arguments
let art = NSImage(contentsOfFile: args[1])!
let size = NSSize(width: 1024, height: 1024)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSColor.clear.set()
NSRect(origin: .zero, size: size).fill()
// Soft shadow like system icons.
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowBlurRadius = 22
shadow.set()
art.draw(in: NSRect(x: 100, y: 100, width: 824, height: 824))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
SWIFT

for s in 16 32 128 256 512; do
  sips -z $s $s "$WORK/master.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d "$WORK/master.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$OUT"
cp "$WORK/master.png" Resources/Brand/AppIcon-1024.png
echo "built $OUT"
