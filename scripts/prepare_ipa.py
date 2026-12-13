"""Add private Meta configuration locally to an UNSIGNED OpenVision IPA.

No network, shell commands, extraction, signing, or secret output. Python 3.10+.
Use only before signing. The generated IPA contains the Meta client token and
must stay private. Provider API keys belong in the app's settings on the phone.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import tempfile
import zipfile


def read_config(path):
    values = {}
    for line in Path(path).read_text(encoding="utf-8-sig").splitlines():
        line = line.strip()
        if not line or line.startswith("//"):
            continue
        key, separator, value = line.partition("=")
        if separator:
            values[key.strip()] = value.strip()
    patterns = {
        "DEVELOPMENT_TEAM": r"[A-Z0-9]{10}",
        "PRODUCT_BUNDLE_IDENTIFIER": r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+){2,}",
        "META_APP_ID": r"[0-9]+",
        "APP_LINK_URL_SCHEME": r"[A-Za-z][A-Za-z0-9+.-]*",
    }
    for key, pattern in patterns.items():
        if not re.fullmatch(pattern, values.get(key, "")):
            raise ValueError(f"Invalid or missing {key}; configuration values are not printed")
    token = values.get("CLIENT_TOKEN", "")
    prefix = "AR|" + values["META_APP_ID"] + "|"
    if not token.startswith(prefix) or not re.fullmatch(r"[A-Za-z0-9_-]+", token[len(prefix):]):
        raise ValueError("CLIENT_TOKEN must have the matching AR|APP_ID|TOKEN format")
    if any("YOUR_" in value or "yourcompany" in value for value in values.values()):
        raise ValueError("Replace template placeholders before preparing the IPA")
    return values


def prepare(source, destination, config, developer_mode=False):
    source, destination = Path(source).resolve(), Path(destination).resolve()
    if source == destination or destination.exists():
        raise ValueError("Choose a new output path; input and existing files are never overwritten")
    if not destination.parent.is_dir():
        raise ValueError("Output directory must already exist")
    temporary = None
    try:
        with zipfile.ZipFile(source) as original:
            entries = original.infolist()
            names = [entry.filename for entry in entries]
            if len(names) != len(set(names)):
                raise ValueError("Duplicate archive entries are not supported")
            for name in names:
                if "\\" in name or PurePosixPath(name).is_absolute() or ".." in PurePosixPath(name).parts:
                    raise ValueError("Unsafe archive path")
            info_names = [name for name in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
            if len(info_names) != 1:
                raise ValueError("Expected exactly one top-level iOS application")
            info_name = info_names[0]
            app_root = info_name.removesuffix("Info.plist")
            # Vendor frameworks may carry their vendor's signatures even in an
            # unsigned app. Only an existing signature/profile on this app matters.
            if any(name.startswith(app_root + "_CodeSignature/") or name == app_root + "embedded.mobileprovision" for name in names):
                raise ValueError("Input app must be unsigned and unprovisioned; obtain the unsigned CI artifact")
            app_info = plistlib.loads(original.read(info_name))
            if app_info.get("CFBundleExecutable") != "OpenVision":
                raise ValueError("Expected an OpenVision application")
            if app_info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]:
                raise ValueError("Expected a physical iPhone build, not a simulator build")
            app_info["CFBundleIdentifier"] = config["PRODUCT_BUNDLE_IDENTIFIER"]
            app_info["CFBundleURLTypes"] = [{
                "CFBundleTypeRole": "Editor",
                "CFBundleURLName": config["PRODUCT_BUNDLE_IDENTIFIER"],
                "CFBundleURLSchemes": [config["APP_LINK_URL_SCHEME"]],
            }]
            wearables = app_info.setdefault("MWDAT", {})
            if developer_mode:
                # Meta's portal explicitly says not to set production credentials
                # for Developer Mode. Keep the required custom-scheme callback.
                for key in ("MetaAppID", "ClientToken", "TeamID"):
                    wearables.pop(key, None)
            else:
                wearables.update({
                    "MetaAppID": config["META_APP_ID"],
                    "ClientToken": config["CLIENT_TOKEN"],
                    "TeamID": config["DEVELOPMENT_TEAM"],
                })
            wearables["AppLinkURLScheme"] = config["APP_LINK_URL_SCHEME"] + "://"
            new_info = plistlib.dumps(app_info, fmt=plistlib.FMT_BINARY, sort_keys=False)
            handle, temporary = tempfile.mkstemp(prefix=".openvision-", suffix=".ipa", dir=destination.parent)
            os.close(handle)
            with zipfile.ZipFile(temporary, "w") as output:
                for entry in entries:
                    output.writestr(entry, new_info if entry.filename == info_name else original.read(entry))
        # Verify the rewritten plist and ZIP integrity before making it the output.
        with zipfile.ZipFile(temporary) as output:
            if output.testzip() is not None or output.read(info_name) != new_info:
                raise ValueError("Output verification failed")
        os.rename(temporary, destination)
        temporary = None
        return hashlib.sha256(destination.read_bytes()).hexdigest()
    finally:
        if temporary is not None:
            Path(temporary).unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--config", type=Path, default=Path("Config.xcconfig"))
    parser.add_argument("--developer-mode", action="store_true",
                        help="Omit Meta production credentials; requires Meta AI Developer Mode on the phone")
    parser.add_argument("--bundle-id", help="Stable bundle ID for Developer Mode preparation")
    parser.add_argument("--url-scheme", default="openvision")
    arguments = parser.parse_args()
    try:
        if arguments.developer_mode:
            if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+){2,}", arguments.bundle_id or ""):
                raise ValueError("Developer Mode needs a valid bundle ID")
            if not re.fullmatch(r"[A-Za-z][A-Za-z0-9+.-]*", arguments.url_scheme):
                raise ValueError("Invalid callback scheme")
            config = {"PRODUCT_BUNDLE_IDENTIFIER": arguments.bundle_id,
                      "APP_LINK_URL_SCHEME": arguments.url_scheme}
        else:
            config = read_config(arguments.config)
        digest = prepare(arguments.input, arguments.output, config, arguments.developer_mode)
    except (ValueError, OSError, zipfile.BadZipFile, plistlib.InvalidFileException):
        # Never include exception payloads from a plist or config: they can contain credentials.
        parser.exit(1, "Preparation failed. Check the unsigned device IPA, configuration format, and a new output path. No values were logged.\n")
    print(json.dumps({"status": "prepared, still unsigned", "sha256": digest,
                      "mode": "Meta Developer Mode" if arguments.developer_mode else "Meta project credentials",
                      "privacy": "Sign locally. Keep credential-configured builds private."}, indent=2))


if __name__ == "__main__":
    main()
