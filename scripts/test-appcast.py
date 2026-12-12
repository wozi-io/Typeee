"""Run with /usr/bin/python3 -B scripts/test-appcast.py. No release keys or services."""
import hashlib
import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("validator", SCRIPTS / "verify-appcast.py")
validator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(validator)

SITE = "https://github.com/wozi-io/Typeee/"
NOTES = "<p>Review what changes before upgrading.</p>\n"
DATA = b"synthetic image"


def fixture(signature="test", channel="stable", build="19"):
    test = channel == "test"
    tag = "v2.0.0" + (f"-beta.{build}" if test else "")
    return f"""<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
    <channel><title>Typeee</title><item>
        <title>2.0.0</title><link>{SITE}</link>
        {"<sparkle:channel>test</sparkle:channel>" if test else ""}
        <sparkle:minimumAutoupdateVersion>19</sparkle:minimumAutoupdateVersion>
        <sparkle:version>{build}</sparkle:version>
        <sparkle:shortVersionString>2.0.0</sparkle:shortVersionString>
        <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
        <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
        <description><![CDATA[{NOTES}]]></description>
        <enclosure url="https://github.com/wozi-io/Typeee/releases/download/{tag}/Typeee-{tag[1:]}.dmg"
                   length="{len(DATA)}" type="application/octet-stream" sparkle:edSignature="{signature}"/>
    </item></channel></rss>"""


class AppcastTests(unittest.TestCase):
    def check(self, xml, channel="stable", build="19"):
        return validator.check_item(xml, channel, "2.0.0", build, SITE, NOTES, len(DATA))

    def test_channel_and_major_version(self):
        for channel in ("stable", "test"):
            for build in ("19", "20"):
                xml = fixture(channel=channel, build=build)
                self.assertEqual(self.check(xml, channel, build), "test")
                with self.assertRaises(ValueError):
                    self.check(xml, "test" if channel == "stable" else "stable", build)
        with self.assertRaises(ValueError):
            self.check(fixture(build="18"), build="18")

    def test_rejects_incorrect_release_metadata(self):
        for original, changed in (
            ("<item>", "<item/><item>"),
            ("<item>", "<item><sparkle:criticalUpdate/>"),
            ("<item>", "<item><sparkle:channel>test</sparkle:channel>"),
            ("<item>", "<item><sparkle:version>22</sparkle:version>"),
            ("minimumAutoupdateVersion>19", "minimumAutoupdateVersion>20"),
            ("shortVersionString>2.0.0", "shortVersionString>1.0.0"),
            ("26.0", "25.0"),
            ("arm64", "x86_64"),
            (NOTES, ""),
            ("download/v2.0.0", "latest/download"),
            ("Typeee-2.0.0.dmg", "Typeee.dmg"),
            ("github.com", "example.invalid"),
            (f'length="{len(DATA)}"', 'length="0"'),
            ('sparkle:edSignature="test"', ""),
        ):
            with self.subTest(original=original, changed=changed), self.assertRaises(ValueError):
                self.check(fixture().replace(original, changed))

    def test_exact_bytes_and_public_key(self):
        with tempfile.TemporaryDirectory() as work:
            image = Path(work) / "Typeee-2.0.0.dmg"
            notes = Path(work) / "notes.html"
            xml = Path(work) / "appcast.xml"
            image.write_bytes(DATA)
            notes.write_text(NOTES)
            # Only the disposable public keys and signature leave CryptoKit.
            key, other, signature = subprocess.check_output(
                ["/usr/bin/xcrun", "swift", "-", str(image)], text=True, input="""
import Foundation
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
let image = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
print(key.publicKey.rawRepresentation.base64EncodedString())
print(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString())
print(try key.signature(for: image).base64EncodedString())
""").splitlines()
            xml.write_text(fixture(signature))
            args = (xml, image, notes, "stable", "2.0.0", "19", SITE)
            digest = hashlib.sha256(DATA).hexdigest()
            validator.verify(*args, key, digest)
            with self.assertRaisesRegex(ValueError, "signature"):
                validator.verify(*args, other, digest)
            with self.assertRaisesRegex(ValueError, "changed"):
                validator.verify(*args, key, "0" * 64)
            image.write_bytes(DATA[::-1])
            with self.assertRaisesRegex(ValueError, "signature"):
                validator.verify(*args, key, digest)


if __name__ == "__main__":
    unittest.main()
