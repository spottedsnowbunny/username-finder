#!/usr/bin/env python3
"""
Username Finder
Check whether a username is free on many platforms at once.

Uses only the Python standard library (Python 3.9+). Run it with:
    python username_finder.py
"""

import csv
import json
import os
import queue
import re
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional, Tuple

import tkinter as tk
from tkinter import filedialog, messagebox, ttk

APP_NAME = "Username Finder"
VERSION = "1.0"
SETTINGS_FILE = Path.home() / ".username_finder.json"

USER_AGENT = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0 Safari/537.36"
)
TIMEOUT = 12          # seconds per request
MAX_WORKERS = 16      # checks running at the same time
PER_SITE_LIMIT = 2    # max requests to the same site at once (avoids rate limits)

AVAILABLE, TAKEN, UNKNOWN, ERROR, INVALID = "available", "taken", "unknown", "error", "invalid"

STATUS_LABEL = {
    AVAILABLE: "●  Available",
    TAKEN: "●  Taken",
    UNKNOWN: "●  Unclear",
    ERROR: "●  Error",
    INVALID: "●  Not allowed",
}
STATUS_ORDER = {AVAILABLE: 0, TAKEN: 1, UNKNOWN: 2, ERROR: 3, INVALID: 4}
FILTERS = {
    "All results": None,
    "Available": {AVAILABLE},
    "Taken": {TAKEN},
    "Unclear / errors": {UNKNOWN, ERROR},
    "Not allowed": {INVALID},
}
CATEGORIES = ["Social", "Gaming", "Creative", "Dev & other"]

Result = Tuple[str, str]  # (status, detail)


# --------------------------------------------------------------------------- #
#  Networking helpers
# --------------------------------------------------------------------------- #
class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def fetch(url: str, headers: Optional[dict] = None, follow_redirects: bool = True,
          json_body: Optional[str] = None):
    """GET (or POST json_body to) a URL. Returns (status_code, body_text). Never raises on HTTP errors."""
    h = {
        "User-Agent": USER_AGENT,
        "Accept": "text/html,application/json;q=0.9,*/*;q=0.8",
        "Accept-Language": "en-US,en;q=0.9",
    }
    if headers:
        h.update(headers)
    data = None
    if json_body is not None:
        data = json_body.encode("utf-8")
        h["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=h)
    opener = (urllib.request.build_opener() if follow_redirects
              else urllib.request.build_opener(_NoRedirect))
    try:
        with opener.open(req, timeout=TIMEOUT) as r:
            return r.status, r.read(500_000).decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        try:
            body = e.read(200_000).decode("utf-8", "replace")
        except Exception:
            body = ""
        return e.code, body


def q(text: str) -> str:
    return urllib.parse.quote(text, safe="")


def classify(code: int, available=(404,), taken=(200,)) -> Result:
    """Turn a plain HTTP status code into a result."""
    if code in available:
        return AVAILABLE, "No account found"
    if code in taken:
        return TAKEN, "Account exists"
    if code == 429:
        return UNKNOWN, "Rate limited, try Recheck in a minute"
    if code in (401, 403):
        return UNKNOWN, f"Site blocked the check (HTTP {code}), open it to look"
    if code == 410:
        return TAKEN, "Account closed or suspended (name usually not reusable)"
    return UNKNOWN, f"Unexpected response (HTTP {code})"


def by_status(url: str, headers: Optional[dict] = None) -> Result:
    code, _ = fetch(url, headers=headers)
    return classify(code)


# --------------------------------------------------------------------------- #
#  Platforms
# --------------------------------------------------------------------------- #
@dataclass
class Platform:
    name: str
    category: str
    profile: str                       # profile URL, {u} = username
    check: Callable[[str], Result]
    rule: Optional[str] = None         # regex the username must match
    hint: str = ""                     # shown when the rule fails
    lower: bool = False                # site only uses lowercase names


PLATFORMS: list = []


def platform(name, category, profile, rule=None, hint="", lower=False):
    def wrap(fn):
        PLATFORMS.append(Platform(name, category, profile, fn, rule, hint, lower))
        return fn
    return wrap


# ---- Social ---------------------------------------------------------------- #
@platform("TikTok", "Social", "https://www.tiktok.com/@{u}",
          rule=r"(?!.*\.$)[A-Za-z0-9_.]{2,24}",
          hint="2–24 letters, numbers, _ or . (can't end with .)")
def _tiktok(u):
    # Two checks. Note: the text "Couldn't find this account" is on EVERY TikTok page,
    # so it can't be used to decide anything.
    code, body = fetch(f"https://www.tiktok.com/@{q(u)}")
    if f'"uniqueid":"{u.lower()}"' in body.lower():
        return TAKEN, "Account exists"
    page_free = code == 404 or re.search(r'"statusCode"\s*:\s*10221', body) is not None
    code2, body2 = fetch("https://www.tiktok.com/oembed?url=" + q(f"https://www.tiktok.com/@{u}"))
    if code2 == 200 and '"author_url"' in body2:
        return TAKEN, "Account exists"
    embed_free = code2 in (400, 404)
    if page_free and embed_free:
        return AVAILABLE, "No account found - confirmed by 2 checks"
    if page_free or embed_free:
        return UNKNOWN, "Only 1 of 2 checks could confirm it's free, open it to look"
    return UNKNOWN, "TikTok didn't give a clear answer, open it to look"


@platform("Instagram", "Social", "https://www.instagram.com/{u}/",
          rule=r"(?!\.)(?!.*\.\.)(?!.*\.$)[A-Za-z0-9._]{1,30}",
          hint="1–30 letters, numbers, _ or . (no .. or trailing .)")
def _instagram(u):
    code, body = fetch(
        f"https://i.instagram.com/api/v1/users/web_profile_info/?username={q(u)}",
        headers={"X-IG-App-ID": "936619743392459"},
    )
    if code == 404:
        return AVAILABLE, "No account found"
    if code == 200:
        try:
            user = json.loads(body).get("data", {}).get("user")
        except ValueError:
            return UNKNOWN, "Instagram didn't give a clear answer, open it to look"
        return (TAKEN, "Account exists") if user else (AVAILABLE, "No account found")
    return classify(code, available=(), taken=())


@platform("YouTube", "Social", "https://www.youtube.com/@{u}",
          rule=r"[A-Za-z0-9._-]{3,30}", hint="3–30 letters, numbers, _ - or .")
def _youtube(u):
    return by_status(f"https://www.youtube.com/@{q(u)}")


@platform("Reddit", "Social", "https://www.reddit.com/user/{u}",
          rule=r"[A-Za-z0-9_-]{3,20}", hint="3–20 letters, numbers, _ or -")
def _reddit(u):
    code, body = fetch(f"https://www.reddit.com/api/username_available.json?user={q(u)}")
    if code == 200:
        b = body.strip().lower()
        if b == "true":
            return AVAILABLE, "Official check: free to register"
        if b == "false":
            return TAKEN, "Taken or reserved"
    return classify(code, available=(), taken=())


@platform("Bluesky", "Social", "https://bsky.app/profile/{u}.bsky.social",
          rule=r"[a-z0-9][a-z0-9-]{1,16}[a-z0-9]", hint="3–18 letters, numbers or -", lower=True)
def _bluesky(u):
    code, body = fetch("https://public.api.bsky.app/xrpc/com.atproto.identity.resolveHandle"
                       f"?handle={q(u)}.bsky.social")
    if code == 200 and '"did"' in body:
        return TAKEN, f"{u}.bsky.social is registered"
    if code == 400:
        return AVAILABLE, f"{u}.bsky.social is not registered"
    return classify(code, available=(), taken=())


@platform("Mastodon", "Social", "https://mastodon.social/@{u}",
          rule=r"[A-Za-z0-9_]{1,30}", hint="1–30 letters, numbers or _")
def _mastodon(u):
    code, _ = fetch(f"https://mastodon.social/api/v1/accounts/lookup?acct={q(u)}")
    status, detail = classify(code)
    return status, detail + " on mastodon.social" if status != UNKNOWN else detail


@platform("Telegram", "Social", "https://t.me/{u}",
          rule=r"[A-Za-z][A-Za-z0-9_]{3,31}", hint="5–32 characters, starts with a letter")
def _telegram(u):
    code, body = fetch(f"https://t.me/{q(u)}")
    if code == 200:
        if "tgme_page_title" in body:
            return TAKEN, "Public account or channel exists"
        return AVAILABLE, "No public account (could be private or a Fragment name)"
    return classify(code, available=(), taken=())


@platform("Tumblr", "Social", "https://www.tumblr.com/{u}",
          rule=r"[a-z0-9-]{1,32}", hint="1–32 letters, numbers or -", lower=True)
def _tumblr(u):
    return by_status(f"https://www.tumblr.com/{q(u)}")


@platform("Linktree", "Social", "https://linktr.ee/{u}",
          rule=r"[A-Za-z0-9_.]{3,30}", hint="3–30 letters, numbers, _ or .")
def _linktree(u):
    return by_status(f"https://linktr.ee/{q(u)}")


# ---- Gaming ---------------------------------------------------------------- #
@platform("Roblox", "Gaming", "https://www.roblox.com/user.aspx?username={u}",
          rule=r"(?=.{3,20}$)[A-Za-z0-9]+(?:_[A-Za-z0-9]+)?",
          hint="3–20 letters/numbers, at most one _ (not at start or end)")
def _roblox(u):
    params = urllib.parse.urlencode({"request.username": u,
                                     "request.birthday": "2000-01-01T00:00:00.000Z"})
    code, body = fetch(f"https://auth.roblox.com/v1/usernames/validate?{params}")
    if code != 200:
        return classify(code, available=(), taken=())
    data = json.loads(body)
    c, msg = data.get("code"), data.get("message", "")
    if c == 0:
        return AVAILABLE, "Official check: free to register"
    if c == 1:
        return TAKEN, "Already in use"
    return INVALID, msg or f"Roblox won't allow this name (code {c})"


@platform("Minecraft", "Gaming", "https://namemc.com/profile/{u}",
          rule=r"[A-Za-z0-9_]{3,16}", hint="3–16 letters, numbers or _")
def _minecraft(u):
    code, body = fetch(f"https://api.mojang.com/users/profiles/minecraft/{q(u)}")
    if code == 200 and '"id"' in body:
        return TAKEN, "Java account exists"
    if code in (204, 404):
        return AVAILABLE, "No Java account (could be on a name-change cooldown)"
    return classify(code, available=(), taken=())


@platform("Twitch", "Gaming", "https://www.twitch.tv/{u}",
          rule=r"[A-Za-z0-9][A-Za-z0-9_]{3,24}", hint="4–25 letters, numbers or _")
def _twitch(u):
    # lookupType:ALL also finds banned/deleted accounts, whose names can't be reused
    query = json.dumps({"query": 'query{user(login:"%s",lookupType:ALL){id}}' % u})
    code, body = fetch("https://gql.twitch.tv/gql", json_body=query,
                       headers={"Client-Id": "kimne78kx3ncx6brgo4mv6wki5h1ko"})
    if code == 200 and re.search(r'"user"\s*:\s*null', body):
        return AVAILABLE, "No account found (including banned ones)"
    if code == 200 and re.search(r'"user"\s*:\s*\{', body):
        return TAKEN, "Account exists"
    return classify(code, available=(), taken=())


@platform("Kick", "Gaming", "https://kick.com/{u}",
          rule=r"[A-Za-z0-9_]{3,25}", hint="3–25 letters, numbers or _")
def _kick(u):
    return by_status(f"https://kick.com/api/v2/channels/{q(u)}",
                     headers={"Accept": "application/json"})


@platform("Steam", "Gaming", "https://steamcommunity.com/id/{u}",
          rule=r"[A-Za-z0-9_-]{3,32}", hint="3–32 letters, numbers, _ or -")
def _steam(u):
    code, body = fetch(f"https://steamcommunity.com/id/{q(u)}")
    if "The specified profile could not be found" in body:
        return AVAILABLE, "Custom profile URL is free"
    if code == 200:
        return TAKEN, "Custom profile URL in use"
    return classify(code, available=(), taken=())


@platform("Chess.com", "Gaming", "https://www.chess.com/member/{u}",
          rule=r"[A-Za-z0-9][A-Za-z0-9_-]{2,24}", hint="3–25 letters, numbers, _ or -", lower=True)
def _chesscom(u):
    return by_status(f"https://api.chess.com/pub/player/{q(u)}")


@platform("Lichess", "Gaming", "https://lichess.org/@/{u}",
          rule=r"[A-Za-z0-9][A-Za-z0-9_-]{0,28}[A-Za-z0-9]", hint="2–30 letters, numbers, _ or -")
def _lichess(u):
    return by_status(f"https://lichess.org/api/user/{q(u)}")


@platform("Speedrun.com", "Gaming", "https://www.speedrun.com/users/{u}",
          rule=r"[A-Za-z0-9_.-]{2,30}", hint="2–30 letters, numbers, _ - or .")
def _speedrun(u):
    code, body = fetch(f"https://www.speedrun.com/api/v1/users?lookup={q(u)}")
    if code == 200:
        return (TAKEN, "Account exists") if json.loads(body).get("data") else (AVAILABLE, "No account found")
    return classify(code, available=(), taken=())


# ---- Creative -------------------------------------------------------------- #
@platform("SoundCloud", "Creative", "https://soundcloud.com/{u}",
          rule=r"[a-z0-9_-]{3,25}", hint="3–25 letters, numbers, _ or -", lower=True)
def _soundcloud(u):
    return by_status(f"https://soundcloud.com/{q(u)}")


@platform("DeviantArt", "Creative", "https://www.deviantart.com/{u}",
          rule=r"[A-Za-z0-9-]{3,20}", hint="3–20 letters, numbers or -")
def _deviantart(u):
    return by_status(f"https://www.deviantart.com/{q(u)}")


@platform("Medium", "Creative", "https://medium.com/@{u}",
          rule=r"[A-Za-z0-9_.]{1,30}", hint="1–30 letters, numbers, _ or .")
def _medium(u):
    return by_status(f"https://medium.com/@{q(u)}")


@platform("Letterboxd", "Creative", "https://letterboxd.com/{u}/",
          rule=r"[A-Za-z0-9_]{2,15}", hint="2–15 letters, numbers or _")
def _letterboxd(u):
    return by_status(f"https://letterboxd.com/{q(u)}/")


@platform("itch.io", "Creative", "https://itch.io/profile/{u}",
          rule=r"[A-Za-z0-9_-]{2,30}", hint="2–30 letters, numbers, _ or -", lower=True)
def _itch(u):
    return by_status(f"https://itch.io/profile/{q(u)}")


# ---- Dev & other ----------------------------------------------------------- #
@platform("GitHub", "Dev & other", "https://github.com/{u}",
          rule=r"(?!-)(?!.*--)[A-Za-z0-9-]{1,39}(?<!-)", hint="1–39 letters, numbers or single -")
def _github(u):
    return by_status(f"https://github.com/{q(u)}")


@platform("GitLab", "Dev & other", "https://gitlab.com/{u}",
          rule=r"[A-Za-z0-9][A-Za-z0-9_.-]{1,254}", hint="2+ letters, numbers, _ - or .")
def _gitlab(u):
    code, body = fetch(f"https://gitlab.com/api/v4/users?username={q(u)}")
    if code == 200:
        return (TAKEN, "Account exists") if json.loads(body) else (AVAILABLE, "No account found")
    return classify(code, available=(), taken=())


@platform("Hacker News", "Dev & other", "https://news.ycombinator.com/user?id={u}",
          rule=r"[A-Za-z0-9_-]{2,15}", hint="2–15 letters, numbers, _ or -")
def _hackernews(u):
    code, body = fetch(f"https://hacker-news.firebaseio.com/v0/user/{q(u)}.json")
    if code == 200:
        return (AVAILABLE, "No account found") if body.strip() == "null" else (TAKEN, "Account exists")
    return classify(code, available=(), taken=())


@platform("Duolingo", "Dev & other", "https://www.duolingo.com/profile/{u}",
          rule=r"[A-Za-z0-9_.-]{1,40}", hint="letters, numbers, _ - or .")
def _duolingo(u):
    code, body = fetch(f"https://www.duolingo.com/2017-06-30/users?username={q(u)}")
    if code == 200:
        return (TAKEN, "Account exists") if json.loads(body).get("users") else (AVAILABLE, "No account found")
    return classify(code, available=(), taken=())


PLATFORM_BY_NAME = {p.name: p for p in PLATFORMS}
_site_limits = {p.name: threading.Semaphore(PER_SITE_LIMIT) for p in PLATFORMS}


def run_check(p: Platform, name: str, stop: threading.Event) -> Optional[dict]:
    """Check one username on one platform. Returns a result dict, or None if stopped."""
    if stop.is_set():
        return None
    u = name.lower() if p.lower else name
    url = p.profile.format(u=q(u))
    row = {"user": name, "platform": p.name, "category": p.category, "url": url}

    if p.rule and not re.fullmatch(p.rule, u):
        return {**row, "status": INVALID, "detail": p.hint or "Not allowed on this site"}

    with _site_limits[p.name]:
        if stop.is_set():
            return None
        status, detail = ERROR, "Didn't run"
        for attempt in range(2):
            try:
                status, detail = p.check(u)
                break
            except ValueError:
                status, detail = UNKNOWN, "Site sent something unexpected, open it to look"
                break
            except Exception as e:  # network trouble: retry once
                reason = getattr(e, "reason", e)
                status, detail = ERROR, f"Network error: {reason}"
                if attempt == 0 and not stop.is_set():
                    time.sleep(1.5)
        time.sleep(0.2)  # be polite to the site
    return {**row, "status": status, "detail": detail}


# --------------------------------------------------------------------------- #
#  Name helpers
# --------------------------------------------------------------------------- #
def dedupe(items):
    seen, out = set(), []
    for x in items:
        k = x.lower()
        if k not in seen:
            seen.add(k)
            out.append(x)
    return out


def parse_names(text: str):
    parts = re.split(r"[\s,;]+", text.strip())
    return dedupe([p.lstrip("@") for p in parts if p.lstrip("@")])


def variations(n: str):
    return [n, f"{n}_", f"{n}x", f"x{n}", f"the{n}", f"its{n}", f"real{n}",
            f"{n}hq", f"{n}tv", f"{n}official", f"{n}1", f"{n}_x"]


# --------------------------------------------------------------------------- #
#  App window
# --------------------------------------------------------------------------- #
BG = "#111318"
PANEL = "#191c23"
FIELD = "#232733"
HOVER = "#2c3140"
FG = "#e8eaf0"
MUTED = "#8b92a3"
ACCENT = "#7c5cff"
ACCENT_HOVER = "#6a48f5"
GREEN = "#3ddc84"
RED = "#ff5c6c"
YELLOW = "#f5c451"
FONT = "Segoe UI"


class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title(f"{APP_NAME}")
        self.geometry("1120x720")
        self.minsize(940, 640)
        self.configure(bg=BG)

        self.results: list = []
        self.q: queue.Queue = queue.Queue()
        self.stop_event = threading.Event()
        self.run_id = 0
        self.running = False
        self.total = self.done = 0
        self.sort_col: Optional[str] = None
        self.sort_rev = False
        self.platform_vars: dict = {}

        self._style()
        self._build()
        self._load_settings()
        self.protocol("WM_DELETE_WINDOW", self._on_close)
        self.after(100, self._drain)

    # ---- look -------------------------------------------------------------- #
    def _style(self):
        s = ttk.Style(self)
        s.theme_use("clam")
        s.configure(".", background=BG, foreground=FG, fieldbackground=FIELD,
                    bordercolor=BG, lightcolor=BG, darkcolor=BG, font=(FONT, 10))
        s.configure("TFrame", background=BG)
        s.configure("Panel.TFrame", background=PANEL)
        s.configure("TLabel", background=BG, foreground=FG)
        s.configure("Muted.TLabel", background=BG, foreground=MUTED)
        s.configure("Note.TLabel", background=BG, foreground=MUTED, font=(FONT, 9))
        s.configure("Title.TLabel", background=BG, foreground=FG, font=(FONT, 20, "bold"))
        s.configure("Summary.TLabel", background=BG, foreground=FG, font=(FONT, 11, "bold"))
        s.configure("PanelTitle.TLabel", background=PANEL, foreground=FG, font=(FONT, 11, "bold"))
        s.configure("Cat.TLabel", background=PANEL, foreground=ACCENT, font=(FONT, 8, "bold"))

        for name, bg in (("TCheckbutton", PANEL), ("Bar.TCheckbutton", BG)):
            s.configure(name, background=bg, foreground=FG, indicatorbackground=FIELD,
                        indicatorforeground=FG, focuscolor=bg)
            s.map(name, background=[("active", bg)],
                  indicatorbackground=[("selected", ACCENT), ("active", HOVER)])

        s.configure("TButton", background=FIELD, foreground=FG, borderwidth=0,
                    focuscolor=FIELD, padding=(14, 7))
        s.map("TButton", background=[("disabled", PANEL), ("active", HOVER)],
              foreground=[("disabled", "#555b68")])
        s.configure("Accent.TButton", background=ACCENT, foreground="#ffffff",
                    focuscolor=ACCENT, font=(FONT, 10, "bold"), padding=(20, 7))
        s.map("Accent.TButton", background=[("disabled", "#3b3266"), ("active", ACCENT_HOVER)])
        s.configure("Small.TButton", padding=(8, 2), font=(FONT, 9))

        s.configure("TEntry", fieldbackground=FIELD, foreground=FG, insertcolor=FG,
                    bordercolor=FIELD, lightcolor=FIELD, darkcolor=FIELD, padding=8)
        s.map("TEntry", bordercolor=[("focus", ACCENT)], lightcolor=[("focus", ACCENT)])

        s.configure("Treeview", background=PANEL, fieldbackground=PANEL, foreground=FG,
                    rowheight=28, borderwidth=0, font=(FONT, 10))
        s.map("Treeview", background=[("selected", "#2e2a4d")], foreground=[("selected", FG)])
        s.configure("Treeview.Heading", background=FIELD, foreground=MUTED, relief="flat",
                    font=(FONT, 9, "bold"), padding=(8, 6))
        s.map("Treeview.Heading", background=[("active", HOVER)])

        s.configure("Horizontal.TProgressbar", background=ACCENT, troughcolor=FIELD,
                    bordercolor=FIELD, lightcolor=ACCENT, darkcolor=ACCENT, thickness=6)
        s.configure("TCombobox", fieldbackground=FIELD, background=FIELD, foreground=FG,
                    arrowcolor=FG, bordercolor=FIELD, lightcolor=FIELD, darkcolor=FIELD)
        s.map("TCombobox", fieldbackground=[("readonly", FIELD)], foreground=[("readonly", FG)],
              selectbackground=[("readonly", FIELD)], selectforeground=[("readonly", FG)])
        s.configure("Vertical.TScrollbar", background=FIELD, troughcolor=PANEL, arrowcolor=MUTED,
                    bordercolor=PANEL, lightcolor=FIELD, darkcolor=FIELD)
        self.option_add("*TCombobox*Listbox.background", FIELD)
        self.option_add("*TCombobox*Listbox.foreground", FG)
        self.option_add("*TCombobox*Listbox.selectBackground", ACCENT)
        self.option_add("*TCombobox*Listbox.font", (FONT, 10))

    # ---- layout ------------------------------------------------------------ #
    def _build(self):
        top = ttk.Frame(self, padding=(22, 18, 22, 2))
        top.pack(fill="x")
        ttk.Label(top, text=APP_NAME, style="Title.TLabel").pack(anchor="w")
        ttk.Label(top, style="Muted.TLabel",
                  text="Type one or more names (commas or spaces between them) and see where they're free."
                  ).pack(anchor="w", pady=(2, 0))

        bar = ttk.Frame(self, padding=(22, 12, 22, 8))
        bar.pack(fill="x")
        self.entry_var = tk.StringVar()
        self.entry = ttk.Entry(bar, textvariable=self.entry_var, font=(FONT, 12))
        self.entry.pack(side="left", fill="x", expand=True)
        self.entry.bind("<Return>", lambda e: self.start())
        self.entry.focus_set()
        self.var_variations = tk.BooleanVar(value=False)
        ttk.Checkbutton(bar, text="Try variations", variable=self.var_variations,
                        style="Bar.TCheckbutton").pack(side="left", padx=(14, 10))
        self.btn_check = ttk.Button(bar, text="Check", style="Accent.TButton", command=self.start)
        self.btn_check.pack(side="left")
        self.btn_stop = ttk.Button(bar, text="Stop", command=self.stop, state="disabled")
        self.btn_stop.pack(side="left", padx=(8, 0))

        # bottom bar is packed before the body so it never gets squeezed out
        bottom = ttk.Frame(self, padding=(22, 10, 22, 6))
        bottom.pack(side="bottom", fill="x")
        note = ttk.Frame(self, padding=(22, 0, 22, 12))
        note.pack(side="bottom", fill="x")
        ttk.Label(note, style="Note.TLabel",
                  text="\"Available\" means no public account was found. Some sites hold deleted or banned "
                       "names, so grab it by signing up to be sure. Double-click a row to open the profile."
                  ).pack(anchor="w")

        self.progress = ttk.Progressbar(bottom, mode="determinate", length=240)
        self.progress.pack(side="left")
        self.progress_var = tk.StringVar(value="")
        ttk.Label(bottom, textvariable=self.progress_var, style="Muted.TLabel").pack(side="left", padx=10)
        self.btn_export = ttk.Button(bottom, text="Export CSV", command=self.export_csv)
        self.btn_export.pack(side="right")
        ttk.Button(bottom, text="Copy available", command=self.copy_available).pack(side="right", padx=(0, 8))
        self.btn_recheck = ttk.Button(bottom, text="Recheck unclear", command=self.recheck)
        self.btn_recheck.pack(side="right", padx=(0, 8))
        ttk.Button(bottom, text="Open profile", command=self.open_selected).pack(side="right", padx=(0, 8))

        body = ttk.Frame(self, padding=(22, 4, 22, 10))
        body.pack(fill="both", expand=True)

        # platform picker
        left = ttk.Frame(body, style="Panel.TFrame", padding=(16, 14))
        left.pack(side="left", fill="y")
        head = ttk.Frame(left, style="Panel.TFrame")
        head.pack(fill="x", pady=(0, 2))
        ttk.Label(head, text="Platforms", style="PanelTitle.TLabel").pack(side="left")
        ttk.Button(head, text="None", style="Small.TButton",
                   command=lambda: self._select_all(False)).pack(side="right")
        ttk.Button(head, text="All", style="Small.TButton",
                   command=lambda: self._select_all(True)).pack(side="right", padx=(0, 4))
        for cat in CATEGORIES:
            plats = [p for p in PLATFORMS if p.category == cat]
            if not plats:
                continue
            ttk.Label(left, text=cat.upper(), style="Cat.TLabel").pack(anchor="w", pady=(12, 3))
            grid = ttk.Frame(left, style="Panel.TFrame")
            grid.pack(fill="x")
            for i, p in enumerate(plats):
                v = tk.BooleanVar(value=True)
                self.platform_vars[p.name] = v
                ttk.Checkbutton(grid, text=p.name, variable=v).grid(
                    row=i // 3, column=i % 3, sticky="w", padx=(0, 12), pady=1)

        # results
        right = ttk.Frame(body)
        right.pack(side="left", fill="both", expand=True, padx=(16, 0))
        tools = ttk.Frame(right)
        tools.pack(fill="x", pady=(0, 8))
        self.summary_var = tk.StringVar(value="Ready.")
        ttk.Label(tools, textvariable=self.summary_var, style="Summary.TLabel").pack(side="left")
        self.filter_var = tk.StringVar(value="All results")
        cb = ttk.Combobox(tools, textvariable=self.filter_var, values=list(FILTERS),
                          state="readonly", width=16)
        cb.pack(side="right")
        cb.bind("<<ComboboxSelected>>", lambda e: self._render())
        ttk.Label(tools, text="Show", style="Muted.TLabel").pack(side="right", padx=(0, 6))

        tf = ttk.Frame(right)
        tf.pack(fill="both", expand=True)
        cols = ("user", "platform", "status", "details")
        self.tree = ttk.Treeview(tf, columns=cols, show="headings", selectmode="extended")
        for c, title, w, stretch in (("user", "Username", 160, False),
                                     ("platform", "Platform", 120, False),
                                     ("status", "Status", 130, False),
                                     ("details", "Details", 320, True)):
            self.tree.heading(c, text=title, anchor="w", command=lambda c=c: self._sort_by(c))
            self.tree.column(c, width=w, minwidth=80, stretch=stretch, anchor="w")
        sb = ttk.Scrollbar(tf, orient="vertical", command=self.tree.yview)
        self.tree.configure(yscrollcommand=sb.set)
        self.tree.pack(side="left", fill="both", expand=True)
        sb.pack(side="right", fill="y")
        for st, color in ((AVAILABLE, GREEN), (TAKEN, RED), (UNKNOWN, YELLOW),
                          (ERROR, YELLOW), (INVALID, MUTED)):
            self.tree.tag_configure(st, foreground=color)
        self.tree.bind("<Double-1>", lambda e: self.open_selected())

    # ---- actions ----------------------------------------------------------- #
    def _select_all(self, value: bool):
        for v in self.platform_vars.values():
            v.set(value)

    def start(self):
        if self.running:
            return
        names = parse_names(self.entry_var.get())
        if not names:
            messagebox.showinfo(APP_NAME, "Type a username first.")
            return
        if self.var_variations.get():
            names = dedupe([v for n in names for v in variations(n)])
        plats = [p for p in PLATFORMS if self.platform_vars[p.name].get()]
        if not plats:
            messagebox.showinfo(APP_NAME, "Pick at least one platform on the left.")
            return
        jobs = [(n, p) for n in names for p in plats]
        if len(jobs) > 400 and not messagebox.askyesno(
                APP_NAME, f"That's {len(jobs)} checks, and some sites may start blocking you. Continue?"):
            return
        self.results = []
        self.sort_col, self.sort_rev = None, False
        self._save_settings()
        self._run(jobs)

    def recheck(self):
        if self.running:
            return
        redo = [r for r in self.results if r["status"] in (UNKNOWN, ERROR)]
        if not redo:
            messagebox.showinfo(APP_NAME, "Nothing unclear to recheck.")
            return
        self.results = [r for r in self.results if r["status"] not in (UNKNOWN, ERROR)]
        self._run([(r["user"], PLATFORM_BY_NAME[r["platform"]]) for r in redo])

    def _run(self, jobs):
        self.run_id += 1
        self.stop_event = threading.Event()
        self.total, self.done = len(jobs), 0
        self.progress.configure(maximum=max(self.total, 1), value=0)
        self.progress_var.set(f"0 / {self.total}")
        self.running = True
        self._set_busy(True)
        self._render()
        threading.Thread(target=self._worker, args=(jobs, self.stop_event, self.run_id),
                         daemon=True).start()

    def _worker(self, jobs, stop, run_id):
        try:
            with ThreadPoolExecutor(max_workers=MAX_WORKERS) as ex:
                futures = [ex.submit(run_check, p, n, stop) for n, p in jobs]
                for f in as_completed(futures):
                    r = f.result()
                    if r is not None:
                        self.q.put((run_id, "result", r))
        finally:
            self.q.put((run_id, "done", None))

    def stop(self):
        if not self.running:
            return
        self.stop_event.set()
        self.run_id += 1  # ignore anything still on its way
        self._finish(stopped=True)
        self._render()

    def _finish(self, stopped=False):
        self.running = False
        self._set_busy(False)
        if self.sort_col is None:
            self.sort_col, self.sort_rev = "status", False
        self.progress_var.set(f"{'Stopped' if stopped else 'Done'} · {self.done} / {self.total}")

    def _set_busy(self, busy: bool):
        self.btn_check.configure(state="disabled" if busy else "normal")
        self.btn_recheck.configure(state="disabled" if busy else "normal")
        self.btn_stop.configure(state="normal" if busy else "disabled")

    def _drain(self):
        changed = finished = False
        try:
            while True:
                rid, kind, payload = self.q.get_nowait()
                if rid != self.run_id:
                    continue
                if kind == "result":
                    self.results.append(payload)
                    self.done += 1
                    changed = True
                elif kind == "done":
                    finished = True
        except queue.Empty:
            pass
        if changed:
            self.progress.configure(value=self.done)
            self.progress_var.set(f"{self.done} / {self.total}")
        if finished:
            self._finish()
        if changed or finished:
            self._render()
        self.after(100, self._drain)

    # ---- results view ------------------------------------------------------ #
    def _sort_by(self, col):
        if self.sort_col == col:
            self.sort_rev = not self.sort_rev
        else:
            self.sort_col, self.sort_rev = col, False
        self._render()

    def _render(self):
        allowed = FILTERS[self.filter_var.get()]
        rows = [(i, r) for i, r in enumerate(self.results) if allowed is None or r["status"] in allowed]
        if self.sort_col:
            keys = {
                "user": lambda x: (x[1]["user"].lower(), x[1]["platform"].lower()),
                "platform": lambda x: (x[1]["platform"].lower(), x[1]["user"].lower()),
                "status": lambda x: (STATUS_ORDER[x[1]["status"]], x[1]["user"].lower(),
                                     x[1]["platform"].lower()),
                "details": lambda x: x[1]["detail"].lower(),
            }
            rows.sort(key=keys[self.sort_col], reverse=self.sort_rev)

        selected = set(self.tree.selection())
        scroll = self.tree.yview()[0]
        self.tree.delete(*self.tree.get_children())
        for i, r in rows:
            self.tree.insert("", "end", iid=str(i), tags=(r["status"],),
                             values=(r["user"], r["platform"], STATUS_LABEL[r["status"]], r["detail"]))
        keep = [s for s in selected if self.tree.exists(s)]
        if keep:
            self.tree.selection_set(keep)
        self.tree.yview_moveto(scroll)
        self._update_summary()

    def _update_summary(self):
        if not self.results:
            self.summary_var.set("Checking…" if self.running else "Ready.")
            return
        users = dedupe([r["user"] for r in self.results])
        free = {u: 0 for u in users}
        total = {u: 0 for u in users}
        lookup = {u.lower(): u for u in users}
        for r in self.results:
            u = lookup[r["user"].lower()]
            total[u] += 1
            if r["status"] == AVAILABLE:
                free[u] += 1
        if len(users) == 1:
            u = users[0]
            self.summary_var.set(f"{u}  ·  free on {free[u]} of {total[u]}")
        else:
            best = sorted(users, key=lambda u: -free[u])[:3]
            self.summary_var.set("Most free:  " + "   ·   ".join(f"{u} ({free[u]})" for u in best))

    def open_selected(self):
        sel = self.tree.selection()
        if not sel:
            messagebox.showinfo(APP_NAME, "Select a row first.")
            return
        for iid in sel[:10]:
            webbrowser.open(self.results[int(iid)]["url"])

    def copy_available(self):
        rows = sorted((r for r in self.results if r["status"] == AVAILABLE),
                      key=lambda r: (r["user"].lower(), r["platform"].lower()))
        if not rows:
            messagebox.showinfo(APP_NAME, "No available names yet.")
            return
        self.clipboard_clear()
        self.clipboard_append("\n".join(f"{r['platform']}: {r['user']}" for r in rows))
        self.progress_var.set(f"Copied {len(rows)} available names")

    def export_csv(self):
        if not self.results:
            messagebox.showinfo(APP_NAME, "Nothing to export yet.")
            return
        path = filedialog.asksaveasfilename(defaultextension=".csv", initialfile="username_results.csv",
                                            filetypes=[("CSV file", "*.csv")])
        if not path:
            return
        rows = sorted(self.results, key=lambda r: (r["user"].lower(), STATUS_ORDER[r["status"]],
                                                   r["platform"].lower()))
        with open(path, "w", newline="", encoding="utf-8") as f:
            w = csv.writer(f)
            w.writerow(["username", "platform", "category", "status", "details", "url"])
            for r in rows:
                w.writerow([r["user"], r["platform"], r["category"], r["status"], r["detail"], r["url"]])
        self.progress_var.set(f"Saved {len(rows)} rows")

    # ---- settings ---------------------------------------------------------- #
    def _load_settings(self):
        try:
            data = json.loads(SETTINGS_FILE.read_text(encoding="utf-8"))
        except Exception:
            return
        chosen = data.get("platforms")
        if isinstance(chosen, list):
            for name, v in self.platform_vars.items():
                v.set(name in chosen)
        self.var_variations.set(bool(data.get("variations", False)))

    def _save_settings(self):
        try:
            SETTINGS_FILE.write_text(json.dumps({
                "platforms": [n for n, v in self.platform_vars.items() if v.get()],
                "variations": self.var_variations.get(),
            }), encoding="utf-8")
        except Exception:
            pass

    def _on_close(self):
        self.stop_event.set()
        self.destroy()


def main():
    try:  # sharp text on high-DPI Windows screens
        import ctypes
        ctypes.windll.shcore.SetProcessDpiAwareness(1)
    except Exception:
        pass
    App().mainloop()
    os._exit(0)  # don't wait for requests that are still in flight


if __name__ == "__main__":
    main()
