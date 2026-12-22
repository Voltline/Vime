#!/usr/bin/env python3
"""Build the Vime website into a static folder for GitHub Pages.

The home page text comes from site/content/<language>.json. The privacy
policy is read from Docs/Guides at --privacy-ref (the released app), the
changelog from published GitHub Releases, and the version status from the
public App Store lookup, App Store Connect (when the ASC_* keys are set),
Scripts/release_version.py and the Android repository's releases. Only versions, states and dates are published.
"""

import argparse
import hashlib
import html
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

SITE = Path(__file__).resolve().parent
ROOT = SITE.parent
REPOSITORY = "Voltline/Vime"
# The Android client, built from the same engine in its own repository.
ANDROID_REPOSITORY = "Voltline/Vime-Android"
ENGINE_REPOSITORY = "Voltline/Vime-Engine"
# The public TestFlight beta anyone can join.
TESTFLIGHT_URL = "https://testflight.apple.com/join/uqGa97xg"
BUNDLE_ID = "com.Voltline.Vime"

# URL segment, html lang, release notes section, privacy file, time zone, date-time format.
LANGUAGES = {
    "zh-hans": ("zh-Hans", "zh-Hans", "Privacy.md", "Asia/Shanghai", "{date}（{weekday}）{time}"),
    "zh-hant": ("zh-Hant", "zh-Hant", "Privacy.zh-Hant.md", "Asia/Taipei", "{date}（{weekday}）{time}"),
    "ja": ("ja", "ja", "Privacy.ja.md", "Asia/Tokyo", "{date}（{weekday}）{time}"),
    "en": ("en", "en-US", "Privacy.en.md", "UTC", "{weekday} {date} {time} UTC"),
    "ko": ("ko", "ko", "Privacy.ko.md", "Asia/Seoul", "{date} ({weekday}) {time}"),
}
# The App Store storefront each language links to.
STOREFRONTS = {"zh-hans": "cn", "zh-hant": "tw", "ja": "jp", "en": "us", "ko": "kr"}
PAGES = {"home": "", "android": "android/", "engine": "engine/", "privacy": "privacy/", "changelog": "changelog/",
         "android_privacy": "android/privacy/"}
# The Android policy is its app's own: the JSON its released build shows.
ANDROID_POLICY = "https://raw.githubusercontent.com/{repository}/main/app/src/main/assets/privacy/PrivacyPolicy{suffix}.json"
# TestFlight cuts and the App Store submission, in Beijing time (weekdays, hour).
SCHEDULE = {"next_cut": ((2, 3, 4), 3)}
BEIJING = ZoneInfo("Asia/Shanghai")
# App Store versions shown as "in review": submitted and not yet on sale.
REVIEW_STATES = {"WAITING_FOR_REVIEW", "READY_FOR_REVIEW", "IN_REVIEW", "PENDING_APPLE_RELEASE",
                 "PENDING_DEVELOPER_RELEASE", "ACCEPTED", "PROCESSING_FOR_APP_STORE",
                 "PROCESSING_FOR_DISTRIBUTION", "WAITING_FOR_EXPORT_COMPLIANCE"}


def warn(message):
    print(f"::warning::{message}")


# Markdown: the subset used by the privacy policies and release notes.

def slug(text):
    """GitHub's heading anchors: lowercase, punctuation dropped, spaces to hyphens."""
    return re.sub(r"[^\w\- ]", "", text.strip().lower()).replace(" ", "-")


def inline(text):
    links = []

    def keep(markup):
        links.append(markup)
        return f"\0{len(links) - 1}\0"

    def link(match):
        label, href = match.group(1), match.group(2)
        external = href.startswith("http")
        attributes = ' rel="noopener"' if external else ""
        return keep(f'<a href="{html.escape(href)}"{attributes}>{inline(label)}</a>')

    text = re.sub(r"`([^`]+)`", lambda match: keep(f"<code>{html.escape(match.group(1))}</code>"), text)
    text = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", link, text)
    def autolink(match):
        url = match.group(0).rstrip(".,;:!?")
        return keep(f'<a href="{html.escape(url)}" rel="noopener">{html.escape(url)}</a>') + match.group(0)[len(url):]

    text = re.sub(r"https?://[^\s<>)）。、，]+", autolink, text)
    text = html.escape(text, quote=False)
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
    return re.sub(r"\0(\d+)\0", lambda match: links[int(match.group(1))], text)


def markdown(text, shift=0):
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    lines = text.splitlines()
    out, paragraph, index = [], [], 0

    def flush():
        if paragraph:
            out.append(f"<p>{inline(' '.join(paragraph))}</p>")
            paragraph.clear()

    while index < len(lines):
        line = lines[index].rstrip()
        heading = re.match(r"^(#{1,6})\s+(.*)$", line)
        if not line.strip():
            flush()
        elif heading:
            flush()
            level = min(len(heading.group(1)) + shift, 6)
            title = heading.group(2).strip()
            out.append(f'<h{level} id="{html.escape(slug(title))}">{inline(title)}</h{level}>')
        elif re.match(r"^(-{3,}|\*{3,})$", line.strip()):
            flush()
            out.append("<hr>")
        elif re.match(r"^\s*([-*]|\d+\.)\s+", line):
            flush()
            ordered = bool(re.match(r"^\s*\d+\.", line))
            items = []
            while index < len(lines) and lines[index].strip():
                item = re.match(r"^\s*(?:[-*]|\d+\.)\s+(.*)$", lines[index])
                if item:
                    items.append(item.group(1))
                elif items:
                    items[-1] += " " + lines[index].strip()
                index += 1
            tag = "ol" if ordered else "ul"
            out.append(f"<{tag}>" + "".join(f"<li>{inline(item)}</li>" for item in items) + f"</{tag}>")
            continue
        elif line.lstrip().startswith("|"):
            flush()
            rows = []
            while index < len(lines) and lines[index].lstrip().startswith("|"):
                rows.append([cell.strip() for cell in lines[index].strip().strip("|").split("|")])
                index += 1
            header, body = rows[0], [row for row in rows[1:] if not all(re.match(r"^:?-+:?$", cell) for cell in row)]
            out.append('<div class="table"><table><thead><tr>'
                       + "".join(f"<th>{inline(cell)}</th>" for cell in header) + "</tr></thead><tbody>"
                       + "".join("<tr>" + "".join(f"<td>{inline(cell)}</td>" for cell in row) + "</tr>"
                                 for row in body)
                       + "</tbody></table></div>")
            continue
        else:
            paragraph.append(line.strip())
        index += 1
    flush()
    return "\n".join(out)


# Data sources.

def fetch_json(url, headers=None, attempts=3):
    request = urllib.request.Request(url, headers={"User-Agent": "vime-site", **(headers or {})})
    for attempt in range(attempts):
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return json.load(response)
        except OSError:
            if attempt == attempts - 1:
                raise
            time.sleep(2 * (attempt + 1))


def releases(repository=REPOSITORY):
    """Published releases, newest first. Drafts are skipped."""
    headers = {"Accept": "application/vnd.github+json"}
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    items = fetch_json(f"https://api.github.com/repos/{repository}/releases?per_page=100", headers)
    published = [item for item in items if not item.get("draft") and item.get("published_at")]
    return sorted(published, key=lambda item: item["published_at"], reverse=True)


def android_release():
    """The Android builds with an APK: {"stable": ..., "beta": ...}, each the
    newest of its kind, the beta only when it is newer than the stable one;
    None without either. A failure only warns: the page then offers the source alone."""
    try:
        items = releases(ANDROID_REPOSITORY)
    except OSError as error:
        warn(f"Could not read the Android releases: {error}")
        return None
    found = {}
    for item in items:
        apks = [asset for asset in item.get("assets", []) if asset["name"].lower().endswith(".apk")]
        if not apks:
            continue
        kind = "beta" if item.get("prerelease") else "stable"
        found.setdefault(kind, {"version": item.get("name") or item["tag_name"], "date": item["published_at"],
                                "prerelease": kind == "beta", "url": item["html_url"],
                                "apk": apks[0]["browser_download_url"], "size": apks[0].get("size", 0)})
        if kind == "stable":
            break
    return found or None


def android_newest(android):
    """The newest Android build offered: the beta when it is newer, else the stable one."""
    return android and (android.get("beta") or android.get("stable"))


def release_sections(body):
    """The localized sections above the `---` line, keyed by locale."""
    body = re.sub(r"<!--.*?-->", "", (body or "").replace("\r\n", "\n"), flags=re.S).split("\n---", 1)[0]
    sections = re.findall(r"^## (\S+)[ \t]*\n(.*?)(?=^## |\Z)", body, flags=re.M | re.S)
    return {locale: text.strip() for locale, text in sections if text.strip()}


def app_store_live():
    """The version on sale, from the public lookup. Tries a few storefronts."""
    for country in ("us", "jp", "cn", "tw", "kr"):
        query = urllib.parse.urlencode({"bundleId": BUNDLE_ID, "country": country})
        results = fetch_json(f"https://itunes.apple.com/lookup?{query}").get("results", [])
        if results:
            app = results[0]
            return {"id": app["trackId"], "version": app.get("version"), "date": app.get("currentVersionReleaseDate"),
                    "url": f"https://apps.apple.com/{{country}}/app/id{app['trackId']}"}
    return None


def app_store_connect():
    """The version in review and the latest TestFlight build, or None without keys or access."""
    names = ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_PRIVATE_KEY")
    if not all(os.environ.get(name) for name in names):
        print("App Store Connect keys are not set; showing public data only.")
        return None

    def attempt(what, function):
        try:
            return function()
        except (Exception, SystemExit) as error:  # Client.get exits on HTTP errors.
            warn(f"Could not read {what} from App Store Connect: {str(error).replace('::error::', '')}")
            return None

    spec = importlib.util.spec_from_file_location("app_store", ROOT / ".github/scripts/app_store.py")
    asc = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(asc)
    client = attempt("a token", lambda: asc.Client(asc.token(*(os.environ[name] for name in names))))
    apps = client and attempt("the app", lambda: client.get("apps", **{"filter[bundleId]": BUNDLE_ID}))
    if not apps:
        return None
    app_id = apps[0]["id"]

    def review():
        versions = client.get(f"apps/{app_id}/appStoreVersions", **{"filter[platform]": "IOS", "limit": 20})
        versions.sort(key=lambda version: version["attributes"].get("createdDate") or "", reverse=True)
        for version in versions:
            attributes = version["attributes"]
            state = attributes.get("appStoreState") or attributes.get("appVersionState")
            if state in REVIEW_STATES:
                return {"version": attributes["versionString"], "state": state, "date": submitted()}
        return {}

    def submitted():
        submissions = attempt("review submissions", lambda: client.get(
            "reviewSubmissions", **{"filter[app]": app_id, "filter[platform]": "IOS", "limit": 20}))
        dates = [item["attributes"].get("submittedDate") for item in submissions or []]
        return max(filter(None, dates), default=None)

    def testflight():
        builds = client.get("builds", **{"filter[app]": app_id, "filter[preReleaseVersion.platform]": "IOS",
                                         "filter[processingState]": "VALID", "filter[expired]": "false",
                                         "sort": "-uploadedDate", "limit": 1})
        if not builds:
            return {}
        build = builds[0]
        version = client.get(f"builds/{build['id']}/preReleaseVersion")
        return {"version": version["attributes"]["version"], "build": build["attributes"]["version"],
                "date": build["attributes"].get("uploadedDate")}

    return {"review": attempt("the version in review", review),
            "testflight": attempt("TestFlight builds", testflight)}


def next_version():
    try:
        return subprocess.run([sys.executable, "Scripts/release_version.py", "current"], cwd=ROOT,
                              check=True, capture_output=True, text=True).stdout.strip()
    except subprocess.CalledProcessError as error:
        warn(f"Could not read the version on dev: {error.stderr.strip()}")
        return None


def privacy_policy(ref, name):
    return subprocess.run(["git", "show", f"{ref}:Docs/Guides/{name}"], cwd=ROOT,
                          check=True, capture_output=True, text=True).stdout


def android_privacy_policies(titles):
    """The Android app's policy as Markdown, keyed by site language, rendered
    like the iOS one; None until every language is on Vime-Android's main."""
    sys.path.insert(0, str(ROOT / "Scripts"))
    from validate_app_resources import POLICY_LANGUAGES, render_policy
    policies = {}
    for code, (language, *_) in LANGUAGES.items():
        url = ANDROID_POLICY.format(repository=ANDROID_REPOSITORY, suffix=POLICY_LANGUAGES[language][0])
        try:
            policy = fetch_json(url, attempts=1)
        except (OSError, ValueError) as error:
            warn(f"No Android privacy policy yet ({url}: {error})")
            return None
        text = render_policy(policy, language)
        text = f"# {titles[code]}\n" + text.split("\n", 1)[1]
        policies[code] = text.replace("(https://github.com/Voltline/Vime/issues)",
                                      f"(https://github.com/{ANDROID_REPOSITORY}/issues)")
    return policies


# Home page screenshots, captured from the app on an iPhone simulator and
# scaled to SHOT_SIZE. A shot of the app's own screens has one file per
# language, <name>.<language>.jpg; a keyboard shot is one <name>.jpg for all.

SHOTS = SITE / "static" / "shots"
SHOT_SIZE = (600, 1304)

# The logo, drawn inline so the home page can animate its stroke.
LOGO_TILE = ("M64.2 0c12.5 0 18.8 0 23.6 2.4a22.4 22.4 0 0 1 9.8 9.8c2.4 4.8 2.4 11 2.4 23.6v28.4c0 12.5 0 18.8-2.4"
             " 23.6a22.4 22.4 0 0 1-9.8 9.8c-4.8 2.4-11 2.4-23.6 2.4H35.8c-12.5 0-18.8 0-23.6-2.4a22.4 22.4 0 0 1-9.8"
             "-9.8C0 83 0 76.7 0 64.2V35.8c0-12.5 0-18.8 2.4-23.6a22.4 22.4 0 0 1 9.8-9.8C17 0 23.3 0 35.8 0Z")

# What the phone in the language section shows for each language, in the
# order of story.langs: text being typed, candidates and the key rows.
QWERTY = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
LANGUAGE_DEMOS = [
    ("きょうはいいてんき", ["今日はいい天気", "今日は良い天気"], ["あかさ", "たなは", "まやら", "゛わ、"], "空白"),
    ("jintian tianqi", ["今天天气", "今天", "金田"], QWERTY, "中文"),
    ("한국ㅇ", ["한국어", "한국인", "한국"], ["ㅂㅈㄷㄱㅅㅛㅕㅑㅐㅔ", "ㅁㄴㅇㄹㅎㅗㅓㅏㅣ", "ㅋㅌㅊㅍㅠㅜㅡ"], "한국어"),
    ("hello", ["hello", "help", "hell"], QWERTY, "English"),
]

# Built-in skins as KeyboardTheme draws them: board, keys, accent, text.
SKINS = [
    ("#d4d9e1", "#ffffff", "#2474f5", "#15181d"),
    ("#fae6ed", "#ffffff", "#b82e61", "#3d2228"),
    ("#ddf0fc", "#ffffff", "#0f6bbd", "#10283d"),
    ("#1a1a1a", "#3a3a3c", "#8cadff", "#f1f3f7"),
    ("linear-gradient(135deg, #ffb37a, #e86fa5 55%, #7a6cf0)", "rgba(255,255,255,.55)", "#ffffff", "#ffffff"),
]


# Figures on the engine page, from the VimeML model cards and the engine's
# Docs/Research/Studies/M4Device.md. Labels are in site/content.
# Inputs, baseline and model accuracy in percent.
ENGINE_QUALITY = [(600, 74.83, 88.00), (600, 72.50, 89.50), (564, None, 86.7), (2244, None, 52.6), (564, None, 28.9)]
# iPhone 13 Pro and iPhone 16 Pro Max.
ENGINE_LATENCY = [("4.1 ms", "2.7 ms"), ("91 ms", "57 ms"), ("35.9 ms", "21.7 ms"),
                  ("—", "34.1 ms"), ("—", "26.7 ms"), ("—", "55.7 ms")]
# The opening of the engine page follows one input. Each list is what the engine
# (Vime-Engine 3366128, with the models of iOS 1.6) shows first for these keys,
# run headless on a Mac: the dictionary alone, after each context, and with no
# context once the last word had been picked one time. The bar lengths are only
# illustrative. "at" is where the finger lands on the drawn keys.
ENGINE_DEMOS = {
    "fayan": {
        "lang": "zh-Hans", "typing": ("fa", "y"), "typed": "fayan", "rows": ("tyui", "ghj"), "stagger": 0.5, "at": (284, 100),
        "dictionary": ("发言", "发炎", "法眼"),
        "contexts": (("伤口有点", ("发炎", "发言", "法院")), ("他在会上", ("发言", "发炎", "发扬"))),
        "learned": ("发炎", "发言", "法院"),
    },
    "dianyuan": {
        "lang": "zh-Hant", "typing": ("ㄉ", "ㄧ"), "typed": "ㄉㄧㄢˋㄩㄢˊ", "rows": ("ㄗㄧㄛㄟ", "ㄘㄨㄜㄠ"), "stagger": 0, "at": (208, 80),
        "dictionary": ("電源", "店員", "點源"),
        "contexts": (("便利商店的", ("店員", "電源", "點源")), ("請幫我關掉", ("電源", "店員", "點源"))),
        "learned": ("店員", "電源", "點源"),
    },
    "kouen": {
        "lang": "ja", "typing": ("k", "o"), "typed": "こうえん", "rows": ("uiop", "jklー"), "stagger": 0, "at": (428, 100),
        "dictionary": ("公園", "公演", "講演"),
        "contexts": (("大学で教授の", ("講演", "公園", "公演")), ("劇団の", ("公演", "公園", "講演"))),
        "learned": ("講演", "公園", "公演"),
    },
}
ENGINE_BARS = ((38, 26, 12), (88, 22, 8), (56, 34, 12))
# The five layers of the architecture drawing: what is embossed on each and its columns.
ENGINE_LAYERS = (([""] * 28, 7), ([""] * 4, 1), (["中", "あ", "한", "A"], 2), ([""] * 9, 1), ([""] * 36, 6))
ENGINE_SAMPLE = """import VimeCore

guard let session = ChineseInputSession.bundled() else { return }

func apply(_ edits: [KeyboardEdit]) {
    host.apply(edits, preedit: session.markedText)
    if !edits.isEmpty { session.didApplyEdits(edits) }
}

session.onCandidatesChange = { showStrip(session.stripPresentations) }
apply(session.type("nihao"))

// When the user taps a candidate:
if let token = tapped.selectionToken { apply(session.chooseCandidate(token)) }
"""


# Rendering.

class Site:
    def __init__(self, base_url, out, data):
        self.base_url = base_url.rstrip("/") + "/"
        self.base = urllib.parse.urlparse(self.base_url).path
        self.out = out
        self.data = data
        self.content = {code: json.loads((SITE / "content" / f"{LANGUAGES[code][0]}.json").read_text())
                        for code in LANGUAGES}

    def url(self, path=""):
        return self.base + path

    def asset(self, name):
        """A static file's address with its content's hash, so a page never runs with a cached older file."""
        digest = hashlib.sha256((SITE / "static" / name).read_bytes()).hexdigest()[:10]
        return f"{self.url(name)}?v={digest}"

    def write(self, path, text):
        target = self.out / path / "index.html" if not path.endswith(".html") else self.out / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def date(self, value, code, with_time=False):
        """An ISO date from an API, or a datetime, in the language's time zone."""
        if not value:
            return ""
        moment = value if isinstance(value, datetime) else datetime.fromisoformat(value.replace("Z", "+00:00"))
        local = moment.astimezone(ZoneInfo(LANGUAGES[code][3]))
        if not with_time:
            return local.strftime("%Y-%m-%d")
        weekday = self.content[code]["status"]["weekdays"][local.weekday()]
        return LANGUAGES[code][4].format(date=local.strftime("%Y-%m-%d"), weekday=weekday,
                                         time=local.strftime("%H:%M"))

    def page(self, code, key, title, description, main):
        text = self.content[code]
        lang = LANGUAGES[code][0]
        path = PAGES[key]
        alternates = "\n".join(
            f'<link rel="alternate" hreflang="{LANGUAGES[other][0]}" href="{self.base_url}{other}/{path}">'
            for other in LANGUAGES) + f'\n<link rel="alternate" hreflang="x-default" href="{self.base_url}{path}">'
        page_current, language_current = ' aria-current="page"', ' aria-current="true"'
        nav = "".join(
            f'<a href="{self.url(f"{code}/{PAGES[item]}")}"{page_current if key in (item, f"{item}_privacy") else ""}>'
            f'{html.escape(text["nav"][item])}</a>' for item in ("android", "engine", "privacy", "changelog"))
        languages = "".join(
            f'<li><a href="{self.url(f"{other}/{path}")}" hreflang="{LANGUAGES[other][0]}" lang="{LANGUAGES[other][0]}"'
            f' data-lang="{other}"{language_current if other == code else ""}>'
            f'{html.escape(self.content[other]["name"])}</a></li>' for other in LANGUAGES)
        footer = text["footer"]
        # Safari on iPhone and iPad shows a banner that opens or installs the app.
        banner = f'\n<meta name="apple-itunes-app" content="app-id={self.data["live"]["id"]}">' if self.data["live"] else ""
        return f"""<!doctype html>
<html lang="{lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>{html.escape(title)}</title>
<meta name="description" content="{html.escape(description)}">
<meta name="color-scheme" content="light dark">
<meta name="theme-color" content="#f7f9fc" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#0f1115" media="(prefers-color-scheme: dark)">{banner}
<meta property="og:title" content="{html.escape(title)}">
<meta property="og:description" content="{html.escape(description)}">
<meta property="og:image" content="{self.base_url}apple-touch-icon.png">
<link rel="canonical" href="{self.base_url}{code}/{path}">
{alternates}
<link rel="icon" href="{self.url('logo.svg')}" type="image/svg+xml">
<link rel="apple-touch-icon" href="{self.url('apple-touch-icon.png')}">
<link rel="stylesheet" href="{self.asset('style.css')}">
<script src="{self.asset('site.js')}" defer></script>
</head>
<body class="page-{key}">
<header class="site-header">
<div class="wrap header-row">
<a class="brand" href="{self.url(f'{code}/')}"><img src="{self.url('logo.svg')}" alt="" width="30" height="30"><span>Vime</span></a>
<nav class="site-nav" aria-label="{html.escape(text['nav']['home'])}">{nav}</nav>
<details class="language">
<summary aria-label="{html.escape(text['nav']['language'])}"><svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.6 3.8 5.6 3.8 9s-1.3 6.4-3.8 9c-2.5-2.6-3.8-5.6-3.8-9S9.5 5.6 12 3z"/></svg><span>{html.escape(text['name'])}</span></summary>
<ul>{languages}</ul>
</details>
</div>
</header>
<main>
{main}
</main>
<footer class="site-footer">
<div class="wrap footer-row">
<div class="footer-brand"><img src="{self.url('logo.svg')}" alt="" width="22" height="22"><span>Vime</span></div>
<nav aria-label="Footer">
<a href="{self.url(f'{code}/')}">{html.escape(text['nav']['home'])}</a>
<a href="{self.url(f'{code}/android/')}">{html.escape(text['nav']['android'])}</a>
<a href="{self.url(f'{code}/engine/')}">{html.escape(text['nav']['engine'])}</a>
<a href="{self.url(f'{code}/privacy/')}">{html.escape(text['nav']['privacy'])}</a>
<a href="{self.url(f'{code}/changelog/')}">{html.escape(text['nav']['changelog'])}</a>
<a href="https://github.com/{REPOSITORY}" rel="noopener">GitHub</a>
</nav>
<p>© Voltline · {html.escape(footer['license'])} {html.escape(footer['notrack'])}</p>
</div>
</footer>
</body>
</html>
"""

    def app_store_url(self, code):
        """The App Store page in the storefront of the page's language; the
        link without a storefront lands on the store's front page in
        mainland China."""
        return self.data["live"]["url"].format(country=STOREFRONTS[code])

    def logo(self, size, label="", animated=False):
        stroke = ('<path class="vstroke" d="M25 35 46 69 75 28"/><path class="vbar" d="M65 69h12"/>' if animated
                  else '<path d="M25 35 46 69 75 28M65 69h12"/>')
        role = f'role="img" aria-label="{html.escape(label)}"' if label else 'aria-hidden="true"'
        return (f'<svg class="logo" viewBox="0 0 100 100" width="{size}" height="{size}" {role}>'
                f'<path d="{LOGO_TILE}" fill="#2474f5"/><g fill="none" stroke="#fff" stroke-width="10.5"'
                f' stroke-linecap="round" stroke-linejoin="round">{stroke}</g></svg>')

    def home(self, code):
        home = self.content[code]["home"]
        story = home["story"]
        live = self.data["live"]
        esc = html.escape
        buttons = []
        if live:
            buttons.append(f'<a class="button primary" href="{esc(self.app_store_url(code))}" rel="noopener">'
                           f'{esc(home["appstore"])}</a>')
        buttons.append(f'<a class="button{"" if live else " primary"}" href="{self.url(f"{code}/android/")}">'
                       f'{esc(home["android"])}</a>')
        buttons.append(f'<a class="button" href="{TESTFLIGHT_URL}" rel="noopener">{esc(home["testflight"])}</a>')
        buttons.append(f'<a class="button" href="https://github.com/{REPOSITORY}" rel="noopener">'
                       f'{esc(home["source"])}</a>')
        buttons = f'<div class="buttons">{"".join(buttons)}</div>'
        platforms = self.platforms(code)

        def keyboard(typed, candidates, rows, space):
            keys = "".join('<div class="kb-row">' + "".join(f"<span>{esc(key)}</span>" for key in row) + "</div>"
                           for row in rows)
            return (f'<div class="kb-text">{esc(typed)}<i></i></div>'
                    f'<div class="kb-cands">{"".join(f"<span>{esc(c)}</span>" for c in candidates)}</div>'
                    f'<div class="kb-keys">{keys}<div class="kb-row"><span class="fn">123</span>'
                    f'<span class="space">{esc(space)}</span></div></div>')

        languages = "".join(
            f'<li><h3>{esc(item["name"])}</h3><p>{esc(item["text"])}</p></li>' for item in story["langs"])
        boards = "".join(f'<div class="kb" data-index="{index}">{keyboard(*demo)}</div>'
                         for index, demo in enumerate(LANGUAGE_DEMOS))
        demo = story["demo"]
        script = json.dumps({key: demo[key] for key in ("keys", "steps", "final")}, ensure_ascii=False)
        mark = (f'<span class="mark" title="{esc(demo["mark"])}">{self.logo(24, demo["mark"])}</span>'
                if demo["mark"] else "")
        final = "".join(f'<span>{esc(text)}{mark if index == 0 else ""}</span>'
                        for index, text in enumerate(demo["final"]))
        skins = "".join(
            f'<div class="skin" style="--board:{board};--key:{key};--accent:{accent};--ink:{ink}">'
            f'<span>{esc(name)}</span><div class="skin-keys">{"<i></i>" * 13}<i class="accent"></i></div></div>'
            for name, (board, key, accent, ink) in zip(story["skin_names"], SKINS))
        more = "".join(f'<article class="tile"><h3>{esc(item["title"])}</h3><p>{esc(item["text"])}</p></article>'
                       for item in story["more"])
        main = f"""
<div class="story">
<section class="scene scene-hero" data-scene="hero">
<div class="stick">
<div class="hero-mark">{self.logo(120, "Vime", animated=True)}</div>
<h1>Vime</h1>
<p class="tagline">{esc(story['tagline'])}</p>
{buttons}
<div class="hero-phone">{self.shot("hero", code, eager=True)}</div>
</div>
</section>
<section class="scene scene-langs" data-scene="langs" data-active="0">
<div class="stick">
<div class="langs-text">
<p class="kicker">{esc(story['langs_kicker'])}</p>
<ol class="langs">{languages}</ol>
</div>
<div class="mock" aria-hidden="true">{boards}</div>
</div>
</section>
<section class="scene scene-type" data-scene="type">
<div class="stick">
<h2>{esc(demo['title'])}</h2>
<div class="typed{' mono' if demo['mono'] else ''}" style="--len:{max(len(key) for key in demo['keys'])}" aria-hidden="true"><span class="typed-keys">{esc(demo['keys'][-1])}</span><i></i></div>
<div class="cands done" data-demo='{esc(script)}'>{final}</div>
<p class="caption">{esc(demo['caption'])}</p>
<div class="bar" aria-hidden="true"><i></i></div>
</div>
</section>
<section class="scene scene-zero" data-scene="zero">
<div class="stick">
<div class="zero" aria-hidden="true">0</div>
<h2>{esc(story['zero_unit'])}</h2>
<p>{esc(story['zero_text'])}</p>
<a class="more" href="{self.url(f'{code}/privacy/')}">{esc(home['privacy_link'])} →</a>
</div>
</section>
<section class="scene scene-skins" data-scene="skins">
<div class="stick">
<h2>{esc(story['skins_title'])}</h2>
<div class="skins-track"><div class="skins">{skins}</div></div>
<p>{esc(story['skins_text'])}</p>
</div>
</section>
<section class="wrap scene-more">
<h2>{esc(story['more_title'])}</h2>
<div class="tiles">{more}</div>
</section>
<section class="wrap scene-cta">
{self.logo(64)}
<h2>{esc(story['cta_title'])}</h2>
{platforms}
{self.chips(code)}
</section>
</div>
"""
        self.write(f"{code}/", self.page(code, "home", home["title"], home["description"], main))

    def platforms(self, code):
        """The two ways to get Vime, side by side: the App Store and the Android APK."""
        story, home = self.content[code]["home"]["story"], self.content[code]["home"]
        android_text = self.content[code]["android"]
        esc = html.escape
        ios = []
        if self.data["live"]:
            ios.append(f'<a class="button primary" href="{esc(self.app_store_url(code))}" rel="noopener">'
                       f'{esc(home["appstore"])}</a>')
        ios.append(f'<a class="button" href="{TESTFLIGHT_URL}" rel="noopener">{esc(home["testflight"])}</a>')
        newest = android_newest(self.data["android"])
        android = []
        if newest:
            label = android_text["download_beta"] if newest["prerelease"] else android_text["download"]
            android.append(f'<a class="button primary" href="{esc(newest["apk"])}" rel="noopener">{esc(label)}</a>')
        android.append(f'<a class="button" href="{self.url(f"{code}/android/")}">{esc(story["android_more"])}</a>')
        version = f' <span class="version">{esc(newest["version"])}</span>' if newest else ""
        return f"""<div class="platforms">
<div class="platform"><h3>{esc(story['ios_title'])}</h3><p>{esc(story['ios_text'])}</p><div class="buttons">{''.join(ios)}</div></div>
<div class="platform"><h3>{esc(story['android_title'])}</h3><p>{esc(story['android_text'])}{version}</p><div class="buttons">{''.join(android)}</div></div>
</div>"""

    def shot(self, name, code, eager=False):
        """A screenshot in a phone frame; the text beside it says what it shows."""
        localized = f"{name}.{LANGUAGES[code][0]}.jpg"
        file = localized if (SHOTS / localized).exists() else f"{name}.jpg"
        loading = "" if eager else ' loading="lazy"'
        return (f'<div class="phone"><img src="{self.url("shots/" + file)}" alt="" width="{SHOT_SIZE[0]}"'
                f' height="{SHOT_SIZE[1]}"{loading} decoding="async"></div>')

    def chips(self, code):
        """A short version summary under the hero buttons, linking to the status section."""
        status = self.content[code]["status"]
        chips = []
        if self.data["live"]:
            chips.append(f'{html.escape(status["appstore"])} <b>{html.escape(self.data["live"]["version"])}</b>')
        review = (self.data["asc"] or {}).get("review")
        if review:
            state = status["states"].get(review["state"], review["state"])
            chips.append(f'{html.escape(status["review"])} <b>{html.escape(review["version"])}</b>'
                         f' · {html.escape(state)}')
        testflight = (self.data["asc"] or {}).get("testflight")
        if testflight:
            chips.append(f'{html.escape(status["testflight"])} <b>{html.escape(testflight["version"])}</b>')
        if not chips and self.data["next"]:
            chips.append(f'{html.escape(status["next"])} <b>{html.escape(self.data["next"])}</b>')
        if not chips:
            return ""
        return (f'<a class="chips" href="{self.url(f"{code}/changelog/#status")}">'
                + "".join(f"<span>{chip}</span>" for chip in chips) + "</a>")

    def status(self, code):
        status = self.content[code]["status"]
        live, asc, cards = self.data["live"], self.data["asc"], []

        def card(label, value, note="", extra=""):
            cards.append(f'<div class="status-item"><div class="label">{html.escape(label)}</div>'
                         f'<div class="value">{value}</div>'
                         + (f'<div class="note">{note}</div>' if note else "") + extra + "</div>")

        if live:
            card(status["appstore"], html.escape(live["version"]),
                 html.escape(status["released"].format(date=self.date(live["date"], code))),
                 f'<a class="more" href="{html.escape(self.app_store_url(code))}" rel="noopener">{html.escape(status["appstore_link"])} →</a>')
        else:
            card(status["appstore"], f'<span class="none">{html.escape(status["appstore_none"])}</span>')
        if asc and asc.get("review") is not None:
            review = asc["review"]
            if review:
                state = status["states"].get(review["state"], review["state"].replace("_", " ").title())
                note = html.escape(status["submitted"].format(date=self.date(review["date"], code))) if review["date"] else ""
                card(status["review"], f'{html.escape(review["version"])} <span class="badge">{html.escape(state)}</span>', note)
            else:
                card(status["review"], f'<span class="none">{html.escape(status["review_none"])}</span>')
        if asc and asc.get("testflight"):
            testflight = asc["testflight"]
            card(status["testflight"],
                 f'{html.escape(testflight["version"])} <span class="build">({html.escape(status["build"])} {html.escape(testflight["build"])})</span>',
                 html.escape(status["uploaded"].format(date=self.date(testflight["date"], code))),
                 f'<a class="more" href="{TESTFLIGHT_URL}" rel="noopener">{html.escape(status["testflight_link"])} →</a>')
        if self.data["next"]:
            card(status["next"], html.escape(self.data["next"]), html.escape(status["next_note"]))
        android = self.data["android"]
        android_more = (f'<a class="more" href="{self.url(f"{code}/android/")}">'
                        f'{html.escape(status["android_link"])} →</a>')
        if android:
            shown = android.get("stable") or android["beta"]
            beta = android.get("beta") if android.get("stable") else None
            note = html.escape(status["released"].format(date=self.date(shown["date"], code)))
            if beta:
                note += f'<br>{html.escape(status["android_beta"])} {html.escape(beta["version"])}'
            card(status["android"], html.escape(shown["version"]), note, android_more)
        else:
            card(status["android"], f'<span class="none">{html.escape(status["android_none"])}</span>',
                 extra=android_more)
        upcoming = "".join(
            f"<li>{html.escape(status[key].format(date=self.date(self.data[key], code, with_time=True)))}</li>"
            for key in SCHEDULE)
        rhythm = "".join(f"<li>{inline(step)}</li>" for step in status["rhythm"])
        return f"""
<section class="section" id="status">
<h2>{html.escape(status['title'])}</h2>
<div class="status-grid">{''.join(cards)}</div>
<div class="card rhythm">
<h3>{html.escape(status['rhythm_title'])}</h3>
<ol class="steps">{rhythm}</ol>
<ul class="upcoming">{upcoming}</ul>
</div>
<p class="muted small">{html.escape(status['updated'].format(date=self.date(self.data['generated'], code, with_time=True)))}</p>
</section>"""

    def changelog(self, code):
        text = self.content[code]
        changelog = text["changelog"]
        section = LANGUAGES[code][1]
        entries = []
        for release in self.data["releases"]:
            sections = release_sections(release.get("body"))
            notes, note = sections.get(section), ""
            if not notes:
                notes = sections.get("en-US") or sections.get("zh-Hans")
                if notes and changelog["missing"]:
                    note = f'<p class="muted small">{html.escape(changelog["missing"])}</p>'
            title = release.get("name") or release["tag_name"]
            entries.append(f"""<article class="card release" id="{html.escape(release['tag_name'])}">
<header><h3>{html.escape(title)}</h3><time datetime="{html.escape(release['published_at'])}">{self.date(release['published_at'], code)}</time></header>
{note}{markdown(notes, shift=2) if notes else ''}
<p><a class="more" href="{html.escape(release['html_url'])}" rel="noopener">{html.escape(changelog['github'])} →</a></p>
</article>""")
        if not entries:
            entries.append(f'<p class="card muted">{html.escape(changelog["empty"])}</p>')
        main = f"""
<div class="wrap page">
<h1>{html.escape(changelog['title'])}</h1>
{self.status(code)}
<section class="section">
<h2>{html.escape(changelog['releases'])}</h2>
<div class="releases">{''.join(entries)}</div>
</section>
</div>
"""
        self.write(f"{code}/changelog/", self.page(code, "changelog", f"{changelog['title']} · Vime",
                                                     changelog["description"], main))

    def android(self, code):
        text = self.content[code]["android"]
        android = self.data["android"] or {}
        esc = html.escape
        buttons, versions = [], []
        # A stable build is the main download; a newer beta sits beside it.
        for kind in ("stable", "beta"):
            release = android.get(kind)
            if not release:
                continue
            size = f' · {release["size"] / 1_000_000:.0f} MB' if release["size"] else ""
            primary = kind == "stable" or "stable" not in android
            label = text["download_beta"] if release["prerelease"] else text["download"]
            buttons.append(f'<a class="button{" primary" if primary else ""}" href="{esc(release["apk"])}" rel="noopener">'
                           f'{esc(label)}{size}</a>')
            versions.append(f'{esc(text["prerelease"] if release["prerelease"] else text["latest"])} '
                            f'<b>{esc(release["version"])}</b> · '
                            f'{esc(self.content[code]["status"]["released"].format(date=self.date(release["date"], code)))}')
        buttons.append(f'<a class="button" href="https://github.com/{ANDROID_REPOSITORY}/releases" rel="noopener">'
                       f'{esc(text["releases"])}</a>')
        buttons.append(f'<a class="button" href="https://github.com/{ANDROID_REPOSITORY}" rel="noopener">'
                       f'{esc(text["source"])}</a>')
        privacy = (f'<p><a class="more" href="{self.url(f"{code}/android/privacy/")}">'
                   f'{esc(self.content[code]["home"]["privacy_link"])} →</a></p>' if self.data["android_privacy"] else "")
        latest = (f'<p class="muted">{"<br>".join(versions)}</p>' if versions
                  else f'<p class="muted">{esc(text["none"])}</p>')

        # Only while there is nothing but betas.
        badge = f' <span class="badge">{esc(text["badge"])}</span>' if "beta" in android and "stable" not in android else ""

        def items(key, tag="ul"):
            return f'<{tag}>' + "".join(f"<li>{inline(item)}</li>" for item in text[key]) + f'</{tag}>'

        main = f"""
<div class="wrap page android">
<h1>{esc(text['title'])}{badge}</h1>
<p class="lead">{esc(text['lead'])}</p>
<div class="buttons">{''.join(buttons)}</div>
{latest}
<section class="section">
<h2>{esc(text['ready_title'])}</h2>
<div class="card">{items('ready')}</div>
</section>
<section class="section">
<h2>{esc(text['missing_title'])}</h2>
<div class="card">{items('missing')}</div>
</section>
<section class="section">
<h2>{esc(text['install_title'])}</h2>
<div class="card">{items('install', 'ol')}</div>
<p class="muted small">{inline(text['install_note'])}</p>
</section>
<section class="section">
<h2>{esc(text['engine_title'])}</h2>
<div class="card"><p>{inline(text['engine'])}</p></div>
{privacy}
</section>
</div>
"""
        self.write(f"{code}/android/", self.page(code, "android", f"{text['title']} · Vime", text["description"], main))

    def engine_stage(self, story):
        """The opening scene: one input in four steps. site.js pins it and
        drives it with the scroll; without script the steps are a list and
        the scene is a comparison of the two contexts."""
        esc = html.escape
        demo = ENGINE_DEMOS[story["demo"]]
        gloss = story.get("gloss", {})
        lang = f' lang="{demo["lang"]}"'

        def word(text):
            note = f'<small>{esc(gloss[text])}</small>' if text in gloss else ""
            return f'<span{lang}>{esc(text)}</span>{note}'

        steps = "".join(f'<li><h3>{esc(step["title"])}</h3><p>{esc(step["text"])}</p>'
                        f'<p class="tech">{esc(step["tech"])}</p></li>' for step in story["steps"])
        clock = "".join(f'<button type="button"><b>{index + 1}</b> {esc(step["tab"])}</button>'
                        for index, step in enumerate(story["steps"]))
        # Keys are 128 wide on a 144 grid and 150 high on a 166 grid.
        prefix, target = demo["typing"]
        keys = ""
        for line, row in enumerate(demo["rows"]):
            for column, key in enumerate(row):
                x, y = (column + line * demo["stagger"]) * 144, line * 166
                hit = ' class="hit"' if key == target else ""
                keys += (f'<g{hit}><rect x="{x:g}" y="{y}" width="128" height="150" rx="20"/>'
                         f'<text x="{x + 64:g}" y="{y + 92}">{key}</text></g>')
        x, y = demo["at"]
        words = list(dict.fromkeys([*demo["dictionary"], *demo["contexts"][0][1], *demo["contexts"][1][1], *demo["learned"]]))
        rows = "".join(f'<li data-word="{esc(text)}">{word(text)}<i></i></li>' for text in words)
        swap = "".join(f'<button type="button"{lang} aria-pressed="{"false" if index else "true"}">{esc(context)}…</button>'
                       for index, (context, _) in enumerate(demo["contexts"]))
        compare = "".join(
            f'<li><p{lang}>{esc(context)}<u>{esc(order[0])}</u></p>'
            + (f'<p class="gloss">{esc(gloss[context])}</p>' if context in gloss else "")
            + f'<ol>{"".join(f"<li>{word(text)}</li>" for text in order)}</ol></li>' for context, order in demo["contexts"])
        data = {"typing": "".join(demo["typing"]), "typed": demo["typed"], "contexts": [context for context, _ in demo["contexts"]],
                "gloss": [gloss.get(context, "") for context, _ in demo["contexts"]], "blank": story["blank"],
                "orders": [demo["dictionary"], [order for _, order in demo["contexts"]], demo["learned"]], "bars": ENGINE_BARS}
        return f"""<div class="eng-stage" data-step="0" data-demo='{esc(json.dumps(data, ensure_ascii=False))}'>
<ol class="eng-steps">{steps}</ol>
<ul class="eng-compare">{compare}</ul>
<div class="eng-scene" hidden>
<p class="field"{lang}><span class="before"></span><u></u></p>
<p class="gloss"></p>
<div class="swap" role="group" aria-label="{esc(story['swap'])}">{swap}</div>
<svg class="keys" viewBox="0 -4 560 328" aria-hidden="true">{keys}<circle class="halo" cx="{x}" cy="{y}" r="64"/><circle class="tip" cx="{x}" cy="{y}" r="10"/></svg>
<p class="spoken" aria-live="polite"></p>
<ol class="words" aria-hidden="true">{rows}</ol>
<p class="picked">{esc(story['picked'])}</p>
<p class="note">{esc(story['note'])}</p>
</div>
<div class="clock" hidden role="group" aria-label="{esc(story['clock'])}">{clock}</div>
</div>"""

    def engine(self, code):
        """The engine page: one input followed step by step, the layers of
        the engine, then the figures and interfaces. The numbers are the same
        in every language and match site/report."""
        text = self.content[code]["engine"]
        story = text["story"]
        esc = html.escape
        github = f"https://github.com/{ENGINE_REPOSITORY}"
        docs = f"{github}/blob/dev/Docs"
        figure, table_name = text["figure_names"]

        def caption(name, number, title):
            return f'<b>{esc(name)} {number}</b> {esc(title)}'

        def table(number, title, head, rows, name):
            cells = "".join(f'<th scope="col">{esc(cell)}</th>' for cell in head)
            body = "".join("<tr>" + "".join(
                f'<th scope="row">{esc(cell)}</th>' if index == 0 else f'<td data-label="{esc(head[index])}">{esc(cell)}</td>'
                for index, cell in enumerate(row)) + "</tr>" for row in rows)
            return (f'<p class="caption">{caption(table_name, number, title)}</p>'
                    f'<table class="{name}"><thead><tr>{cells}</tr></thead><tbody>{body}</tbody></table>')

        def part(number, anchor, title, body, notes="", badge=""):
            badge = f' <span class="badge">{esc(badge)}</span>' if badge else ""
            return (f'<section class="part" id="{anchor}"><h2><span>{number}</span>{esc(title)}{badge}</h2>'
                    f'<div class="body">{body}</div><aside>{notes}</aside></section>')

        reports = {"zh-Hans": self.url("report/vime-engine-zh-Hans.pdf"), "en": self.url("report/vime-engine-en.pdf")}
        order = ["zh-Hans", "en"] if LANGUAGES[code][0].startswith("zh") else ["en", "zh-Hans"]
        keywords = "".join(f"<li>{esc(word)}</li>" for word in text["keywords"])
        stats = "".join(f"<li><b>{esc(value)}</b><span>{esc(label)}</span></li>"
                        for value, label in zip(text["stat_values"], text["stats"]))
        jump = "".join(f'<a href="#{anchor}">{esc(label)}</a>' for anchor, label in zip(
            ("how", "architecture", "models", "results", "research", "integrate", "report"), text["jump"]))
        can = "".join(
            f'<li><p class="sample"{f""" lang="{item["lang"]}" """.rstrip() if item.get("lang") else ""}>'
            + (f'<kbd>{esc(item["sample"][0])}</kbd> <span>{esc(item["sample"][1])}</span>' if len(item["sample"]) == 2
               else "".join(f"<span>{esc(part)}</span>" for part in item["sample"]))
            + f'</p><h3>{esc(item["title"])}</h3><p>{esc(item["text"])}</p></li>' for item in text["can"])

        slabs = "".join(
            f'<div class="slab{" on" if index == 3 else ""}" style="--n:{index};--cols:{columns}" data-layer="{index}">'
            + "".join(f"<i>{cell}</i>" for cell in cells) + "</div>"
            for index, (cells, columns) in reversed(list(enumerate(ENGINE_LAYERS))))
        tags = "".join(f'<li style="--n:{index}"><a href="#layer-{index + 1}" data-layer="{index}">{esc(layer["name"])}</a></li>'
                       for index, layer in enumerate(text["layers"]))
        sheets = "".join(
            f'<article id="layer-{index + 1}"><h3>{esc(layer["name"])}</h3><p>{esc(layer["text"])}</p><dl>'
            + "".join(f"<div><dt>{esc(name)}</dt><dd>{esc(value)}</dd></div>" for name, value in layer["rows"])
            + "</dl></article>" for index, layer in enumerate(text["layers"]))

        values = ["20,036,736", *text["model_values"][1:]]
        spec = (f'<p class="caption">{caption(table_name, 1, text["model_caption"])}</p><dl class="spec">'
                + "".join(f"<div><dt>{esc(name)}</dt><dd>{esc(value)}</dd></div>"
                          for name, value in zip(text["model_rows"], values)) + "</dl>")

        dots = ""
        for name, (inputs, before, after) in zip(text["quality_rows"], ENGINE_QUALITY):
            base = (f'<i class="link" style="--a:{before};--b:{after}"></i><b class="base" style="--v:{before}">{before:.1f}</b>'
                    if before is not None else f'<i class="link thin" style="--a:0;--b:{after}"></i>')
            dots += (f'<li><p>{esc(name)}<small>{esc(text["quality_head"][1])} {inputs:,}</small></p>'
                     f'<div class="plot">{base}<b style="--v:{after}">{after:.1f}</b></div></li>')
        ticks = "".join(f'<span style="--v:{value}">{value}{"%" if value == 100 else ""}</span>' for value in (0, 25, 50, 75, 100))
        quality = (f'<figure class="accuracy"><p class="legend"><span class="base">{esc(text["quality_head"][2])}</span>'
                   f'<span>{esc(text["quality_head"][3])}</span></p><ul>{dots}</ul>'
                   f'<div class="axis" aria-hidden="true"><div>{ticks}</div></div>'
                   f'<figcaption>{caption(figure, 2, text["quality_caption"])}</figcaption></figure>')
        latency = table(2, text["latency_title"], text["latency_head"],
                        [[name, *values] for name, values in zip(text["latency_rows"], ENGINE_LATENCY)], "latency")
        consistency = "".join(f"<div><dt>{esc(title)}</dt><dd>{esc(body)}</dd></div>" for title, body in text["consistency"])
        token = "".join(f"<span><small>{esc(name)}</small><code>{value}</code></span>"
                        for name, value in zip(text["token_parts"], ("7F3A…", "12", "0", "composition")))
        research = "".join(f'<li><div><h3>{esc(title)}</h3><p>{esc(body)}</p></div><p class="result"><b>{esc(result)}</b>'
                           f"<small>{esc(basis)}</small></p></li>" for title, body, result, basis in text["research"])
        links = "".join(f'<a href="{docs}/{path}" rel="noopener">{esc(label)}</a>' for label, path in text["dev_links"])
        models = "".join(f'<a href="https://huggingface.co/Voltline/{name}" rel="noopener">{name}</a>'
                         for name in ("vimeml-zh-v2", "vimeml-ja-v6"))
        downloads = "".join(f'<a class="button{" primary" if index == 0 else ""}" href="{reports[lang]}" hreflang="{lang}">{esc(label)}</a>'
                            for index, (lang, label) in enumerate(zip(order, text["report_langs"])))
        parts = "".join((
            part(1, "models", text["model_title"], f'<p>{inline(text["model_text"])}</p>{spec}',
                 f'<p class="links">{models}</p><p>{esc(text["model_note"])}</p>'),
            part(2, "results", text["result_title"], quality + latency,
                 f'<p>{esc(text["quality_note"])}</p><p>{esc(text["latency_note"])}</p>'),
            part(3, "languages", text["lang_title"], table(3, text["lang_caption"], text["lang_head"], text["langs"], "langs-table"),
                 f'<p>{esc(text["lang_note"])}</p>'),
            part(4, "consistency", text["consistency_title"],
                 f'<figure class="token"><div>{token}</div><figcaption>{caption(figure, 3, text["token_caption"])}</figcaption></figure>'
                 f'<dl class="rules">{consistency}</dl>', f'<p>{esc(text["consistency_note"])}</p>'),
            part(5, "research", text["research_title"], f'<p>{esc(text["research_text"])}</p><ul class="ledger">{research}</ul>',
                 f'<p>{esc(text["research_more"])}</p>', text["badge"]),
            part(6, "integrate", text["dev_title"], f'<p>{inline(text["dev"])}</p>'
                 f'<pre class="code" tabindex="0" lang="en"><code>{esc(ENGINE_SAMPLE)}</code></pre>', f'<p class="links">{links}</p>'),
        ))
        main = f"""
<div class="eng">
<div class="night">
<section class="eng-open">
<h1>{esc(text['title'])}</h1>
<p class="say">{esc(text['lead'])}</p>
<ul class="keywords">{keywords}</ul>
<div class="buttons">
<a class="button primary" href="{reports[order[0]]}">{esc(text['report'])}</a>
<a class="button" href="{github}" rel="noopener">{esc(text['source'])}</a>
<a class="button" href="{docs}/Integration.md" rel="noopener">{esc(text['docs'])}</a>
</div>
<ul class="stats">{stats}</ul>
<nav class="jump" aria-label="{esc(text['jump_label'])}">{jump}</nav>
</section>
<section class="eng-track" id="how">
<h2 class="lead-in">{esc(text['flow_title'])}</h2>
{self.engine_stage(story)}
</section>
<section class="eng-can">
<h2>{esc(text['can_title'])}</h2>
<ul>{can}</ul>
</section>
</div>
<section class="eng-layers" id="architecture">
<div class="head"><h2>{esc(text['arch_title'])}</h2><p>{esc(text['arch_text'])}</p></div>
<div class="cut">
<div class="iso"><div aria-hidden="true">{slabs}</div><ol>{tags}</ol></div>
<div class="sheets" aria-live="polite">{sheets}</div>
</div>
<p class="caption">{caption(figure, 1, text['arch_caption'])}</p>
</section>
<div class="eng-paper">
{parts}
</div>
<section class="eng-report" id="report">
<div>
<h2>{esc(text['report_title'])}</h2>
<p>{esc(text['report_text'])}</p>
<div class="buttons">{downloads}<a class="button" href="https://github.com/{REPOSITORY}/tree/dev/site/report" rel="noopener">{esc(text['report_source'])}</a></div>
<p class="meta">{esc(text['report_meta'])}</p>
</div>
<a class="cover" href="{reports[order[0]]}" tabindex="-1" aria-hidden="true"><img src="{self.url(f'report/cover-{order[0]}.jpg')}" alt="" width="636" height="900" loading="lazy"></a>
</section>
<section class="eng-end">
<div><h2>{esc(text['status_title'])}</h2><p>{esc(text['status'])}</p></div>
<div><h2>{esc(text['thanks_title'])}</h2><p>{inline(text['thanks'])}</p><p>{inline(text['license'])}</p></div>
</section>
</div>
"""
        self.write(f"{code}/engine/", self.page(code, "engine", f"{text['title']} · Vime", text["description"], main))

    def privacy(self, code, android=False):
        source = (self.data["android_privacy"] if android else self.data["privacy"])[code]
        body = markdown(source)
        anchors = set(re.findall(r'id="([^"]+)"', body))
        missing = [href for href in re.findall(r'href="#([^"]+)"', body) if html.unescape(href) not in anchors
                   and href not in anchors]
        if missing:
            sys.exit(f"::error::{LANGUAGES[code][2]} links to missing headings: {', '.join(missing)}")
        heading = re.search(r"^#\s+(.*)$", source, flags=re.M)
        title = heading.group(1).strip() if heading else self.content[code]["privacy"]["title"]
        description = next((line.strip() for line in source.splitlines()[1:]
                            if len(line.strip()) > 40 and not line.startswith(("#", "-", "|"))), title)
        text = self.content[code]["privacy"]
        # Each policy points to the other platform's, once Android has one.
        other = ""
        if android:
            other = f'<p><a class="more" href="{self.url(f"{code}/privacy/")}">{html.escape(text["ios_link"])} →</a></p>'
        elif self.data["android_privacy"]:
            other = f'<p><a class="more" href="{self.url(f"{code}/android/privacy/")}">{html.escape(text["android_link"])} →</a></p>'
        main = f"""
<div class="wrap page">
<article class="prose">
{body}
<p class="muted small">{html.escape(text['android_note' if android else 'note'])}</p>
{other}
</article>
</div>
"""
        key = "android_privacy" if android else "privacy"
        self.write(f"{code}/{PAGES[key]}", self.page(code, key, title, description, main))

    def chooser(self, path, status=""):
        """A language picker that sends visitors to their browser's language."""
        targets = {code: self.url(f"{code}/{path}") for code in LANGUAGES}
        links = "".join(f'<li><a href="{targets[code]}" hreflang="{LANGUAGES[code][0]}" lang="{LANGUAGES[code][0]}"'
                        f' data-lang="{code}">{html.escape(self.content[code]["name"])}</a></li>' for code in LANGUAGES)
        alternates = "\n".join(f'<link rel="alternate" hreflang="{LANGUAGES[code][0]}" href="{self.base_url}{code}/{path}">'
                               for code in LANGUAGES)
        notice = "".join(f'<p lang="{LANGUAGES[code][0]}">{html.escape(self.content[code]["notfound"])}</p>'
                         for code in LANGUAGES) if status else ""
        redirect = "" if status else f"""<script>
(function () {{
  var targets = {json.dumps(targets)};
  var choice = null;
  try {{ choice = localStorage.getItem("vime.lang"); }} catch (error) {{}}
  if (!targets[choice]) {{
    var list = navigator.languages && navigator.languages.length ? navigator.languages : [navigator.language || "en"];
    for (var i = 0; i < list.length && !targets[choice]; i++) {{
      var tag = String(list[i]).toLowerCase();
      if (tag.indexOf("zh") === 0) choice = /hant|-tw|-hk|-mo/.test(tag) ? "zh-hant" : "zh-hans";
      else choice = tag.split("-")[0];
    }}
  }}
  location.replace((targets[choice] || targets.en) + location.hash);
}})();
</script>"""
        return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Vime</title>
<meta name="description" content="{html.escape(self.content['en']['home']['description'])}">
<meta name="color-scheme" content="light dark">
{alternates}
<link rel="icon" href="{self.url('logo.svg')}" type="image/svg+xml">
<link rel="apple-touch-icon" href="{self.url('apple-touch-icon.png')}">
<link rel="stylesheet" href="{self.asset('style.css')}">
{redirect}
<script src="{self.asset('site.js')}" defer></script>
</head>
<body class="chooser">
<main>
<img src="{self.url('logo.svg')}" alt="" width="88" height="88">
<h1>Vime</h1>
{notice}
<ul>{links}</ul>
</main>
</body>
</html>
"""

    def build(self):
        if self.out.exists():
            shutil.rmtree(self.out)
        shutil.copytree(SITE / "static", self.out)
        for code in LANGUAGES:
            self.home(code)
            self.android(code)
            self.engine(code)
            self.privacy(code)
            if self.data["android_privacy"]:
                self.privacy(code, android=True)
            self.changelog(code)
        for key, path in PAGES.items():
            if key != "android_privacy" or self.data["android_privacy"]:
                self.write(path, self.chooser(path))
        self.write("404.html", self.chooser("", status="404"))


def upcoming(now, weekdays, hour):
    """The next slot on one of the weekdays in Beijing time after now."""
    local = now.astimezone(BEIJING)
    today = local.replace(hour=hour, minute=0, second=0, microsecond=0)
    slots = [today + timedelta(days=(weekday - local.weekday()) % 7) for weekday in weekdays]
    return min(slot if slot > local else slot + timedelta(days=7) for slot in slots)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", default=str(ROOT / "_site"), help="output folder (replaced)")
    parser.add_argument("--base-url", default="https://voltline.github.io/Vime/")
    parser.add_argument("--privacy-ref", default="origin/main", help="git ref of the released privacy policy")
    arguments = parser.parse_args()

    now = datetime.now(timezone.utc)
    data = {
        "generated": now,
        "privacy": {code: privacy_policy(arguments.privacy_ref, LANGUAGES[code][2]) for code in LANGUAGES},
        "releases": releases(),
        "live": app_store_live(),
        "asc": app_store_connect(),
        "next": next_version(),
        "android": android_release(),
        "android_privacy": android_privacy_policies(
            {code: json.loads((SITE / "content" / f"{LANGUAGES[code][0]}.json").read_text())["android"]["privacy_title"]
             for code in LANGUAGES}),
        **{key: upcoming(now, *slot) for key, slot in SCHEDULE.items()},
    }
    summary = {"live": data["live"] and data["live"]["version"], "asc": data["asc"], "next": data["next"],
               "android": data["android"] and {kind: item["version"] for kind, item in data["android"].items()},
               "releases": [release["tag_name"] for release in data["releases"]]}
    print(json.dumps(summary, ensure_ascii=False))
    Site(arguments.base_url, Path(arguments.out), data).build()
    print(f"Built {arguments.out}")


if __name__ == "__main__":
    main()
