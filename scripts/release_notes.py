#!/usr/bin/env python3
"""Write the GitHub Release notes and metadata for an ePhone IPA.

Usage:
  python3 scripts/release_notes.py --ipa dist/ePhone-adhoc.ipa \
      --out build/release-notes.md [--github-output "$GITHUB_OUTPUT"] \
      [--commit <sha>] [--run-url <url>]

The version and build number come from Payload/ePhone.app/Info.plist inside
the IPA. The build notes come from docs/download/index.html when that page has
a "What is new in build N" section for this build. Values passed with
--github-output are written as key=value lines for the workflow.
"""

from __future__ import annotations

import argparse
import hashlib
import plistlib
import re
import zipfile
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOWNLOAD_PAGE = ROOT / "docs" / "download" / "index.html"
SITE = "https://ephone-ios.github.io"
DOWNLOAD_URL = SITE + "/ePhone/download/"
INSTALL_URL = SITE + "/ePhone/installation/"
RELEASES_URL = "https://github.com/ePhone-ios/ePhone/releases"
DISCORD_URL = "https://discord.gg/W5KYmvntRf"


class NotesConverter(HTMLParser):
    """Turn the small HTML blocks on the download page into Markdown."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.parts: list[str] = []
        self.href: str | None = None
        self.link_text: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if self.href is not None:
            return
        if tag == "p":
            self.parts.append("\n\n")
        elif tag == "li":
            self.parts.append("\n- ")
        elif tag in ("strong", "b"):
            self.parts.append("**")
        elif tag == "code":
            self.parts.append("`")
        elif tag == "br":
            self.parts.append("\n")
        elif tag == "a":
            self.href = dict(attrs).get("href") or ""
            self.link_text = []

    def handle_endtag(self, tag: str) -> None:
        if self.href is not None:
            if tag != "a":
                return
            text = re.sub(r"\s+", " ", "".join(self.link_text)).strip()
            href = self.href.strip()
            if href.startswith("/ePhone/"):
                href = SITE + href
            if text and href.startswith(("http://", "https://")) and text != href:
                self.parts.append(f"[{text}]({href})")
            else:
                self.parts.append(text)
            self.href = None
            self.link_text = []
            return
        if tag in ("strong", "b"):
            self.parts.append("**")
        elif tag == "code":
            self.parts.append("`")
        elif tag in ("p", "ul", "ol"):
            self.parts.append("\n")

    def handle_data(self, data: str) -> None:
        if self.href is not None:
            self.link_text.append(data)
        else:
            self.parts.append(re.sub(r"\s+", " ", data))

    def text(self) -> str:
        lines: list[str] = []
        for raw in "".join(self.parts).split("\n"):
            line = re.sub(r" {2,}", " ", raw.strip())
            if not line:
                if lines and lines[-1] != "":
                    lines.append("")
                continue
            lines.append(line)
        return "\n".join(lines).strip()


def read_ipa(path: Path) -> tuple[str, str]:
    with zipfile.ZipFile(path) as archive:
        info = plistlib.loads(archive.read("Payload/ePhone.app/Info.plist"))
    version = str(info.get("CFBundleShortVersionString") or "").strip()
    build = str(info.get("CFBundleVersion") or "").strip()
    if not version or not build:
        raise SystemExit("Info.plist has no version or build number")
    return version, build


def build_notes(build: str) -> str:
    if not DOWNLOAD_PAGE.exists():
        return ""
    page = DOWNLOAD_PAGE.read_text(encoding="utf-8")
    heading = f'<h2 id="new">What is new in build {build}</h2>'
    start = page.find(heading)
    if start < 0:
        return ""
    tail = page[start + len(heading):]
    match = re.search(r'<h2\b|<div class="pager">', tail)
    fragment = tail[: match.start()] if match else tail
    converter = NotesConverter()
    converter.feed(fragment)
    converter.close()
    return converter.text()


def release_body(
    version: str,
    build: str,
    asset: str,
    size: int,
    digest: str,
    notes: str,
    commit: str,
    run_url: str,
) -> str:
    lines = [
        f"Ad-hoc signed IPA for iPhone and iPad. ePhone {version}, build {build}.",
        "",
        f"- **File:** `{asset}` ({size:,} bytes)",
        f"- **SHA-256:** `{digest}`",
        "- **Needs:** iOS 15.0 or later",
        "",
        "This file does not install by itself. Sign it with your own certificate (AltStore, SideStore, Sideloadly, Feather or Xcode) or install it with TrollStore on a supported iOS version. Steps: "
        + INSTALL_URL,
        "",
    ]
    if notes:
        lines += [f"## What is new in build {build}", "", notes, ""]
    else:
        lines += [
            "## What is new",
            "",
            f"Build notes are on the download page: {DOWNLOAD_URL}#new",
            "",
        ]
    lines += [
        f"Download page, checksum and help: {DOWNLOAD_URL}",
        f"All builds: {RELEASES_URL}",
        f"Discord server: {DISCORD_URL}",
        "",
    ]
    footer = "Built automatically by GitHub Actions"
    if commit:
        footer += (
            f" from commit [`{commit[:7]}`]"
            f"(https://github.com/ePhone-ios/ePhone/commit/{commit})"
        )
    if run_url:
        footer += f" ([run]({run_url}))"
    lines += [footer + ".", ""]
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ipa", required=True, help="built IPA file")
    parser.add_argument("--out", required=True, help="Markdown file to write")
    parser.add_argument("--github-output", help="append key=value lines here")
    parser.add_argument("--commit", default="", help="commit SHA for the footer")
    parser.add_argument("--run-url", default="", help="Actions run URL for the footer")
    args = parser.parse_args()

    ipa = Path(args.ipa)
    version, build = read_ipa(ipa)
    digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
    size = ipa.stat().st_size
    asset = f"ePhone-{version}-adhoc.ipa"
    tag = f"v{version}-build.{build}"
    title = f"ePhone {version} (build {build})"
    notes = build_notes(build)
    body = release_body(
        version, build, asset, size, digest, notes, args.commit, args.run_url
    )

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(body.encode("utf-8"))

    outputs = {
        "version": version,
        "build": build,
        "tag": tag,
        "title": title,
        "asset": asset,
        "sha256": digest,
        "bytes": str(size),
    }
    if args.github_output:
        with open(args.github_output, "a", encoding="utf-8") as handle:
            for key, value in outputs.items():
                handle.write(f"{key}={value}\n")
    print(f"{tag}: {asset} ({size:,} bytes, sha256 {digest})")
    print("notes: " + ("from docs/download/index.html" if notes else "link to the download page"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
