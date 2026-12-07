#!/bin/bash
set -euo pipefail
umask 077

if [[ $# -ne 1 || "$1" != *.ipa ]]; then
    echo "Usage: $0 OUTPUT.ipa < clean-source.tar" >&2
    exit 2
fi

stage=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/komanga-unsigned.XXXXXXXX")
trap '/bin/rm -rf "$stage"' EXIT
source="$stage/Source"
/bin/mkdir "$source"
/usr/bin/tar -xf - -C "$source"

if [[ -n "$(/usr/bin/find "$source" \( -type l -o -name '*.local.xcconfig' \) -print -quit)" ]]; then
    echo "The source archive contains a symlink or local build configuration." >&2
    exit 3
fi

# Keep Swift package diagnostics from embedding absolute source paths.
if ! /usr/bin/xcodebuild \
    -project "$source/KomangaPocket.xcodeproj" -scheme KomangaPocket \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$stage/Build" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO 'CODE_SIGN_IDENTITY=' \
    'DEVELOPMENT_TEAM=' 'PROVISIONING_PROFILE=' 'PROVISIONING_PROFILE_SPECIFIER=' \
    PRODUCT_BUNDLE_IDENTIFIER=org.komangapocket.reader 'KOMANGA_APP_AUTHOR=' \
    'OTHER_SWIFT_FLAGS=$(inherited) -Xfrontend -enable-experimental-concise-pound-file' \
    GCC_GENERATE_DEBUGGING_SYMBOLS=NO DEBUG_INFORMATION_FORMAT=dwarf \
    build >"$stage/build.log" 2>&1
then
    /usr/bin/tail -n 80 "$stage/build.log" >&2
    exit 4
fi

app="$stage/Build/Build/Products/Release-iphoneos/KomangaPocket.app"
executable="$app/KomangaPocket"
/usr/bin/xcrun strip -S "$executable"
if /usr/bin/codesign -dvv "$executable" >"$stage/signature.log" 2>&1; then
    # The linker may add an ad-hoc signature to an ARM64 executable.
    if ! /usr/bin/grep -Fxq 'Signature=adhoc' "$stage/signature.log"; then
        echo "The app was signed with an unexpected identity." >&2
        exit 5
    fi
    /usr/bin/codesign --remove-signature "$executable"
fi
if /usr/bin/codesign -dv "$executable" >/dev/null 2>&1; then
    echo "The app executable is still signed." >&2
    exit 5
fi

/usr/bin/python3 - "$app" "$1" "$stage" <<'PYTHON'
import os
import plistlib
import re
import stat
import sys
import tempfile
import zipfile
from pathlib import Path

app, output, stage = map(Path, sys.argv[1:])
info_file = app / "Info.plist"
info = plistlib.loads(info_file.read_bytes())
bundle_id = "org.komangapocket.reader"
if (
    info.get("CFBundleIdentifier") != bundle_id
    or info.get("CFBundleExecutable") != "KomangaPocket"
    or info.get("CFBundlePackageType") != "APPL"
    or info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]
    or sorted(info.get("UIDeviceFamily", [])) != [1, 2]
    or not info.get("CFBundleShortVersionString")
    or not info.get("CFBundleVersion")
    or info.get("PocketAppAuthor")
    or info.get("BGTaskSchedulerPermittedIdentifiers") != [f"{bundle_id}.download.*"]
):
    sys.exit("The app metadata does not match a generic iPhone and iPad release.")
if "PocketAppAuthor" in info:
    del info["PocketAppAuthor"]
    info_file.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))

excluded_names = {
    "_codesignature", "coderesources", "__macosx", ".ds_store", ".git", ".netrc",
    ".credentials", "credentials.json", "auth.json", "userdefaults", "readerpages",
    "komangapocketdownloads.v1", "komangapocketmedia.v1",
}
excluded_suffixes = (
    ".mobileprovision", ".provisionprofile", ".developerprofile", ".entitlements", ".xcent",
    ".xcconfig", ".p8", ".p12", ".debug.dylib", ".dsym", ".readerpage",
)
credential_pattern = re.compile(
    rb"-----BEGIN (?:[A-Z]+ )*PRIVATE KEY-----|"
    rb"(?i:\b(?:Bearer|Basic)[ \t]+[a-z0-9+/._~=-]{20,})|"
    rb"\b(?:gh[pousr]_[a-zA-Z0-9]{36,}|github_pat_[a-zA-Z0-9_]{50,})"
)
home_path_pattern = re.compile(
    rb"(?i)(?:/(?:Users|home)/[^/\x00\s]+/|"
    rb"[A-Z]:[\\/](?:Users|Documents and Settings)[\\/][^\\/\x00\r\n]+[\\/])"
)
provisioning_keys = {
    "ProvisionedDevices", "DeveloperCertificates", "TeamIdentifier", "ApplicationIdentifierPrefix",
    "application-identifier", "com.apple.developer.team-identifier", "keychain-access-groups", "get-task-allow",
}


def contains_provisioning_keys(value):
    if isinstance(value, dict):
        return not provisioning_keys.isdisjoint(value) or any(map(contains_provisioning_keys, value.values()))
    return isinstance(value, list) and any(map(contains_provisioning_keys, value))


private_paths = {os.fsencode(path) for path in (stage, stage.resolve(), Path.home())}
prefix = f"Payload/{app.name}/"
files = {}
for path in sorted(app.rglob("*")):
    relative = path.relative_to(app)
    names = (part.lower() for part in relative.parts)
    if path.is_symlink() or any(
        name in excluded_names or name.endswith(excluded_suffixes)
        or name == ".env" or name.startswith(".env.") or ".local." in name for name in names
    ):
        sys.exit(f"Unexpected file in the app bundle: {relative}")
    if path.is_file():
        files[prefix + relative.as_posix()] = path

binary_name = prefix + "KomangaPocket"
if binary_name not in files or not files[binary_name].stat().st_mode & stat.S_IXUSR:
    sys.exit("The app executable is missing or is not executable.")

output = output.resolve()
with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
    archive = Path(temporary) / output.name
    with zipfile.ZipFile(archive, "w") as ipa:
        for name, path in files.items():
            contents = path.read_bytes()
            if home_path_pattern.search(contents) or any(private_path in contents for private_path in private_paths):
                sys.exit(f"Unexpected local file path in the app bundle: {name}")
            if credential_pattern.search(contents):
                sys.exit(f"Unexpected credential-like data in the app bundle: {name}")
            if path.suffix.lower() == ".plist" and contains_provisioning_keys(plistlib.loads(contents)):
                sys.exit(f"Unexpected provisioning data in the app bundle: {name}")
            entry = zipfile.ZipInfo(name)
            entry.create_system = 3
            mode = 0o755 if path.stat().st_mode & stat.S_IXUSR else 0o644
            entry.external_attr = (stat.S_IFREG | mode) << 16
            ipa.writestr(entry, contents, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)

    with zipfile.ZipFile(archive) as ipa:
        if ipa.namelist() != list(files) or ipa.testzip() is not None:
            sys.exit("The unsigned IPA failed archive validation.")
    archive.replace(output)

print(f"Built {output.name} for iPhone and iPad ({info['CFBundleShortVersionString']}, build {info['CFBundleVersion']}).")
PYTHON
