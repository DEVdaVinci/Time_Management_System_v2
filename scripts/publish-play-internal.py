"""Publish a verified Android App Bundle through the Google Play edits API."""

import json
import os
from pathlib import Path
import re
from urllib.error import HTTPError
from urllib.request import Request, urlopen


PLAY_ORIGIN = "https://androidpublisher.googleapis.com"
API_PATH = "/androidpublisher/v3"


def required_env(name):
    value = os.environ.get(name)
    if not value:
        raise RuntimeError(f"Missing required release setting: {name}")
    return value


def api(method, url, token, body=None, media=False):
    headers = {"Authorization": f"Bearer {token}", "Accept": "application/json"}
    if body is not None:
        headers["Content-Type"] = (
            "application/octet-stream" if media else "application/json"
        )
        if not media:
            body = json.dumps(body).encode("utf-8")
    request = Request(url, data=body, headers=headers, method=method)
    try:
        with urlopen(request, timeout=180) as response:
            payload = response.read()
            return json.loads(payload) if payload else {}
    except HTTPError as error:
        # Keep tokens, request data and credentials out of build logs.
        raise RuntimeError(
            f"{method} {request.get_full_url().split('?')[0]} failed: HTTP {error.code}"
        ) from None


def require_current_main():
    if os.environ.get("GITHUB_REF") != "refs/heads/main":
        raise RuntimeError("Play upload is restricted to main.")
    repo = required_env("GITHUB_REPOSITORY")
    github = required_env("GITHUB_API_URL")
    current = api(
        "GET", f"{github}/repos/{repo}/git/ref/heads/main",
        required_env("GITHUB_TOKEN"),
    )
    if current["object"]["sha"] != required_env("GITHUB_SHA"):
        raise RuntimeError("Main has moved; refusing to publish an older revision.")


def main():
    if os.environ.get("ENABLE_PLAY_INTERNAL") != "true":
        raise RuntimeError("Internal Play release is disabled.")

    package = required_env("PLAY_PACKAGE_NAME")
    if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+", package):
        raise RuntimeError("Invalid package name.")
    version_code = int(required_env("ANDROID_VERSION_CODE"))
    token = required_env("PLAY_ACCESS_TOKEN")
    artifacts = Path("release-artifacts")
    metadata = dict(
        line.split("=", 1)
        for line in (artifacts / "build-info.txt").read_text().splitlines()
        if "=" in line
    )
    if (
        metadata.get("revision") != required_env("GITHUB_SHA")
        or metadata.get("channel") != "android-signed-release"
        or metadata.get("package_name") != package
        or metadata.get("version_code") != str(version_code)
    ):
        raise RuntimeError("Signed artifact does not match the requested release.")

    require_current_main()
    base = f"{PLAY_ORIGIN}{API_PATH}/applications/{package}/edits"
    edit = api("POST", base, token, {})
    edit_id = edit["id"]
    edit_url = f"{base}/{edit_id}"

    track_data = api("GET", f"{edit_url}/tracks", token)
    bundle_data = api("GET", f"{edit_url}/bundles", token)
    existing_versions = [
        int(code)
        for track in track_data.get("tracks", [])
        for release in track.get("releases", [])
        for code in release.get("versionCodes", [])
    ] + [int(bundle["versionCode"]) for bundle in bundle_data.get("bundles", [])]
    if existing_versions and version_code <= max(existing_versions):
        raise RuntimeError("Version code must exceed versions already on Play.")

    upload_url = (
        f"{PLAY_ORIGIN}/upload{API_PATH}/applications/{package}"
        f"/edits/{edit_id}/bundles?uploadType=media"
    )
    uploaded = api(
        "POST", upload_url, token, (artifacts / "tms.aab").read_bytes(), media=True
    )
    if int(uploaded["versionCode"]) != version_code:
        raise RuntimeError("Uploaded App Bundle has an unexpected version code.")

    api(
        "PUT", f"{edit_url}/tracks/internal", token,
        {"track": "internal", "releases": [
            {
                "name": f"TMS {version_code}",
                "versionCodes": [str(version_code)],
                "status": "completed",
            },
        ]},
    )
    # Recheck immediately before the only call that commits the edit.
    require_current_main()
    api("POST", f"{edit_url}:commit", token, {})
    print(f"Published version {version_code} to the internal Play track.")


if __name__ == "__main__":
    main()
