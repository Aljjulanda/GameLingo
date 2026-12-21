#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test "$(uname -s)" = Darwin || { echo 'Xcode and macOS are required for Apple builds.' >&2; exit 2; }
xcodebuild -version
for tool in cmake ninja protoc git perl; do command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 2; }; done
python3 -m venv .build/python
source .build/python/bin/activate
# Homebrew protoc 37.0 emits Python gencode 7.37.0. Its runtime must not
# predate that gencode; keep Protobuf's compatibility validation enabled.
python3 -m pip install --disable-pip-version-check 'protobuf==7.37.0'
python3 Scripts/bootstrap.py
protoc --version
# Import the actual pinned generator before spending time on native builds.
python3 .build/sources/pylux/third-party/nanopb/generator/nanopb_generator.py --version
python3 Scripts/collect-notices.py
python3 Scripts/generate-project.py
xcodebuild -resolvePackageDependencies -onlyUsePackageVersionsFromResolvedFile -project GameLingo.xcodeproj -scheme GameLingo
bash Scripts/build-native.sh iphoneos arm64
python3 Scripts/collect-notices.py
