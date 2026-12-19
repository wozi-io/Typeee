"""Plan against GitHub's releases, then publish only a notarized and verified image."""
import base64
import hashlib
import html
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

REPO = "wozi-io/Typeee"
FEEDS = {"test": "v2/test/appcast.xml", "stable": "v2/appcast.xml"}
VERSION = re.compile(r"v(\d+)\.(\d+)\.(\d+)(?:-beta\.(\d+))?")
MARKER = re.compile(r"(?:^|\n)<!-- typeee ([0-9a-f]{40}) (\d+) ([0-9a-f]{64}) ([0-9a-f]{64}) -->\s*\Z")
INFO = Path("Resources/Info.plist")


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def files(tag):
    # Matches image_name in distribution-common.sh, which every build and check enforces.
    return f"Typeee-{tag[1:]}.dmg", "appcast.xml"


def api(path, method="GET", data=None, paginate=False):
    args = ["gh", "api", f"repos/{REPO}/{path}", "-X", method]
    if data is not None:
        args.extend(["--input", "-"])
    if paginate:
        args.extend(["--paginate", "--slurp"])
    result = subprocess.run(args, check=True, stdout=subprocess.PIPE,
                            input=json.dumps(data).encode() if data is not None else None)
    parsed = json.loads(result.stdout)
    return [item for page in parsed for item in page] if paginate else parsed


def feed_state():
    tree = api("git/trees/gh-pages?recursive=1")
    require(not tree["truncated"], "Incomplete gh-pages tree")
    blobs = {v["path"]: v["sha"] for v in tree["tree"]}
    feeds = {}
    for lane, path in FEEDS.items():
        if path in blobs:
            sha = blobs[path]
            data = base64.b64decode(api(f"git/blobs/{sha}")["content"])
            xml = ET.fromstring(data)
            number = max(int(e.text) for e in xml.iter(
                "{http://www.andymatuschak.org/xml-namespaces/sparkle}version"))
            feeds[lane] = (number, sha, data)
    return feeds


def version_tuple(value):
    require(re.fullmatch(r"\d+\.\d+\.\d+", value), "Expected a numeric three-part version")
    return tuple(map(int, value.split(".")))


def plan(lane, commit, minimum, releases, feeds):
    # The checked-in version is a floor. Both channels consume one build sequence.
    version = version_tuple(minimum)
    previous = max([18] + [value[0] for value in feeds.values()])
    existing = None
    for entry in releases:
        match = VERSION.fullmatch(entry["tag_name"])
        if not match:
            continue
        beta = match[4] is not None
        record = MARKER.search(entry["body"] or "")
        if not entry["draft"]:
            require(bool(entry["prerelease"]) == beta, "Release channel disagrees with its tag")
            if not beta:
                x, y, z = map(int, match.groups()[:3])
                version = max(version, (x, y, z + 1))
        if record:
            if record[1] == commit and (lane == "test") == beta:
                existing = entry
            if not entry["draft"] or entry is not existing:
                previous = max(previous, int(record[2]))
        elif beta:
            previous = max(previous, int(match[4]))
    if existing:
        tag = existing["tag_name"]
        build = int(MARKER.search(existing["body"])[2])
        require(build >= feeds.get(lane, (0,))[0], "A newer build already owns this feed")
        require(not existing["draft"] or build > previous, "Stale draft. Review before assigning a fresh build.")
        return tag, tag.split("-")[0][1:], build, previous
    build = previous + 1
    number = ".".join(map(str, version))
    tag = f"v{number}" + (f"-beta.{build}" if lane == "test" else "")
    return tag, number, build, previous


def check_target(entry, tag, commit, beta, existing_tag):
    if not entry:
        require(not existing_tag, "Tag exists without a managed release")
        return "build"
    record = MARKER.search(entry["body"] or "")
    if record:
        require(record[1] == commit and entry["prerelease"] == beta, "Release belongs to a different build")
        if entry["draft"] and not entry["assets"] and not existing_tag:
            require(entry["target_commitish"] == commit, "Draft target changed")
            return "build"
        require({a["name"] for a in entry["assets"]} == set(files(tag)),
                "Incomplete release assets. Review the draft before retrying.")
        return "resume"
    # The initial approved draft predates automation. Preserve its reviewed notes.
    require(not existing_tag and tag == "v2.0.0" and not beta and entry["draft"]
            and not entry["prerelease"] and not entry["assets"] and entry["name"] == "Typeee 2.0.0"
            and entry["target_commitish"] in ("main", commit),
            "Unexpected draft or published tag. Refusing to overwrite it.")
    return "build"


def prepare(root, lane, commit):
    branch = "dev" if lane == "test" else "main"
    require(os.environ["GITHUB_REF"] == "refs/heads/" + branch, "Wrong release branch")
    data = plistlib.loads(INFO.read_bytes())
    releases = api("releases?per_page=100", paginate=True)
    feeds = feed_state()
    tag, number, build, previous = plan(lane, commit, data["CFBundleShortVersionString"], releases, feeds)
    entry = next((e for e in releases if e["tag_name"] == tag), None)
    refs = api(f"git/matching-refs/tags/{tag}")
    ref = next((r for r in refs if r["ref"] == "refs/tags/" + tag), None)
    require(not ref or ref["object"]["sha"] == commit, "Tag points to another commit")
    mode = check_target(entry, tag, commit, lane == "test", ref)
    if mode == "build":
        # Never ship an older merge on a late retry after a newer release.
        for old in releases:
            m = MARKER.search(old["body"] or "")
            if m and not old["draft"] and old["prerelease"] == (lane == "test"):
                diff = api(f"compare/{m[1]}...{commit}")
                require(diff["status"] == "ahead", "This merge is older than the latest release")
                break
    data.update(CFBundleShortVersionString=number, CFBundleVersion=str(build))
    INFO.write_bytes(plistlib.dumps(data, sort_keys=False))
    name = f"Typeee {number}" + (f" Beta {build}" if lane == "test" else "")
    notes = Path("docs/releases") / (number + ".html")
    text = notes.read_text() if notes.is_file() else (
        f"<p>See the <a href=\"https://github.com/{REPO}/releases/tag/{tag}\">release notes</a> for changes.</p>")
    if lane == "test":
        text = f"<p><strong>{html.escape(name)}</strong> is a prerelease for testing. Installing it replaces your current copy.</p>\n" + text
    (root / "notes.html").write_text(text)
    (root / "plan.json").write_text(json.dumps(dict(tag=tag, build=build, name=name, mode=mode,
                                                   draft_id=entry["id"] if entry else None)))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"mode={mode}\nprevious={previous}\ntag={tag}\nimage={files(tag)[0]}", file=output)
    print(f"{mode}: {name} ({build}) at {commit}")


def run(*args):
    subprocess.run(args, check=True)


def hashes(root, tag):
    return [hashlib.sha256((root / name).read_bytes()).hexdigest() for name in files(tag)]


def publish_release(root, lane, commit, info):
    tag = info["tag"]
    beta = lane == "test"
    draft_id = info["draft_id"]
    entry = api(f"releases/{draft_id}") if draft_id else None
    if info["mode"] == "resume":
        require(check_target(entry, tag, commit, beta, None) == "resume", "Release changed")
        run("gh", "release", "download", tag, "--repo", REPO, "--dir", str(root),
            *(arg for name in files(tag) for arg in ("--pattern", name)))
        record = MARKER.search(entry["body"])
        require(hashes(root, tag) == [record[3], record[4]], "Release asset hash mismatch")
    # Reverify the precise image and EdDSA feed even on retry.
    run("bash", "scripts/ci/validate-assets.sh", lane, str(root))
    if info["mode"] == "build":
        require(check_target(entry, tag, commit, beta, None) == "build", "Draft changed")
        require(not any(r["ref"] == "refs/tags/" + tag for r in api(f"git/matching-refs/tags/{tag}")),
                "Tag already exists")
        if entry:
            require(entry["tag_name"] == tag, "Draft tag changed")
            body = MARKER.sub("", entry["body"] or "")
        else:
            body = api("releases/generate-notes", "POST", {
                "tag_name": tag, "target_commitish": commit})["body"]
        digest, xml = hashes(root, tag)
        marker = f"<!-- typeee {commit} {info['build']} {digest} {xml} -->"
        payload = dict(tag_name=tag, name=info["name"], target_commitish=commit, draft=True,
                       prerelease=beta, body=body.rstrip() + "\n\n" + marker)
        entry = (api(f"releases/{draft_id}", "PATCH", payload) if entry else
                 api("releases", "POST", payload))
        run("gh", "release", "upload", tag, *(str(root / f) for f in files(tag)), "--repo", REPO)
        entry = api("releases/" + str(entry["id"]))
    require(entry["tag_name"] == tag and entry["target_commitish"] == commit, "Unexpected release target")
    expected = {k: "sha256:" + v for k, v in zip(files(tag), hashes(root, tag))}
    for delay in (1, 3, 6):
        actual = {a["name"]: a.get("digest") for a in entry["assets"] if a["state"] == "uploaded"}
        if actual == expected and len(entry["assets"]) == len(expected):
            break
        time.sleep(delay)
        entry = api("releases/" + str(entry["id"]))
    require(len(entry["assets"]) == len(expected) and
            {a["name"]: a.get("digest") for a in entry["assets"] if a["state"] == "uploaded"} == expected,
            "Uploaded bytes differ")
    require(entry["target_commitish"] == commit and entry["tag_name"] == tag, "Release changed")
    if entry["draft"]:
        entry = api("releases/" + str(entry["id"]), "PATCH", {
            "draft": False, "prerelease": beta, "make_latest": "false" if beta else "true"})
    require(not entry["draft"] and entry["prerelease"] == beta, "Release was not published correctly")
    target = api(f"git/ref/tags/{tag}")["object"]
    require(target["type"] == "commit" and target["sha"] == commit, "Published tag points to another commit")
    print(entry["html_url"])


def update_feed(lane, build, xml):
    current = feed_state().get(lane)
    if current and current[2] == xml:
        return
    require(not current or build > current[0], "Cannot replace the same or a newer feed build")
    change = {"branch": "gh-pages", "message": f"Publish {lane} update {build}",
              "content": base64.b64encode(xml).decode("ascii")}
    if current:
        change["sha"] = current[1]
    # The single-file API with a blob precondition preserves concurrent website edits.
    api("contents/" + FEEDS[lane], "PUT", change)


def verify_public(root, lane, tag, include_feed):
    image, feed = files(tag)
    args = ["bash", "scripts/verify-download.sh", lane, str(root / image)]
    if include_feed:
        args.append(str(root / feed))
    for delay in (0, 10, 30, 60, 90, 120):
        time.sleep(delay)
        if subprocess.run(args).returncode == 0:
            return
    raise SystemExit("Public bytes did not match. Retry this run once the CDN has refreshed.")


def main():
    require(os.environ["GITHUB_REPOSITORY"] == REPO, "Unexpected repository")
    root = Path(os.environ["RUNNER_TEMP"])
    lane, commit = os.environ["CHANNEL"], os.environ["GITHUB_SHA"]
    require(lane in FEEDS and re.fullmatch("[0-9a-f]{40}", commit), "Invalid release parameters")
    if sys.argv[1] == "plan":
        prepare(root, lane, commit)
    elif sys.argv[1] == "publish":
        info = json.loads((root / "plan.json").read_bytes())
        publish_release(root, lane, commit, info)
        verify_public(root, lane, info["tag"], False)
        update_feed(lane, info["build"], (root / "appcast.xml").read_bytes())
        verify_public(root, lane, info["tag"], True)
    else:
        raise SystemExit("Expected plan or publish")


if __name__ == "__main__":
    main()
