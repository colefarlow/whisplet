#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate --spec app/project.yml
xcodebuild -project app/Whisplet.xcodeproj -scheme Whisplet -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/build/Mac" build
script/prepare-runtime.sh "$PWD/build/Mac/Build/Products/Debug/Whisplet.app"
