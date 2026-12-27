#!/bin/bash

# Builds a small iOS app, cleans its Xcode data with BuildBroom, and builds it again.
# Everything is built in, and cleaned from, a temporary folder, so it is safe on your own
# Mac: your DerivedData, simulators, device symbols and caches are not touched.
# Simulators are left out, as simctl has only the real ones.
#
#   tests/samples/xcode.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/buildbroom-xcode.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
SERVER=""
trap '[ -n "$SERVER" ] && kill "$SERVER" 2>/dev/null; rm -rf "$WORK"' EXIT

# Everything the cleanup reads or removes is redirected into the temporary folder.
export BB_DEVELOPER_DIR="$WORK/Developer" BB_CACHES_DIR="$WORK/Caches" BB_CLEANUP_LOG_DIR="$WORK/logs"
export BB_CUSTOM_DERIVED_DATA=""
# The "Xcode is running" check is about your real projects, not these.
export BB_SKIP_PROCESS_CHECK=1
DERIVED="$BB_DEVELOPER_DIR/Xcode/DerivedData"
SPM="$BB_CACHES_DIR/org.swift.swiftpm"
SUPPORT="$BB_DEVELOPER_DIR/Xcode/iOS DeviceSupport"
REAL_DERIVED="$HOME/Library/Developer/Xcode/DerivedData"

step() { echo; echo "=== $* ==="; }
fail() { echo "❌ $*"; exit 1; }
passed() { echo "✅ $*"; }
age() { local p; for p in "$@"; do find "$p" -exec touch -h -t 202001010000 {} +; done; }
gone() { local p; for p in "$@"; do [ ! -e "$p" ] || fail "should be removed: $p"; passed "removed: ${p#"$WORK"/}"; done; }
there() { local p; for p in "$@"; do [ -e "$p" ] || fail "should be kept: $p"; passed "kept: ${p#"$WORK"/}"; done; }
clean() { OUT="$("$ROOT/bin/buildbroom" xcode "$@" 2>&1)" || { echo "$OUT"; fail "buildbroom xcode failed"; }; echo "$OUT"; }
real_samples() { find "$REAL_DERIVED" -maxdepth 1 -name 'BroomSample-*' 2>/dev/null | wc -l | tr -d ' '; }

make_package() {
    mkdir -p "$WORK/Greeting/Sources/Greeting"
    cat > "$WORK/Greeting/Package.swift" <<'SWIFT'
// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "Greeting", products: [.library(name: "Greeting", targets: ["Greeting"])],
                      targets: [.target(name: "Greeting")])
SWIFT
    echo 'public let greeting = "Hello"' > "$WORK/Greeting/Sources/Greeting/Greeting.swift"
    git -C "$WORK/Greeting" init -q
    git -C "$WORK/Greeting" add -A
    git -C "$WORK/Greeting" -c user.name=sample -c user.email=sample@example.invalid commit -qm sample
    git -C "$WORK/Greeting" tag 1.0.0
    # Xcode only keeps a download cache for packages fetched from a server, so serve this one
    # from this Mac, to this Mac only.
    PORT=$((20000 + RANDOM % 20000))
    "$(git --exec-path)/git-daemon" --base-path="$WORK" --export-all --listen=127.0.0.1 --port="$PORT" &
    SERVER=$!
    sleep 1
}

# make_app <folder>: an iOS app that uses the package.
make_app() {
    mkdir -p "$1/BroomSample" "$1/BroomSample.xcodeproj"
    cat > "$1/BroomSample/App.swift" <<'SWIFT'
import Greeting
import SwiftUI

@main
struct BroomSampleApp: App {
    var body: some Scene { WindowGroup { Text(greeting) } }
}
SWIFT
    cat > "$1/BroomSample.xcodeproj/project.pbxproj" <<PBX
// !\$*UTF8*\$!
{
  archiveVersion = 1; objectVersion = 77; rootObject = A00000000000000000000001;
  objects = {
    A00000000000000000000001 = { isa = PBXProject; buildConfigurationList = A00000000000000000000007;
      mainGroup = A00000000000000000000002; productRefGroup = A00000000000000000000002;
      packageReferences = ( A0000000000000000000000B ); targets = ( A00000000000000000000003 ); };
    A00000000000000000000002 = { isa = PBXGroup; children = ( A00000000000000000000004, A00000000000000000000005 ); sourceTree = "<group>"; };
    A00000000000000000000003 = { isa = PBXNativeTarget; name = BroomSample; productName = BroomSample;
      buildConfigurationList = A00000000000000000000009; productReference = A00000000000000000000005;
      productType = "com.apple.product-type.application"; buildPhases = ( A0000000000000000000000E, A0000000000000000000000F );
      fileSystemSynchronizedGroups = ( A00000000000000000000004 ); packageProductDependencies = ( A0000000000000000000000C ); };
    A00000000000000000000004 = { isa = PBXFileSystemSynchronizedRootGroup; path = BroomSample; sourceTree = "<group>"; };
    A00000000000000000000005 = { isa = PBXFileReference; explicitFileType = wrapper.application; path = BroomSample.app; sourceTree = BUILT_PRODUCTS_DIR; };
    A0000000000000000000000E = { isa = PBXSourcesBuildPhase; files = (); };
    A0000000000000000000000F = { isa = PBXFrameworksBuildPhase; files = ( A0000000000000000000000D ); };
    A0000000000000000000000B = { isa = XCRemoteSwiftPackageReference; repositoryURL = "git://127.0.0.1:$PORT/Greeting";
      requirement = { kind = exactVersion; version = 1.0.0; }; };
    A0000000000000000000000C = { isa = XCSwiftPackageProductDependency; package = A0000000000000000000000B; productName = Greeting; };
    A0000000000000000000000D = { isa = PBXBuildFile; productRef = A0000000000000000000000C; };
    A00000000000000000000006 = { isa = XCBuildConfiguration; name = Debug; buildSettings = { SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 17.0; SWIFT_VERSION = 5.0; }; };
    A00000000000000000000007 = { isa = XCConfigurationList; buildConfigurations = ( A00000000000000000000006 ); defaultConfigurationName = Debug; };
    A00000000000000000000008 = { isa = XCBuildConfiguration; name = Debug; buildSettings = { PRODUCT_NAME = BroomSample; PRODUCT_BUNDLE_IDENTIFIER = example.invalid.broomsample; GENERATE_INFOPLIST_FILE = YES; }; };
    A00000000000000000000009 = { isa = XCConfigurationList; buildConfigurations = ( A00000000000000000000008 ); defaultConfigurationName = Debug; };
  };
}
PBX
}

build() {
    xcodebuild -quiet -project "$1/BroomSample.xcodeproj" -scheme BroomSample \
        -destination 'generic/platform=iOS Simulator' -IDECustomDerivedDataLocation="$DERIVED" \
        -packageCachePath "$SPM" CODE_SIGNING_ALLOWED=NO build > "$WORK/build.log" 2>&1 \
        || { tail -40 "$WORK/build.log"; fail "the build of $1 failed"; }
}
# The DerivedData folder of the app at this path.
derived_of() {
    local info
    for info in "$DERIVED"/*/info.plist; do
        [ "$(plutil -extract WorkspacePath raw "$info")" -ef "$1/BroomSample.xcodeproj" ] && { dirname "$info"; return; }
    done
    fail "no DerivedData for $1"
}

before="$(real_samples)"
step "Build two copies of a sample iOS app into a temporary folder ($(xcodebuild -version | head -1))"
make_package
make_app "$WORK/old"; make_app "$WORK/recent"
build "$WORK/old"; build "$WORK/recent"
old="$(derived_of "$WORK/old")"; recent="$(derived_of "$WORK/recent")"
there "$old" "$recent"
[ -n "$(ls -A "$SPM/repositories" 2>/dev/null)" ] || fail "the build cached no package download"
passed "the package download was cached"
[ "$(real_samples)" = "$before" ] || fail "a build landed in your real DerivedData"
# Device symbols only come from a real device, so these two are stand-ins.
mkdir -p "$SUPPORT/iPhone15,4 17.0 (21A329)" "$SUPPORT/iPhone15,4 18.0 (22A123)"
age "$old" "$SUPPORT"

step "List: nothing is deleted"
clean --dry-run --derived-data --device-support
case "$OUT" in *"$(basename "$old")"*) passed "lists the old build" ;; *) fail "the old build is not listed" ;; esac
case "$OUT" in *"$(basename "$recent")"*) fail "the recent build is listed" ;; esac
there "$old" "$SUPPORT/iPhone15,4 17.0 (21A329)"

step "Clean DerivedData and device symbols"
clean --apply --yes --derived-data --device-support
gone "$old" "$SUPPORT/iPhone15,4 17.0 (21A329)"
there "$recent" "$SUPPORT/iPhone15,4 18.0 (22A123)" "$WORK/old/BroomSample/App.swift"

step "The cleaned app still builds"
build "$WORK/old"
passed "builds after its DerivedData was removed"

step "Swift package downloads and compiler caches, then build both again"
clean --apply --yes --spm-cache --compiler-caches
case "$OUT" in *"Swift package downloads"*) passed "lists the package downloads" ;; *) fail "the package downloads are not listed" ;; esac
gone "$DERIVED/ModuleCache.noindex"
[ -z "$(ls -A "$SPM" 2>/dev/null)" ] || { ls "$SPM"; fail "the package cache is not empty"; }
passed "removed: the package downloads"
build "$WORK/old"; build "$WORK/recent"
passed "both build again"
[ "$(real_samples)" = "$before" ] || fail "a build landed in your real DerivedData"
passed "your real DerivedData was not used"
