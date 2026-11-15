#!/bin/bash
# Regenerates App/Assets.xcassets/AppIcon.appiconset from scripts/make-icon.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
SET=App/Assets.xcassets/AppIcon.appiconset
mkdir -p "$SET"
swift scripts/make-icon.swift "$SET/icon_1024.png"
for px in 16 32 64 128 256 512; do
  sips -z $px $px "$SET/icon_1024.png" --out "$SET/icon_$px.png" >/dev/null
done
