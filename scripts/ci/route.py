"""Check the direction of a PR and prove that a push is the result of a merge."""
import json
import os
from pathlib import Path
import subprocess
import time


def channel(pr):
    base, head = pr["base"], pr["head"]
    if base["ref"] == "dev" and head["ref"] not in {"main", "dev"}:
        return "test"
    if (base["ref"] == "main" and head["ref"] == "dev"
            and head.get("repo") and head["repo"]["full_name"] == base["repo"]["full_name"]):
        return "stable"
    return ""


def merged_channel(prs, repo, branch, sha):
    for pr in prs:
        if (pr.get("merged_at") and pr.get("merge_commit_sha") == sha
                and pr["base"]["repo"]["full_name"] == repo and pr["base"]["ref"] == branch):
            return channel(pr)
    return ""


def route(event, repo):
    if "pull_request" in event:
        if not channel(event["pull_request"]):
            raise SystemExit("Merge feature branches into dev. Only this repository's dev can promote to main.")
        return ""  # Never sign a pull request head.
    if event["created"] or event["forced"] or event["deleted"]:
        return ""
    sha, branch = event["after"], event["ref"].removeprefix("refs/heads/")
    if sha != os.environ["GITHUB_SHA"] or branch not in {"dev", "main"}:
        return ""
    for pause in (0, 3, 10):
        time.sleep(pause)
        data = subprocess.check_output(["gh", "api", f"repos/{repo}/commits/{sha}/pulls?per_page=100"])
        result = merged_channel(json.loads(data), repo, branch, sha)
        if result:
            return result
    # Default-branch association can hide the PR that originally merged into dev.
    recent = subprocess.check_output(["gh", "api", f"repos/{repo}/pulls?state=closed&base={branch}"
                                      "&sort=updated&direction=desc&per_page=100"])
    return merged_channel(json.loads(recent), repo, branch, sha)


if __name__ == "__main__":
    channel_name = route(json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()),
                         os.environ["GITHUB_REPOSITORY"])
    print("Merged release channel:", channel_name or "none")
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"channel={channel_name}", file=output)
