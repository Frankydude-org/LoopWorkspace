#!/bin/sh
# Xcode Cloud: prepare Loop's existing app identity and version in an ephemeral checkout.
set -eu
[ "${CI_XCODE_CLOUD:-}" = "TRUE" ] || { echo "Xcode Cloud only"; exit 1; }
case "${CI_START_CONDITION:-}" in
  manual|manual_rebuild) ;;
  *) echo "Only manual Xcode Cloud runs are allowed"; exit 1 ;;
esac
: "${CI_PRIMARY_REPOSITORY_PATH:?Missing repository path}"
: "${CI_TEAM_ID:?Missing Apple team}"
: "${CI_BUILD_NUMBER:?Missing build number}"
case "$CI_TEAM_ID" in
  JZ282977XP|f8e88c4a-be60-46ae-b4dd-646f4649f454) ;;
  *) echo "Unexpected Apple team"; exit 1 ;;
esac
[ "${CI_WORKFLOW:-}" = "Loop Main" ] || { echo "Unexpected workflow"; exit 1; }
case "${CI_BRANCH:-}" in
  xcode-cloud-main|refs/heads/xcode-cloud-main|'') ;;
  *) echo "Unexpected branch"; exit 1 ;;
esac
case "$CI_BUILD_NUMBER" in
  *[!0-9]*|''|0) echo "Invalid Apple build number"; exit 1 ;;
esac
case "${CI_BUNDLE_ID:-}" in
  com.JZ282977XP.loopkit.Loop|'') ;;
  *) echo "Unexpected Apple product identifier"; exit 1 ;;
esac
cd "$CI_PRIMARY_REPOSITORY_PATH"

# Do not update or fetch dependency versions; Xcode Cloud resolves pinned public submodules.
test -f LoopWorkspace.xcworkspace/contents.xcworkspacedata
test -f Loop/Loop.xcodeproj/project.pbxproj
test -f LoopConfigOverride.xcconfig
test -f VersionOverride.xcconfig
grep -Fxq 'MAIN_APP_BUNDLE_IDENTIFIER = com.JZ282977XP.loopkit' LoopConfigOverride.xcconfig
grep -Fxq 'LOOP_DEVELOPMENT_TEAM = JZ282977XP' LoopConfigOverride.xcconfig
grep -Fxq 'LOOP_CODE_SIGN_STYLE = Automatic' LoopConfigOverride.xcconfig

python3 - <<'PY'
import json
import os
import re
from pathlib import Path
import xml.etree.ElementTree as ET

# Verify the public submodule projects needed by the shared workspace.
workspace = Path("LoopWorkspace.xcworkspace/contents.xcworkspacedata")
for node in ET.parse(workspace).iter("FileRef"):
    location = node.attrib.get("location", "")
    if location.startswith("group:") and location.endswith(".xcodeproj"):
        project = Path(location.removeprefix("group:"))
        if project.is_absolute() or ".." in project.parts or not project.is_dir():
            raise SystemExit(f"Missing or unexpected pinned workspace project: {project}")

# The app project lives in a pinned upstream submodule. Preserve the exact
# Xcode-generated manifest in the parent repo and restore it only in this checkout.
manifest = Path("ci_scripts/loop-xcodecloud-manifest.json")
payload = json.loads(manifest.read_text())
if payload != {"id": "15ac7e45-2c27-4c54-9caa-91b3e35ddb89", "targets": [{"id": "265339bc-f72b-43fe-952f-7f77401c9753", "name": "Loop"}]}:
    raise SystemExit("Unexpected Xcode Cloud manifest for Loop; review onboarding")
dest = Path("Loop/Loop.xcodeproj/xcshareddata/xcodecloud/manifest.json")
if dest.exists() and json.loads(dest.read_text()) != payload:
    raise SystemExit("Conflicting Loop Xcode Cloud manifest; review onboarding")
dest.parent.mkdir(parents=True, exist_ok=True)
dest.write_bytes(manifest.read_bytes())
print("Restored verified Loop Xcode Cloud manifest.")

# Preserve the release's marketing version, sync CFBundleVersion through the
# workspace override inherited by the app, Watch and extensions.
version = Path("VersionOverride.xcconfig")
data = version.read_text()
if len(re.findall(r"(?m)^LOOP_MARKETING_VERSION\s*=\s*[0-9]+\.[0-9]+\.[0-9]+\s*$", data)) != 1:
    raise SystemExit("Unexpected Loop marketing version; inspect before building")
data, count = re.subn(r"(?m)^CURRENT_PROJECT_VERSION\s*=\s*[0-9]+[ \t]*$",
                      "CURRENT_PROJECT_VERSION = " + os.environ["CI_BUILD_NUMBER"], data)
if count != 1:
    raise SystemExit("Unexpected Loop build number configuration")
version.write_text(data)

# Resolve only the primary app's two bundle-ID settings in the ephemeral
# submodule checkout. All extension IDs remain derived from the same root.
pbx = Path("Loop/Loop.xcodeproj/project.pbxproj")
text = pbx.read_text()
# The pinned project appends .Loop at project scope (Debug and Release).
# Validate that the configured base expands to the existing app identity for
# every target, including WKCompanionAppBundleIdentifier and the App Group.
if text.count('MAIN_APP_BUNDLE_IDENTIFIER = "$(inherited).Loop";') != 2:
    raise SystemExit("Unexpected Loop project-level bundle suffix; review before building")
old = 'PRODUCT_BUNDLE_IDENTIFIER = "$(MAIN_APP_BUNDLE_IDENTIFIER)";'
new = 'PRODUCT_BUNDLE_IDENTIFIER = com.JZ282977XP.loopkit.Loop;'
if text.count(old) != 2:
    raise SystemExit("Unexpected Loop primary target configurations; review before building")
pbx.write_text(text.replace(old, new))
print("Loop identity and Apple build number aligned; automatic signing and entitlements unchanged.")
PY
