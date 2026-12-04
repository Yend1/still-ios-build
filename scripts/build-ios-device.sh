#!/bin/bash
# Prepare an unsigned, physical-iOS archive. Signing/installing is a separate step.
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"
if [[ "$(uname -s)" != Darwin ]]; then
  echo "Device compilation requires a Mac with Xcode." >&2
  exit 1
fi
command -v xcodebuild >/dev/null
if ! command -v xcodegen >/dev/null; then
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install xcodegen
fi
mkdir -p native/build
RUN_DIR="$(mktemp -d "$PROJECT_ROOT/native/build/device.XXXXXX")"
xcodebuild -version | tee "$RUN_DIR/environment.log"
SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
printf 'Physical iOS SDK: %s\n' "$SDK_VERSION" >> "$RUN_DIR/environment.log"
python3 - "$SDK_VERSION" <<'PY'
import sys
if tuple(int(p) for p in sys.argv[1].split('.')[:2]) < (27, 1):
    sys.exit('Still requires the iOS 27.1 or newer SDK; its deployment target remains iOS 17.')
PY
(
  cd native
  xcodegen generate
)
xcodebuild -project native/Still.xcodeproj -scheme Still \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$RUN_DIR/DerivedData" \
  -archivePath "$RUN_DIR/Still-unsigned.xcarchive" \
  CODE_SIGNING_ALLOWED=NO archive 2>&1 | tee "$RUN_DIR/xcodebuild.log"

# Materialize both document-sharing flags before signing.
python3 scripts/prepare_ios_app_metadata.py \
  "$RUN_DIR/Still-unsigned.xcarchive/Products/Applications/Still.app" \
  | tee "$RUN_DIR/document-sharing.json"

# Check the actual platform and executable before publishing anything as a device build.
python3 - "$RUN_DIR" <<'PY'
import hashlib, json, pathlib, plistlib, re, subprocess, sys
root = pathlib.Path(sys.argv[1])
apps = list((root / 'Still-unsigned.xcarchive/Products/Applications').glob('*.app'))
if len(apps) != 1 or apps[0].name != 'Still.app':
    sys.exit('Expected exactly one archived Still.app')
app = apps[0]
with (app / 'Info.plist').open('rb') as stream:
    info = plistlib.load(stream)
if info.get('CFBundleSupportedPlatforms') != ['iPhoneOS'] or info.get('DTPlatformName') != 'iphoneos':
    sys.exit('Archive is not a physical-iOS app')
if info.get('UIFileSharingEnabled') is not True or info.get('LSSupportsOpeningDocumentsInPlace') is not True:
    sys.exit('Archive does not expose its Documents folder for notebook transfers')
types = info.get('UTExportedTypeDeclarations', [])
if not any(item.get('UTTypeIdentifier') == 'com.personal.still.book-backup' and
           item.get('UTTypeTagSpecification', {}).get('public.filename-extension') == ['stillbook']
           for item in types):
    sys.exit('Archive does not register Still book backups')
if not any(item.get('UTTypeIdentifier') == 'com.personal.still.notebook-backup' and
           'public.json' in item.get('UTTypeConformsTo', []) and
           'stillbackup' in item.get('UTTypeTagSpecification', {}).get('public.filename-extension', [])
           for item in types):
    sys.exit('Missing notebook backup file type in device app')
reader_files = ('epub-reader.html', 'fflate-LICENSE.txt', 'preview-paper.json',
                'sample-hokusai-manga.cbz', 'sample-little-nemo.cbz')
for filename in reader_files:
    expected = pathlib.Path('native/Still/Reader', filename).read_bytes()
    packaged = app / filename
    if not packaged.is_file() or hashlib.sha256(packaged.read_bytes()).digest() != hashlib.sha256(expected).digest():
        sys.exit('Archive is missing or altered reader resource: ' + filename)
project = pathlib.Path('native/project.yml').read_text()
build_number = re.search(r"^\s*CURRENT_PROJECT_VERSION:\s*'([0-9]+)'\s*$", project, re.MULTILINE)
if not build_number:
    sys.exit('Missing build number in native/project.yml')
if (info.get('CFBundleIdentifier'), info.get('CFBundleShortVersionString'), info.get('CFBundleVersion')) != (
        'com.personal.still.notebook', '0.1.' + build_number.group(1), build_number.group(1)):
    sys.exit('The device app identifier or version differs from the project')
executable = info.get('CFBundleExecutable', '')
if not executable or pathlib.Path(executable).name != executable:
    sys.exit('Invalid app executable name')
architectures = subprocess.check_output(['xcrun', 'lipo', '-archs', str(app / executable)], text=True).split()
if 'arm64' not in architectures:
    sys.exit('Device app has no arm64 executable')
report = {
    'bundle_identifier': info.get('CFBundleIdentifier'),
    'version': info.get('CFBundleShortVersionString'),
    'build': info.get('CFBundleVersion'),
    'platform': info['DTPlatformName'], 'architectures': architectures,
    'configuration': 'Release', 'signing_requested': False,
    'document_sharing': True, 'opening_documents_in_place': True,
    'verified_book_resources': list(reader_files), 'book_backup_type_registered': True,
    'installable_without_signing': False, 'device_execution_verified': False,
}
(root / 'device-build.json').write_text(json.dumps(report, indent=2) + '\n')
print(json.dumps(report, indent=2))
PY
mkdir "$RUN_DIR/Payload"
ditto "$RUN_DIR/Still-unsigned.xcarchive/Products/Applications/Still.app" "$RUN_DIR/Payload/Still.app"
ditto -c -k --keepParent "$RUN_DIR/Payload" "$RUN_DIR/Still-unsigned.ipa"
(
  cd "$RUN_DIR"
  shasum -a 256 Still-unsigned.ipa > SHA256SUMS.txt
)
echo "Unsigned device artifacts prepared. Apple signing and physical-device testing remain required."
