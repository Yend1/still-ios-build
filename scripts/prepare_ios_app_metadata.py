"""Set Still's intended document-sharing flags before signing an iPhone archive."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib


def prepare(app):
    app = Path(app)
    info_path = app / 'Info.plist'
    if (app / '_CodeSignature').exists() or (app / 'embedded.mobileprovision').exists():
        raise ValueError('Prepare document sharing before signing; signed apps are left untouched.')
    original = info_path.read_bytes()
    info = plistlib.loads(original)
    if (info.get('CFBundleIdentifier') != 'com.personal.still.notebook'
            or info.get('CFBundleSupportedPlatforms') != ['iPhoneOS']
            or info.get('DTPlatformName') != 'iphoneos'):
        raise ValueError('Expected the unsigned physical-iOS Still app.')
    expected = dict(info, UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True)
    changed = (info.get('UIFileSharingEnabled') is not True
               or info.get('LSSupportsOpeningDocumentsInPlace') is not True)
    encoded = plistlib.dumps(expected, fmt=plistlib.FMT_BINARY, sort_keys=False) if changed else original
    if plistlib.loads(encoded) != expected:
        raise ValueError('App metadata did not round-trip exactly.')
    if changed:
        info_path.write_bytes(encoded)
    return dict(changed=changed, bundle_identifier=expected['CFBundleIdentifier'],
                document_sharing=True, opening_documents_in_place=True,
                original_info_sha256=hashlib.sha256(original).hexdigest(),
                prepared_info_sha256=hashlib.sha256(encoded).hexdigest(),
                signing_performed=False)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    print(json.dumps(prepare(args.app), indent=2))
