#!/usr/bin/env bash
# Build NightCatKit (夜猫工具箱) and package an ad-hoc signed IPA with the
# App Group entitlements embedded (adapted from GestaltX's GPL-3.0 build script).
# Re-signing tools such as AltStore / SideStore / Feather read the entitlements
# from the existing signature to decide which App Groups to register, so an
# unsigned IPA would end up without an App Group.
#
# Usage: scripts/build-ipa.sh [output-dir]   (default: build/ipa)
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$(mkdir -p "${1:-$root/build/ipa}" && cd "${1:-$root/build/ipa}" && pwd)"
cd "$root"

version="$(sed -n 's/^[[:space:]]*MARKETING_VERSION = \(.*\);/\1/p' NightCatKit.xcodeproj/project.pbxproj | sort -u)"
if [[ -z "$version" || "$(wc -l <<< "$version")" -ne 1 ]]; then
  echo "Error: expected one MARKETING_VERSION, found: ${version:-none}" >&2
  exit 1
fi
echo "==> Building NightCatKit $version"

# MFi 证书以 .b64 形式入库（GitHub 文本接口推不了二进制），构建时解码到
# 资源路径；本地已有原文件则跳过。
for name in certificate.p7b identity.pk8; do
  target="NightCatKit/Location/MFi/$name"
  if [[ ! -s "$target" && -s "$target.b64" ]]; then
    base64 --decode "$target.b64" > "$target"
    echo "==> Decoded $name from .b64"
  fi
done
for name in certificate.p7b identity.pk8; do
  [[ -s "NightCatKit/Location/MFi/$name" ]] || { echo "Error: missing $name" >&2; exit 1; }
done

mkdir -p build
set +e
xcodebuild -quiet \
  -project NightCatKit.xcodeproj \
  -target NightCatKit \
  -configuration Release \
  -sdk iphoneos \
  ARCHS=arm64 \
  SYMROOT="$root/build" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  build > build/xcbuild.log 2>&1
rc=$?
set -e
if [ $rc -ne 0 ]; then
  cp build/xcbuild.log "$out/NightCatKit_xcodebuild.log"
  echo "=== BUILD FAILED (rc=$rc) — compiler errors: ==="
  grep -E "error:" build/xcbuild.log | head -60 || true
  tail -40 build/xcbuild.log || true
  exit 1
fi
tail -5 build/xcbuild.log

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/Payload" "$out"
cp -R "$root/build/Release-iphoneos/NightCatKit.app" "$stage/Payload/"
app="$stage/Payload/NightCatKit.app"

echo "==> Ad-hoc signing with entitlements"
codesign -f -s - --entitlements NightCatKit/NightCatKit.entitlements "$app"

codesign --verify --strict "$app"
python3 - "$app" <<'VERIFY_ENTITLEMENTS'
import plistlib, subprocess, sys
bundle = sys.argv[1]
subprocess.run(["codesign", "--verify", "--strict", bundle], check=True)
result = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", bundle], capture_output=True, check=True)
entitlements = plistlib.loads(result.stdout)
groups = entitlements.get("com.apple.security.application-groups", [])
if not isinstance(groups, list) or not groups:
    raise SystemExit("Missing usable App Group entitlements in the signed bundle")
if entitlements.get("com.apple.developer.team-identifier"):
    raise SystemExit("A developer Team ID must not be embedded in the ad-hoc package")
metadata = subprocess.run(["codesign", "-dvv", bundle], capture_output=True, text=True, check=True).stderr
if "Signature=adhoc" not in metadata or "TeamIdentifier=not set" not in metadata:
    raise SystemExit("Expected an ad-hoc signature without a developer identity")
print("App retains App Group entitlements with an ad-hoc signature.")
VERIFY_ENTITLEMENTS

ipa="$out/NightCatKit_$version.ipa"
(cd "$stage" && zip -qry "$stage/NightCatKit_$version.ipa" Payload)
mv -f "$stage/NightCatKit_$version.ipa" "$ipa"
echo "==> Wrote $ipa"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "version=$version"
    echo "ipa=$ipa"
  } >> "$GITHUB_OUTPUT"
fi
