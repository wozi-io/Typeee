"""Check the original DMG against Sparkle's generated enclosure before exposing the feed."""
import hashlib
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_item(xml, channel, version, build, site, notes, size):
    require(channel in ("test", "stable") and int(build) >= 19, "Invalid channel or build")
    root = ET.fromstring(xml)
    require(root.tag == "rss" and len(root.findall("channel")) == 1, "Expected one RSS channel")
    items = root.findall("channel/item")
    require(len(items) == 1, "Expected one release")
    item = items[0]

    fields = {
        SPARKLE + "version": build,
        SPARKLE + "shortVersionString": version,
        SPARKLE + "minimumAutoupdateVersion": "19",
        SPARKLE + "minimumSystemVersion": "26.0",
        SPARKLE + "hardwareRequirements": "arm64",
        "link": site,
        "description": notes,
    }
    tag = "v" + version
    if channel == "test":
        tag += "-beta." + build
        fields[SPARKLE + "channel"] = "test"

    # Fail closed on unexpected fields such as criticalUpdate, remote notes or deltas.
    allowed = set(fields) | {"title", "pubDate", "enclosure"}
    require(all(child.tag in allowed for child in item), "Unexpected appcast field")
    for field, value in fields.items():
        matches = item.findall(field)
        require(len(matches) == 1 and matches[0].text == value and not len(matches[0]),
                "Incorrect " + field)

    enclosures = item.findall("enclosure")
    require(len(enclosures) == 1, "Expected one enclosure")
    attributes = dict(enclosures[0].attrib)
    signature = attributes.pop(SPARKLE + "edSignature", None)
    require(signature, "Missing EdDSA signature")
    require(attributes == {
        "url": f"https://github.com/wozi-io/Typeee/releases/download/{tag}/Typeee-{tag[1:]}.dmg",
        "length": str(size),
        "type": "application/octet-stream",
    }, "Incorrect enclosure URL, length or type")
    return signature


def verify_signature(public_key, signature, image):
    # CryptoKit takes just the public key. No signing credentials or Keychain lookup.
    result = subprocess.run(
        ["/usr/bin/xcrun", "swift", "-", public_key, signature, str(image)],
        input="""
import CryptoKit
import Foundation
let args = CommandLine.arguments
guard let rawKey = Data(base64Encoded: args[1]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey),
      let signature = Data(base64Encoded: args[2]),
      let image = try? Data(contentsOf: URL(fileURLWithPath: args[3]), options: .mappedIfSafe),
      key.isValidSignature(signature, for: image) else { exit(1) }
""", text=True)
    require(result.returncode == 0, "DMG signature does not verify with the v2 public key")


def verify(xml, image, notes, channel, version, build, site, public_key, digest):
    image = Path(image)
    html = Path(notes).read_text(encoding="utf-8")
    require(html.strip(), "Release notes are empty")
    signature = check_item(Path(xml).read_bytes(), channel, version, build, site, html,
                           image.stat().st_size)
    verify_signature(public_key, signature, image)
    sha256 = hashlib.sha256()
    with image.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            sha256.update(block)
    require(sha256.hexdigest() == digest, "DMG changed after verification")


if __name__ == "__main__":
    try:
        verify(*sys.argv[1:])
    except (ValueError, OSError, ET.ParseError) as error:
        sys.exit(f"Appcast rejected. {error}")
