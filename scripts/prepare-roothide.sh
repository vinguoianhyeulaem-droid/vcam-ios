#!/usr/bin/env bash
# Prepare an isolated Theos project. Do not rewrite the rootless checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
dest=${1:?supply a new output directory}
mkdir "$dest"
cp -R app daemon shared tweak layout Makefile control entitlements.plist "$dest/"
cd "$dest"

# RootHide bootstrap commands and launchd plists use paths relative to jbroot.
# The native app and daemon still share the real mobile data directory.
for file in layout/DEBIAN/{postinst,prerm,postrm} layout/Library/LaunchDaemons/*.plist; do
    sed -e 's|/var/jb/usr/bin:/var/jb/bin:||g' \
        -e 's|/var/jb/|/|g' \
        -e 's|/var/mobile/Library/VCAMIOS|/rootfs/var/mobile/Library/VCAMIOS|g' \
        -e 's|rootless daemon files missing.*|RootHide daemon files missing." >\&2|' \
        "$file" > "$file.tmp"
    mv "$file.tmp" "$file"
done
chmod +x layout/DEBIAN/*
for script in layout/DEBIAN/*; do sh -n "$script"; done
sed 's/^Architecture: .*/Architecture: iphoneos-arm64e/' control > control.tmp
mv control.tmp control
sed -e 's/^export ARCHS = .*/export ARCHS = arm64e/' \
    -e 's/^export THEOS_PACKAGE_SCHEME = .*/export THEOS_PACKAGE_SCHEME = roothide/' Makefile > Makefile.tmp
mv Makefile.tmp Makefile
sed '/<\/dict>/i\
<key>com.apple.private.security.storage.AppBundles</key><true/>\
<key>com.apple.private.security.storage.AppDataContainers</key><true/>
' entitlements.plist > entitlements.tmp
mv entitlements.tmp entitlements.plist
if grep -r -F '/var/jb/' layout; then
    echo "Unexpected rootless path in RootHide layout" >&2
    exit 1
fi
