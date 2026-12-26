#!/usr/bin/env python3
"""Tiny build tool for the static ePhone docs.

Usage:
  python3 scripts/docs-tool.py index
  python3 scripts/docs-tool.py check
"""

from __future__ import annotations

import hashlib
import json
import re
import sys
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"
SHA_FILE = DOCS / "download" / "SHA256.txt"
BASE_URL = "https://ephone-ios.github.io/ePhone/"

# Page names in docs order. "index" is the root page; every other page lives
# at docs/<name>/index.html and is served at /ePhone/<name>/.
PAGES = [
    "index",
    "getting-started",
    "installation",
    "download",
    "linux",
    "quantumos",
    "brands",
    "data",
    "troubleshooting",
    "faq",
    "core",
    "engine",
    "images",
    "build",
    "credits",
]

# Elements whose text is not part of the readable page.
SKIP_TEXT = {"script", "style", "nav", "aside", "footer", "button", "svg"}
BLOCK_TAGS = {"p", "li", "td", "th", "pre", "div", "section", "h1", "h2", "h3", "br"}


def page_path(name: str) -> Path:
    if name == "index":
        return DOCS / "index.html"
    return DOCS / name / "index.html"


def page_route(name: str) -> str:
    if name == "index":
        return "/ePhone/"
    return f"/ePhone/{name}/"


def page_canonical(name: str) -> str:
    if name == "index":
        return BASE_URL
    return f"{BASE_URL}{name}/"


class PageParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.in_main = False
        self.current_route = ""
        self.skip_depth = 0
        self.page_title = ""
        self.h1 = ""
        self.h1_parts: list[str] = []
        self.in_h1 = False
        self.capture_section = False
        self.section_parts: list[str] = []
        self.section = ""
        self.section_id = ""
        self.buffer: list[str] = []
        self.entries: list[dict[str, str]] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        attributes = dict(attrs)
        if tag == "main":
            self.in_main = True
        if not self.in_main:
            if tag == "title":
                self.capture_section = True
                self.section_parts = []
            return
        if tag in SKIP_TEXT:
            self.skip_depth += 1
        if tag == "h1":
            self.in_h1 = True
            self.h1_parts = []
        if tag == "h2":
            self.flush()
            self.section = ""
            self.section_parts = []
            self.section_id = attributes.get("id") or ""
            self.capture_section = True
        if tag in BLOCK_TAGS and self.buffer:
            self.buffer.append(" ")

    def handle_endtag(self, tag: str) -> None:
        if tag == "main":
            self.flush()
            self.in_main = False
        if not self.in_main and tag == "title" and self.capture_section:
            self.capture_section = False
            self.page_title = "".join(self.section_parts).strip()
            return
        if not self.in_main:
            return
        if tag in SKIP_TEXT and self.skip_depth > 0:
            self.skip_depth -= 1
        if tag == "h1" and self.in_h1:
            self.in_h1 = False
            self.h1 = " ".join("".join(self.h1_parts).split())
        if tag == "h2" and self.capture_section:
            self.capture_section = False
            self.section = " ".join("".join(self.section_parts).split())
        if tag in BLOCK_TAGS and self.buffer:
            self.buffer.append(" ")

    def handle_data(self, data: str) -> None:
        if not self.in_main:
            if self.capture_section:
                self.section_parts.append(data)
            return
        if self.skip_depth > 0:
            return
        if self.in_h1:
            self.h1_parts.append(data)
            return
        if self.capture_section:
            self.section_parts.append(data)
            return
        self.buffer.append(data)

    def flush(self) -> None:
        text = " ".join("".join(self.buffer).split())
        self.buffer = []
        if len(text) < 24:
            return
        if len(text) > 240:
            text = text[:240].rsplit(" ", 1)[0] + "…"
        page = self.page_title.split(" · ")[0].strip() or "ePhone Docs"
        if page.startswith("ePhone Docs"):
            page = "Overview"
        if self.section:
            title = self.section
            url = self.current_route + ("#" + self.section_id if self.section_id else "")
        else:
            title = page
            url = self.current_route
        self.entries.append(
            {
                "title": title,
                "section": page,
                "text": text,
                "url": url,
            }
        )


class LinkParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.refs: list[tuple[str, str]] = []
        self.ids: set[str] = set()
        self.duplicate_ids: set[str] = set()
        self.meta: dict[str, str] = {}
        self.canonical = ""

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        attributes = dict(attrs)
        element_id = attributes.get("id")
        if element_id:
            if element_id in self.ids:
                self.duplicate_ids.add(element_id)
            self.ids.add(element_id)
        if tag == "meta":
            key = attributes.get("name") or attributes.get("property")
            if key and attributes.get("content") is not None:
                self.meta[key] = attributes["content"]
        if tag == "link" and attributes.get("rel") == "canonical":
            self.canonical = attributes.get("href") or ""
        for name in ("href", "src"):
            value = attributes.get(name)
            if value:
                self.refs.append((name, value))


def parse_page(path: Path, route: str) -> PageParser:
    parser = PageParser()
    parser.current_route = route
    with path.open("r", encoding="utf-8") as handle:
        parser.feed(handle.read())
    parser.close()
    parser.flush()
    return parser


def parse_links(path: Path) -> LinkParser:
    parser = LinkParser()
    with path.open("r", encoding="utf-8") as handle:
        parser.feed(handle.read())
    parser.close()
    return parser


def build_index() -> None:
    entries: list[dict[str, str]] = []
    for name in PAGES:
        path = page_path(name)
        if not path.exists():
            raise SystemExit(f"missing page: {name}")
        parser = parse_page(path, page_route(name))
        if not parser.h1:
            raise SystemExit(f"missing h1: {name}")
        entries.extend(parser.entries)

    output = DOCS / "assets" / "search-index.json"
    output.write_text(
        json.dumps(entries, ensure_ascii=False, separators=(",", ":")) + "\n",
        encoding="utf-8",
    )
    print(f"wrote {output.relative_to(ROOT)} ({len(entries)} entries)")


def resolve_local_target(value: str) -> tuple[Path | None, str]:
    """Map a local URL to a docs file, returning (path, anchor)."""
    path_part, _, anchor = value.partition("#")
    if path_part.startswith("/ePhone/"):
        relative = path_part[len("/ePhone/"):]
        if relative == "":
            return DOCS / "index.html", anchor
        candidate = DOCS / relative
        if relative.endswith("/") or candidate.is_dir():
            candidate = candidate / "index.html"
        return candidate, anchor
    return None, anchor


def check_source() -> list[str]:
    path = DOCS / "source.json"
    if not path.exists():
        return ["missing source.json"]
    try:
        source = json.loads(path.read_text(encoding="utf-8"))
    except ValueError as error:
        return [f"source.json is not valid JSON: {error}"]
    if not isinstance(source, dict):
        return ["source.json must be an object"]
    problems: list[str] = []
    for key in ("name", "identifier", "apps", "news"):
        if key not in source:
            problems.append(f"source.json is missing {key}")
    if source.get("version") != 2:
        problems.append("source.json must have version 2")
    app = None
    for item in source.get("apps") or []:
        if isinstance(item, dict) and item.get("bundleIdentifier") == "com.ephone.app":
            app = item
            break
    if app is None:
        problems.append("source.json does not list com.ephone.app")
        return problems
    for key in (
        "name",
        "developerName",
        "subtitle",
        "localizedDescription",
        "iconURL",
        "category",
        "appPermissions",
        "versions",
    ):
        if not app.get(key):
            problems.append(f"source.json app is missing {key}")
    versions = app.get("versions")
    if not isinstance(versions, list) or not versions:
        problems.append("source.json app has no versions")
    else:
        latest = versions[0]
        for key in (
            "version",
            "buildVersion",
            "date",
            "downloadURL",
            "size",
            "sha256",
            "localizedDescription",
            "minOSVersion",
        ):
            if not latest.get(key):
                problems.append(f"source.json latest version is missing {key}")
        url = str(latest.get("downloadURL") or "")
        if not url.startswith("https://github.com/ePhone-ios/ePhone/releases/download/"):
            problems.append("source.json latest downloadURL is not a GitHub Release asset")
        if not isinstance(latest.get("size"), int) or latest.get("size", 0) <= 0:
            problems.append("source.json latest size is not a byte count")
        sha = str(latest.get("sha256") or "")
        if len(sha) != 64 or any(char not in "0123456789abcdef" for char in sha):
            problems.append("source.json latest sha256 is not a SHA-256 hex digest")
    permissions = app.get("appPermissions")
    if isinstance(permissions, dict):
        entitlements = permissions.get("entitlements")
        privacy = permissions.get("privacy")
        if not isinstance(entitlements, list) or "get-task-allow" not in entitlements:
            problems.append("source.json appPermissions must list get-task-allow")
        if (
            not isinstance(privacy, dict)
            or "NSMicrophoneUsageDescription" not in privacy
            or "NSLocalNetworkUsageDescription" not in privacy
        ):
            problems.append(
                "source.json appPermissions.privacy must list the microphone and local network keys"
            )
    return problems


def check_links() -> int:
    problems: list[str] = []
    page_files = [page_path(name) for name in PAGES]
    files = page_files + [DOCS / "404.html"]
    parsed: dict[Path, LinkParser] = {}
    for path in files:
        if not path.exists():
            problems.append(f"missing page file {path.relative_to(DOCS)}")
            continue
        parsed[path] = parse_links(path)

    for name in PAGES:
        path = page_path(name)
        if path not in parsed:
            continue
        parser = parsed[path]
        if parser.duplicate_ids:
            problems.append(f"{path.parent.name or 'root'}: duplicate ids {sorted(parser.duplicate_ids)}")
        for key in ("description", "og:image", "og:url"):
            if not parser.meta.get(key):
                problems.append(f"{path.parent.name or 'root'}: missing meta {key}")
        if parser.canonical != page_canonical(name):
            problems.append(
                f"{path.parent.name or 'root'}: canonical is {parser.canonical!r}, expected {page_canonical(name)!r}"
            )
        if parser.meta.get("og:url") != page_canonical(name):
            problems.append(f"{path.parent.name or 'root'}: og:url does not match {page_canonical(name)}")

    for path, parser in parsed.items():
        label = "404.html" if path.name == "404.html" else path.parent.name or "root"
        for attr, value in parser.refs:
            if value.startswith(("http://", "https://", "mailto:", "data:", "tel:")):
                continue
            if value.startswith("#"):
                if value[1:] and value[1:] not in parser.ids:
                    problems.append(f"{label}: missing anchor {value}")
                continue
            target, anchor = resolve_local_target(value)
            if target is None:
                target_part, _, _ = value.partition("#")
                target = (path.parent / target_part).resolve()
            if not target.exists() or target.is_dir():
                problems.append(f"{label}: missing {attr} target {value}")
                continue
            if anchor:
                target_parser = parsed.get(target)
                if target_parser is None:
                    target_parser = parse_links(target)
                if anchor not in target_parser.ids:
                    problems.append(f"{label}: missing anchor {value}")

    # Old .html links must keep working through redirect pages.
    for name in PAGES:
        if name == "index":
            continue
        stub = DOCS / f"{name}.html"
        if not stub.exists():
            problems.append(f"missing redirect page {name}.html")
            continue
        text = stub.read_text(encoding="utf-8")
        if f'url=/ePhone/{name}/' not in text or f'href="{BASE_URL}{name}/"' not in text:
            problems.append(f"redirect page {name}.html does not point to /ePhone/{name}/")

    if not SHA_FILE.exists():
        problems.append("missing download/SHA256.txt")
    else:
        sha_text = SHA_FILE.read_text(encoding="utf-8")
        # The file lists "<sha256>  <file name>".
        digest, _, name = sha_text.strip().partition("  ")
        name = name.strip()
        ipa = DOCS / "download" / name
        if not name or not digest or not ipa.exists():
            problems.append(f"missing IPA: download/{name}")
        elif hashlib.sha256(ipa.read_bytes()).hexdigest() != digest:
            problems.append(f"download/SHA256.txt does not match {name}")
        download_page = DOCS / "download" / "index.html"
        if not download_page.exists():
            problems.append("missing download/index.html")
        elif ipa.exists():
            page_html = download_page.read_text(encoding="utf-8")
            if digest and f'id="sha-value">{digest}<' not in page_html:
                problems.append("download page SHA-256 does not match SHA256.txt")
            size_text = f"{ipa.stat().st_size:,}"
            if f"The file is {size_text} bytes" not in page_html:
                problems.append(f"download page file size does not match {name} ({size_text} bytes)")

    sitemap = (DOCS / "sitemap.xml").read_text(encoding="utf-8")
    for name in PAGES:
        expected = page_canonical(name)
        if f"<loc>{expected}</loc>" not in sitemap:
            problems.append(f"sitemap.xml is missing {expected}")
    if re.search(r"https://ephone-ios\.github\.io/ePhone/[^<]*\.html", sitemap):
        problems.append("sitemap.xml still lists a .html page")

    if not (DOCS / "assets" / "search-index.json").exists():
        problems.append("missing assets/search-index.json")

    problems.extend(check_source())

    if problems:
        print("docs check failed:")
        for problem in problems:
            print("  -", problem)
        return 1
    print(f"docs check ok: {len(files)} pages, local links, redirects, IPA and download page verified")
    return 0


def main() -> int:
    if len(sys.argv) != 2 or sys.argv[1] not in {"index", "check"}:
        print(__doc__.strip())
        return 2
    if sys.argv[1] == "index":
        build_index()
        return 0
    return check_links()


if __name__ == "__main__":
    raise SystemExit(main())
