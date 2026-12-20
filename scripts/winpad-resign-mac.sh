#!/bin/bash
#
# Re-sign WinPad.ipa on a Mac with Apple's own codesign, using a development
# provisioning profile you made on developer.apple.com, so the app keeps
# Increased Memory Limit (and Extended Virtual Addressing) and get-task-allow
# for JIT. Optionally installs it on a connected iPad with devicectl.
#
# usage: winpad-resign-mac.sh WinPad.ipa WinPad.mobileprovision [DEVICE]
#   DEVICE  name or UDID from `xcrun devicectl list devices`; omit to only
#           write WinPad-signed.ipa next to the input IPA.
#
# Needs: Xcode (for codesign and devicectl), the "Apple Development"
# certificate the profile was made with, in your login keychain.

set -euo pipefail

IPA=${1:?usage: $0 WinPad.ipa WinPad.mobileprovision [DEVICE]}
PROFILE=${2:?usage: $0 WinPad.ipa WinPad.mobileprovision [DEVICE]}
DEVICE=${3:-}

IPA=$(cd "$(dirname "$IPA")" && pwd)/$(basename "$IPA")
PROFILE=$(cd "$(dirname "$PROFILE")" && pwd)/$(basename "$PROFILE")
OUT="$(dirname "$IPA")/WinPad-signed.ipa"
WORK=$(mktemp -d /tmp/winpad-resign.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
PB=/usr/libexec/PlistBuddy

echo "== Reading the provisioning profile"
security cms -D -i "$PROFILE" > "$WORK/profile.plist"
# Writes entitlements.plist and cert-N.der, prints "TEAM BUNDLE_ID CERT_COUNT"
read -r TEAM_ID BUNDLE_ID CERT_COUNT < <(python3 -I - "$WORK" <<'EOF'
import plistlib, sys, os
work = sys.argv[1]
p = plistlib.load(open(os.path.join(work, "profile.plist"), "rb"))
ent = p["Entitlements"]
team = p["TeamIdentifier"][0]
bundle = ent["application-identifier"][len(team) + 1:]
plistlib.dump(ent, open(os.path.join(work, "entitlements.plist"), "wb"))
certs = p.get("DeveloperCertificates", [])
for i, c in enumerate(certs):
    open(os.path.join(work, f"cert-{i}.der"), "wb").write(c)
print(team, bundle, len(certs))
EOF
)
echo "   App ID: $TEAM_ID.$BUNDLE_ID"
if [[ "$BUNDLE_ID" == *"*"* ]]; then
    echo "!! This profile is for a wildcard App ID. Increased Memory Limit needs an explicit App ID; make the profile for one." >&2
    exit 1
fi
has_ent() { [ "$($PB -c "Print :$1" "$WORK/entitlements.plist" 2>/dev/null)" = "true" ]; }
if ! has_ent get-task-allow; then
    echo "!! The profile does not grant get-task-allow, which JIT needs. Make an iOS App Development profile, not Ad Hoc or App Store." >&2
    exit 1
fi
if ! has_ent com.apple.developer.kernel.increased-memory-limit; then
    echo "!! The profile does not grant Increased Memory Limit. Turn it on for $BUNDLE_ID under Identifiers, then edit/regenerate the profile and download it again." >&2
    exit 1
fi
if has_ent com.apple.developer.kernel.extended-virtual-addressing; then
    echo "   Profile grants: increased-memory-limit, extended-virtual-addressing, get-task-allow"
else
    echo "   Profile grants: increased-memory-limit, get-task-allow (extended-virtual-addressing not enabled; optional)"
fi

echo "== Finding the signing certificate from the profile"
# Match the profile's certificates to a code signing identity in the keychain by SHA-1.
IDENTITIES=$(security find-identity -v -p codesigning)
IDENTITY=
for ((i = 0; i < CERT_COUNT; i++)); do
    SHA=$(openssl dgst -sha1 "$WORK/cert-$i.der" | awk '{print toupper($NF)}')
    if grep -q "$SHA" <<<"$IDENTITIES"; then
        IDENTITY=$SHA
        break
    fi
done
if [ -z "$IDENTITY" ]; then
    echo "!! None of the profile's certificates is in your keychain with its private key." >&2
    echo "   In Xcode: Settings > Accounts > your team > Manage Certificates > + > Apple Development," >&2
    echo "   then edit the profile on developer.apple.com to include that certificate and download it again." >&2
    exit 1
fi
echo "   Using $(grep "$IDENTITY" <<<"$IDENTITIES" | sed 's/.*"\(.*\)"/\1/')"

echo "== Unpacking $IPA"
ditto -x -k "$IPA" "$WORK/ipa"
APP=$(ls -d "$WORK"/ipa/Payload/*.app | head -1)

# The iOS 26 helper extension (qemu-img convert/resize/snapshots) would need a
# second App ID and profile. Windows setup and running a VM don't use it.
rm -rf "$APP/Extensions" "$APP/PlugIns"

$PB -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Info.plist"
cp "$PROFILE" "$APP/embedded.mobileprovision"

echo "== Signing frameworks"
for fw in "$APP"/Frameworks/*.framework; do
    # The dependency frameworks ship a minimal Info.plist; give codesign a package type.
    $PB -c "Print :CFBundlePackageType" "$fw/Info.plist" >/dev/null 2>&1 ||
        $PB -c "Add :CFBundlePackageType string FMWK" "$fw/Info.plist"
    codesign --force --sign "$IDENTITY" --timestamp=none "$fw"
done
find "$APP/Frameworks" -maxdepth 1 -type f \( -name '*.dylib' -o -name '*.so' \) -exec \
    codesign --force --sign "$IDENTITY" --timestamp=none {} \;

echo "== Signing the app with the profile's entitlements"
codesign --force --sign "$IDENTITY" --timestamp=none --entitlements "$WORK/entitlements.plist" "$APP"

echo "== Verifying"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --entitlements "$WORK/signed.plist" --xml "$APP"
python3 -I -c 'import plistlib,sys;e=plistlib.load(open(sys.argv[1],"rb"));[print("   signed with",k,"=",e.get(k)) for k in ("com.apple.developer.kernel.increased-memory-limit","com.apple.developer.kernel.extended-virtual-addressing","get-task-allow")]' "$WORK/signed.plist"

(cd "$WORK/ipa" && rm -f "$OUT" && zip -qry "$OUT" Payload)
echo "== Wrote $OUT"

if [ -n "$DEVICE" ]; then
    echo "== Installing on $DEVICE (unlock the iPad)"
    xcrun devicectl device install app --device "$DEVICE" "$APP"
    echo "== Installed $BUNDLE_ID"
fi
