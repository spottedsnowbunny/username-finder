---
tags: [project, tool, python]
aliases: [Username Finder, username checker]
---

# Username Finder

A desktop app that checks whether a username is free on 26 platforms at once. It runs on Python's standard library, so you don't need to `pip install` anything to use it.

## One-line install (like Spicetify)

Paste this into PowerShell to install and open the tool:

```powershell
irm https://raw.githubusercontent.com/spottedsnowbunny/username-finder/main/install.ps1 | iex
```

**What the line does:** it saves the app to `%LOCALAPPDATA%\UsernameFinder`, adds a `usernamefinder` command for any PowerShell window, puts a **Username Finder** shortcut on your desktop and in the Start menu, and opens the app.

After installing, you can run it with a name straight away: `usernamefinder coral -Variations`

**To remove it:**
```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\UsernameFinder\uninstall.ps1"
```

If the line shows a TLS or "could not create SSL/TLS secure channel" error on an older PC, run this first:
`[Net.ServicePointManager]::SecurityProtocol = 'Tls12'`

## Run it in PowerShell from this folder (no Python needed)

Open PowerShell in this folder. In File Explorer, Shift + right-click the folder and choose **Open PowerShell window here**, or `cd` to it. Then run:

```powershell
.\UsernameFinder.cmd coral
```

`UsernameFinder.cmd` runs `UsernameFinder.ps1` for you, so you don't need to change any PowerShell settings. You can also double-click it to get a prompt where you type names.

More examples:

```powershell
.\UsernameFinder.cmd coral coralhq                     # several names
.\UsernameFinder.cmd coral -Variations                 # also tries coral_, xcoral, coralhq...
.\UsernameFinder.cmd coral -Only Roblox,TikTok,Minecraft
.\UsernameFinder.cmd coral -Skip Instagram,Kick
.\UsernameFinder.cmd coral -AvailableOnly              # only show where it's free
.\UsernameFinder.cmd coral -Csv results.csv            # save results with profile links
.\UsernameFinder.cmd -List                             # show all platforms
```

In the interactive prompt, put `*` after a name (`coral*`) to also try variations. Type `/help` there to see every command.

### Find free names by pattern

Ask for a pattern and a platform, and it keeps trying random names until it finds that many free ones:

```powershell
usernamefinder -Generate 4l -On Minecraft -Count 25     # 25 free 4-letter Minecraft names
usernamefinder -Generate 5c -On Roblox -Count 50        # 50 free 5-character (letters/numbers) Roblox names
usernamefinder -Generate 4n -On GitHub                  # 4-number names (25 by default)
```

Inside Username Finder (open it from the shortcut, or type `usernamefinder` with no name), use `/find` so you never have to leave:

```
/find 4c minecraft          25 free 4-character Minecraft names
/find 5l roblox 50          50 free 5-letter Roblox names
```

Press **Esc** or **Ctrl+C** while a search runs to stop it early. You keep what it found and go straight back to the prompt. Other commands: `/check coral veil`, `/list`, `/forget`, `/clear`, `/help` and `/quit`. Pressing Enter on an empty line no longer closes the app.

| Pattern | Means |
|---|---|
| `3c` | 3 characters: letters and numbers |
| `4l` | 4 letters only |
| `5n` | 5 numbers only |

- **Fast mode.** Each search runs in three steps:
  1. **Scan.** Minecraft, Roblox and Lichess have official bulk lookups, so it checks many names per request: 10 on Minecraft, 200 on Roblox, 300 on Lichess. Every other platform spreads names across all of its lookup sites at once, with each site checking different names.
  2. **Confirm.** Names that look free get the full multi-source check together. Only names that pass are listed.
  3. **Remember.** Names found taken are saved for 30 days, so the next `/find` skips them. `/forget` (or `-NoCache`) turns that off.
- **Speed.** Each site runs as fast as it allows. Its speed climbs while it keeps answering and drops automatically when it replies "slow down" (HTTP 429), so you don't get blocked. In bursts, tests ran at about 2,500 names/sec on Lichess, 700/sec on Roblox and 170/sec on Minecraft. Mojang only allows about 600 requests per 10 minutes, so long Minecraft runs settle near 10 names/sec.
- If a bulk lookup keeps blocking, it switches to that platform's normal lookups. If everything blocks, it stops and tells you.
- Free names show up as they're confirmed, and the full list is copied to your clipboard at the end. A few "free" Minecraft names still can't be claimed, for example names with blocked words or names in their 37-day hold after a change.
- It stops after checking 20,000 names. Raise that with `-MaxChecks 100000`.
- Almost every short name (2-3 characters) is already taken on big platforms, so expect few or no results there. 4-5 characters works much better.
- **Discord can't be checked.** Discord only says whether a name is free while you're logged in, and having a script check names on your account breaks Discord's rules and can get it banned. `-On Discord` gives you random names marked **NOT CHECKED** to try yourself in Settings > My Account > Username.

To run the `.ps1` directly (`.\UsernameFinder.ps1 coral`), allow scripts once with:

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
Unblock-File .\UsernameFinder.ps1
```

## Run the window version

1. Install Python 3.9 or newer from python.org. On Windows, tick **"Add python.exe to PATH"** during setup.
2. Double-click `username_finder.py`, or run `python username_finder.py` in this folder.

## Make it a real .exe (Windows)

Double-click `build_exe.bat`. It installs PyInstaller and builds `dist\Username Finder.exe`. You can then pin that .exe to your taskbar like any other app.

## How to use it

- Type one name, or several separated by commas or spaces (for example `coral, coralclothing, veil`).
- Use **Try variations** to also check versions like `coral_`, `xcoral`, `thecoral`, `coralhq` and `coralofficial`.
- Use the checkboxes on the left to pick which platforms to check. The app remembers what you picked.
- Click a column header to sort, and use **Show** to filter, for example to see only Available results.
- Double-click a row to open that profile in your browser.
- **Recheck unclear** runs again on anything that was rate-limited or blocked.
- **Copy available** copies the free platform names to your clipboard. **Export CSV** saves every result.

## What the colours mean

| Status | Meaning |
|---|---|
| 🟢 Available | No account was found (or the site's own check says the name is free) |
| 🔴 Taken | An account with that name exists |
| 🟡 Unclear | The site blocked or rate-limited the check, so open it to look |
| ⚪ Not allowed | The name breaks that site's rules (length or characters) |

## How results are decided (PowerShell version)

Each platform is checked against up to 3 sources at once, such as the site's official "is this name free?" check, its own account lookup, its profile page, and outside lookup sites like PlayerDB and DecAPI. Each source's vote counts more or less depending on how reliable it is:

| Weight | Source |
|---|---|
| 3 | The site's official availability check or account database |
| 2 | The site's own API or real profile page |
| 1 | A backup or third-party lookup |

- **TAKEN**: the taken votes weigh as much as or more than the free votes (a tie counts as taken).
- **AVAILABLE**: no source found an account, and strong sources confirmed it (free weight of 3 or more).
- **LIKELY FREE**: it leans free, but the evidence is weaker. For example, only one profile page was checked, or one backup source disagreed.
- **UNCLEAR**: every source was blocked.

Extra safety checks:
- A profile page only counts as "taken" if the app really landed on that user's page, not on a login wall or the site's home page.
- Rate limits and server errors are retried once automatically.

Add `-ShowSources` to see how each source voted. Run `-SelfTest` to test every source on your own network: each one is checked against a well-known account and a random name, and the results are listed as OK, WRONG or blocked.

```powershell
usernamefinder coral -ShowSources
usernamefinder -SelfTest
```

## Platforms

**Official "is this free?" checks** (the most reliable): Roblox, Reddit, Twitch, Bluesky.

**Account lookups** (reliable, but a free result can still be a reserved, banned or cooling-down name): Minecraft, GitHub, GitLab, Chess.com, Lichess, Speedrun.com, Mastodon, Hacker News, Duolingo, YouTube, Steam, Telegram.

**Best effort** (these sites sometimes block automated checks, which shows up as Unclear): TikTok, Instagram, Kick, Tumblr, Linktree, SoundCloud, DeviantArt, Medium, Letterboxd, itch.io.

**Not included:** Discord, X/Twitter, Snapchat and Spotify. They only reveal whether a name exists after you log in.

## Adding a platform

Copy one of the `@platform(...)` blocks in `username_finder.py`. Set the name, category, profile URL and a name rule, then write a small check function that returns `AVAILABLE`, `TAKEN` or `UNKNOWN`. It shows up in the app automatically.

## Notes

- A free result only means no public account was found. The only way to make sure you get the name is to register it.
- Checking lots of names in one go can get you temporarily rate-limited. If that happens, wait a minute and use **Recheck unclear**.
