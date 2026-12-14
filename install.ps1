# ---------------------------------------------------------------------------
#  Username Finder - one-line installer
#
#  Paste this into PowerShell :
#     irm https://raw.githubusercontent.com/spottedsnowbunny/username-finder/main/install.ps1 | iex
#
#  What it does:
#    1. Saves Username Finder to %LOCALAPPDATA%\UsernameFinder
#    2. Adds a "usernamefinder" command you can type in any PowerShell window
#    3. Puts a "Username Finder" shortcut on your desktop and in the Start menu
#    4. Opens it
#  To remove it later:
#    powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\UsernameFinder\uninstall.ps1"
# ---------------------------------------------------------------------------
& {
    $ErrorActionPreference = 'Stop'
    $AppName = 'Username Finder'
    $Dir     = Join-Path $env:LOCALAPPDATA 'UsernameFinder'
    # Not called UsernameFinder.ps1 on purpose: with that name, typing "usernamefinder" in PowerShell
    # runs the .ps1 directly, which Windows blocks by default ("running scripts is disabled").
    # Named like this, the command always goes through usernamefinder.cmd instead.
    $Script  = Join-Path $Dir 'username-finder-app.ps1'
    $PsExe   = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $Utf8Bom = New-Object System.Text.UTF8Encoding $true

    Write-Host ''
    Write-Host '  Installing Username Finder...' -ForegroundColor Magenta
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null

    # ---- the app itself ----
    $appCode = @'
<#
.SYNOPSIS
    Username Finder - check if a username is free on 26 platforms, right in PowerShell.

.DESCRIPTION
    Works in Windows PowerShell 5.1 (built into Windows) and PowerShell 7. No installs needed.
    Run it with no name to get an interactive prompt.

.EXAMPLE
    .\UsernameFinder.ps1 coral
.EXAMPLE
    .\UsernameFinder.ps1 coral coralhq -Variations
.EXAMPLE
    .\UsernameFinder.ps1 coral -Only Roblox,TikTok,Minecraft
.EXAMPLE
    .\UsernameFinder.ps1 coral -AvailableOnly -Csv results.csv
.EXAMPLE
    .\UsernameFinder.ps1 coral -ShowSources
.EXAMPLE
    .\UsernameFinder.ps1 -SelfTest
.EXAMPLE
    .\UsernameFinder.ps1 -List
.EXAMPLE
    .\UsernameFinder.ps1 -Generate 4l -On Minecraft -Count 25
    Finds 25 free 4-letter Minecraft names. Patterns: 3c = 3 letters/numbers, 4l = 4 letters, 5n = 5 numbers.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]]$Name,
    [switch]$Variations,      # also try coral_, xcoral, thecoral, coralhq ...
    [string[]]$Only,          # only these platforms
    [string[]]$Skip,          # skip these platforms
    [switch]$AvailableOnly,   # only print free names
    [string]$Csv,             # save every result to this CSV file
    [switch]$List,            # list the platforms and exit
    [switch]$ShowSources,     # also print how each source voted
    [switch]$SelfTest,        # test every source against known accounts
    [string]$Generate,        # find free names: 3c = 3 letters/numbers, 4l = 4 letters, 5n = 5 numbers
    [Alias('On')][string]$Platform,   # where to look with -Generate, e.g. Minecraft
    [ValidateRange(1, 500)][int]$Count = 25,          # how many free names to find
    [ValidateRange(10, 50000)][int]$MaxChecks = 2000, # give up after checking this many names
    [int]$TimeoutSeconds = 12
)

# --------------------------------------------------------------------------- #
#  Setup
# --------------------------------------------------------------------------- #
try {
    [Net.ServicePointManager]::SecurityProtocol =
        [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {}
try { [Net.ServicePointManager]::DefaultConnectionLimit = 32 } catch {}
Add-Type -AssemblyName System.Net.Http

$UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'
$handler = New-Object System.Net.Http.HttpClientHandler
$handler.AllowAutoRedirect = $true
$handler.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
$Client = New-Object System.Net.Http.HttpClient($handler)
$Client.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)

$StatusOrder = @{ available = 0; likely = 1; taken = 2; unknown = 3; error = 4; invalid = 5 }
$StatusText  = @{ available = 'AVAILABLE'; likely = 'LIKELY FREE'; taken = 'TAKEN'; unknown = 'UNCLEAR'; error = 'ERROR'; invalid = 'NOT ALLOWED' }
$StatusColor = @{ available = 'Green'; likely = 'Cyan'; taken = 'Red'; unknown = 'Yellow'; error = 'Yellow'; invalid = 'DarkGray' }

# (not called R: that name is a built-in PowerShell alias for Invoke-History)
function New-Result([string]$Status, [string]$Detail) { @{ Status = $Status; Detail = $Detail } }

function Get-CodeResult {
    param([int]$Code, [int[]]$Avail = @(404), [int[]]$Taken = @(200))
    if ($Avail -contains $Code) { return New-Result 'available' 'No account found' }
    if ($Taken -contains $Code) { return New-Result 'taken' 'Account exists' }
    switch ($Code) {
        429     { return New-Result 'unknown' 'Rate limited, try again in a minute' }
        401     { return New-Result 'unknown' "Site blocked the check (HTTP $Code), open it to look" }
        403     { return New-Result 'unknown' "Site blocked the check (HTTP $Code), open it to look" }
        410     { return New-Result 'taken'   'Account closed or suspended (name usually not reusable)' }
        default { return New-Result 'unknown' "Unexpected response (HTTP $Code)" }
    }
}

# --------------------------------------------------------------------------- #
#  Platforms
#  Url = what we request, Profile = link for people, Rule = allowed names
# --------------------------------------------------------------------------- #
$Platforms = @(
    # ---- Social ----
    # Check 1 reads the account data inside the profile page.
    # (Don't look for the text "Couldn't find this account": it's on EVERY TikTok page.)
    # Check 2 asks TikTok's embed service, which only knows real accounts.
    @{ Name = 'TikTok'; Cat = 'Social'; Url = 'https://www.tiktok.com/@{u}'
       Rule = '(?!.*\.$)[A-Za-z0-9_.]{2,24}'; Hint = "2-24 letters, numbers, _ or . (can't end with .)"
       Check = { param($c, $b, $u)
           if ($b.ToLower().Contains('"uniqueid":"' + $u.ToLower() + '"')) { return New-Result 'taken' 'Account exists' }
           if ($b -match '"statusCode"\s*:\s*10221') { return New-Result 'available' 'No account found (name may still be reserved)' }
           if ($c -eq 404) { return New-Result 'available' 'No account found (name may still be reserved)' }
           if ($c -eq 403 -or $c -eq 429) { return Get-CodeResult $c }
           New-Result 'unknown' "TikTok didn't give a clear answer, open it to look" }
       Url2 = 'https://www.tiktok.com/oembed?url=https%3A%2F%2Fwww.tiktok.com%2F%40{u}'
       Check2 = { param($c, $b, $u)
           if ($c -eq 200 -and $b.Contains('"author_url"')) { return New-Result 'taken' 'Account exists' }
           if ($c -eq 400 -or $c -eq 404) { return New-Result 'available' 'No account found' }
           Get-CodeResult $c @() @() } }

    @{ Name = 'Instagram'; Cat = 'Social'
       Url = 'https://i.instagram.com/api/v1/users/web_profile_info/?username={u}'
       Profile = 'https://www.instagram.com/{u}/'; Headers = @{ 'X-IG-App-ID' = '936619743392459' }
       Rule = '(?!\.)(?!.*\.\.)(?!.*\.$)[A-Za-z0-9._]{1,30}'; Hint = '1-30 letters, numbers, _ or . (no .. or trailing .)'
       Check = { param($c, $b, $u)
           if ($c -eq 404) { return New-Result 'available' 'No account found' }
           if ($c -eq 200) {
               if ($b -match '"user"\s*:\s*\{') { return New-Result 'taken' 'Account exists' }
               return New-Result 'available' 'No account found' }
           Get-CodeResult $c @() @() }
       Url2 = 'https://www.instagram.com/{u}/'
       Check2 = { param($c, $b, $u)
           if ($c -eq 404) { return New-Result 'available' 'No account found' }
           if ($b.ToLower().Contains('"username":"' + $u.ToLower() + '"')) { return New-Result 'taken' 'Account exists' }
           Get-CodeResult $c @() @() } }

    @{ Name = 'YouTube'; Cat = 'Social'; Url = 'https://www.youtube.com/@{u}'
       Rule = '[A-Za-z0-9._-]{3,30}'; Hint = '3-30 letters, numbers, _ - or .'
       Check = { param($c, $b, $u) Get-CodeResult $c }
       Url2 = 'https://www.youtube.com/@{u}/about'
       Check2 = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'Reddit'; Cat = 'Social'
       Url = 'https://www.reddit.com/api/username_available.json?user={u}'; Profile = 'https://www.reddit.com/user/{u}'
       Rule = '[A-Za-z0-9_-]{3,20}'; Hint = '3-20 letters, numbers, _ or -'
       Check = { param($c, $b, $u)
           if ($c -eq 200 -and $b.Trim() -eq 'true')  { return New-Result 'available' 'Official check: free to register' }
           if ($c -eq 200 -and $b.Trim() -eq 'false') { return New-Result 'taken' 'Taken or reserved' }
           Get-CodeResult $c @() @() }
       Url2 = 'https://www.reddit.com/user/{u}/about.json'
       Check2 = { param($c, $b, $u)
           if ($c -eq 404) { return New-Result 'available' 'No account found' }
           if ($c -eq 200 -and $b.Contains('"name"')) { return New-Result 'taken' 'Account exists' }
           Get-CodeResult $c @() @() }
       Url3 = 'https://www.reddit.com/user/{u}/'
       Check3 = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'Bluesky'; Cat = 'Social'; Lower = $true
       Url = 'https://public.api.bsky.app/xrpc/com.atproto.identity.resolveHandle?handle={u}.bsky.social'
       Profile = 'https://bsky.app/profile/{u}.bsky.social'
       Rule = '[a-z0-9][a-z0-9-]{1,16}[a-z0-9]'; Hint = '3-18 letters, numbers or -'
       Check = { param($c, $b, $u)
           if ($c -eq 200 -and $b.Contains('"did"')) { return New-Result 'taken' "$u.bsky.social is registered" }
           if ($c -eq 400) { return New-Result 'available' "$u.bsky.social is not registered" }
           Get-CodeResult $c @() @() }
       Url2 = 'https://public.api.bsky.app/xrpc/app.bsky.actor.getProfile?actor={u}.bsky.social'
       Check2 = { param($c, $b, $u)
           if ($c -eq 200 -and $b.Contains('"did"')) { return New-Result 'taken' "$u.bsky.social is registered" }
           if ($c -eq 400) { return New-Result 'available' "$u.bsky.social is not registered" }
           Get-CodeResult $c @() @() }
       Url3 = 'https://bsky.social/xrpc/com.atproto.identity.resolveHandle?handle={u}.bsky.social'
       Check3 = { param($c, $b, $u)
           if ($c -eq 200 -and $b.Contains('"did"')) { return New-Result 'taken' "$u.bsky.social is registered" }
           if ($c -eq 400) { return New-Result 'available' "$u.bsky.social is not registered" }
           Get-CodeResult $c @() @() } }

    @{ Name = 'Mastodon'; Cat = 'Social'
       Url = 'https://mastodon.social/api/v1/accounts/lookup?acct={u}'; Profile = 'https://mastodon.social/@{u}'
       Rule = '[A-Za-z0-9_]{1,30}'; Hint = '1-30 letters, numbers or _'
       Check = { param($c, $b, $u)
           $r = Get-CodeResult $c
           if ($r.Status -ne 'unknown') { $r.Detail += ' on mastodon.social' }
           $r }
       Url2 = 'https://mastodon.social/@{u}'
       Check2 = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'Telegram'; Cat = 'Social'; Url = 'https://t.me/{u}'
       Rule = '[A-Za-z][A-Za-z0-9_]{3,31}'; Hint = '5-32 characters, starts with a letter'
       Check = { param($c, $b, $u)
           if ($c -eq 200) {
               if ($b.Contains('tgme_page_title')) { return New-Result 'taken' 'Public account or channel exists' }
               return New-Result 'available' 'No public account (could be private or a Fragment name)' }
           Get-CodeResult $c @() @() } }

    @{ Name = 'Tumblr'; Cat = 'Social'; Lower = $true; Url = 'https://www.tumblr.com/{u}'
       Rule = '[a-z0-9-]{1,32}'; Hint = '1-32 letters, numbers or -'
       Check = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'Linktree'; Cat = 'Social'; Url = 'https://linktr.ee/{u}'
       Rule = '[A-Za-z0-9_.]{3,30}'; Hint = '3-30 letters, numbers, _ or .'
       Check = { param($c, $b, $u) Get-CodeResult $c } }

    # ---- Gaming ----
    @{ Name = 'Roblox'; Cat = 'Gaming'
       Url = 'https://auth.roblox.com/v1/usernames/validate?request.username={u}&request.birthday=2000-01-01T00:00:00.000Z'
       Profile = 'https://www.roblox.com/user.aspx?username={u}'
       Rule = '(?=.{3,20}$)[A-Za-z0-9]+(?:_[A-Za-z0-9]+)?'; Hint = '3-20 letters/numbers, at most one _ (not at start or end)'
       Check = { param($c, $b, $u)
           if ($c -ne 200) { return Get-CodeResult $c @() @() }
           $j = $b | ConvertFrom-Json
           if ($j.code -eq 0) { return New-Result 'available' 'Official check: free to register' }
           if ($j.code -eq 1) { return New-Result 'taken' 'Already in use' }
           if ($j.message) { return New-Result 'invalid' $j.message }
           New-Result 'invalid' "Roblox won't allow this name" }
       Url2 = 'https://users.roblox.com/v1/usernames/users'; Method2 = 'POST'
       Body2 = '{"usernames":["{u}"],"excludeBannedUsers":false}'
       Check2 = { param($c, $b, $u)
           if ($c -eq 200 -and $b -match '"data"\s*:\s*\[\s*\]') { return New-Result 'available' 'No account found' }
           if ($c -eq 200 -and $b.Contains('"name"')) { return New-Result 'taken' 'Account exists' }
           Get-CodeResult $c @() @() }
       Url3 = 'https://www.roblox.com/user.aspx?username={u}'
       Check3 = { param($c, $b, $u, $f)
           if ($f -match '/users/\d+/profile') { return New-Result 'taken' 'Account exists' }
           if ($f -match 'request-error' -or $c -eq 404) { return New-Result 'available' 'No account found' }
           Get-CodeResult $c @() @() } }

    @{ Name = 'Minecraft'; Cat = 'Gaming'
       Url = 'https://api.mojang.com/users/profiles/minecraft/{u}'; Profile = 'https://namemc.com/profile/{u}'
       Rule = '[A-Za-z0-9_]{3,16}'; Hint = '3-16 letters, numbers or _'
       Check = { param($c, $b, $u)
           if ($c -eq 200 -and $b.Contains('"id"')) { return New-Result 'taken' 'Java account exists' }
           if ($c -eq 204 -or $c -eq 404) { return New-Result 'available' 'No Java account (could be on a name-change cooldown)' }
           Get-CodeResult $c @() @() }
       Url2 = 'https://api.minecraftservices.com/minecraft/profile/lookup/name/{u}'
       Check2 = { param($c, $b, $u)
           if ($c -eq 200 -and $b.Contains('"id"')) { return New-Result 'taken' 'Java account exists' }
           if ($c -eq 404) { return New-Result 'available' 'No Java account (could be on a name-change cooldown)' }
           Get-CodeResult $c @() @() }
       Url3 = 'https://playerdb.co/api/player/minecraft/{u}'
       Check3 = { param($c, $b, $u)
           if ($b.Contains('player.found')) { return New-Result 'taken' 'Java account exists' }
           if ($c -eq 400 -or $c -eq 404) { return New-Result 'available' 'No Java account' }
           Get-CodeResult $c @() @() } }

    # lookupType:ALL also finds banned and deleted accounts, whose names can't be reused
    @{ Name = 'Twitch'; Cat = 'Gaming'
       Url = 'https://gql.twitch.tv/gql'; Method = 'POST'; Profile = 'https://www.twitch.tv/{u}'
       Headers = @{ 'Client-Id' = 'kimne78kx3ncx6brgo4mv6wki5h1ko' }
       Body = '{"query":"query{user(login:\"{u}\",lookupType:ALL){id}}"}'
       Rule = '[A-Za-z0-9][A-Za-z0-9_]{3,24}'; Hint = '4-25 letters, numbers or _'
       Check = { param($c, $b, $u)
           if ($c -eq 200 -and $b -match '"user"\s*:\s*null') { return New-Result 'available' 'No account found (including banned ones)' }
           if ($c -eq 200 -and $b -match '"user"\s*:\s*\{') { return New-Result 'taken' 'Account exists' }
           Get-CodeResult $c @() @() }
       Url2 = 'https://passport.twitch.tv/usernames/{u}'
       Check2 = { param($c, $b, $u)
           if ($c -eq 204) { return New-Result 'available' 'Free to register' }
           if ($c -eq 200) { return New-Result 'taken' 'Taken' }
           Get-CodeResult $c @() @() }
       Url3 = 'https://decapi.me/twitch/id/{u}'
       Check3 = { param($c, $b, $u)
           if ($c -eq 200 -and $b.Trim() -match '^\d+$') { return New-Result 'taken' 'Account exists' }
           if ($c -eq 400 -or $c -eq 404 -or $b -match 'not found|Invalid Twitch username') { return New-Result 'available' 'No account found' }
           Get-CodeResult $c @() @() } }

    @{ Name = 'Kick'; Cat = 'Gaming'
       Url = 'https://kick.com/api/v2/channels/{u}'; Profile = 'https://kick.com/{u}'
       Headers = @{ 'Accept' = 'application/json' }
       Rule = '[A-Za-z0-9_]{3,25}'; Hint = '3-25 letters, numbers or _'
       Check = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'Steam'; Cat = 'Gaming'; Url = 'https://steamcommunity.com/id/{u}'
       Rule = '[A-Za-z0-9_-]{3,32}'; Hint = '3-32 letters, numbers, _ or -'
       Check = { param($c, $b, $u)
           if ($b.Contains('The specified profile could not be found')) { return New-Result 'available' 'Custom profile URL is free' }
           if ($c -eq 200) { return New-Result 'taken' 'Custom profile URL in use' }
           Get-CodeResult $c @() @() }
       Url2 = 'https://steamcommunity.com/id/{u}?xml=1'
       Check2 = { param($c, $b, $u)
           if ($b.Contains('<steamID64>')) { return New-Result 'taken' 'Custom profile URL in use' }
           if ($b.Contains('could not be found')) { return New-Result 'available' 'Custom profile URL is free' }
           Get-CodeResult $c @() @() } }

    @{ Name = 'Chess.com'; Cat = 'Gaming'; Lower = $true
       Url = 'https://api.chess.com/pub/player/{u}'; Profile = 'https://www.chess.com/member/{u}'
       Rule = '[A-Za-z0-9][A-Za-z0-9_-]{2,24}'; Hint = '3-25 letters, numbers, _ or -'
       Check = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'Lichess'; Cat = 'Gaming'
       Url = 'https://lichess.org/api/user/{u}'; Profile = 'https://lichess.org/@/{u}'
       Rule = '[A-Za-z0-9][A-Za-z0-9_-]{0,28}[A-Za-z0-9]'; Hint = '2-30 letters, numbers, _ or -'
       Check = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'Speedrun.com'; Cat = 'Gaming'
       Url = 'https://www.speedrun.com/api/v1/users?lookup={u}'; Profile = 'https://www.speedrun.com/users/{u}'
       Rule = '[A-Za-z0-9_.-]{2,30}'; Hint = '2-30 letters, numbers, _ - or .'
       Check = { param($c, $b, $u)
           if ($c -eq 200) {
               if ($b -match '"data"\s*:\s*\[\s*\]') { return New-Result 'available' 'No account found' }
               return New-Result 'taken' 'Account exists' }
           Get-CodeResult $c @() @() }
       Url2 = 'https://www.speedrun.com/api/v1/users/{u}'
       Check2 = { param($c, $b, $u) Get-CodeResult $c } }

    # ---- Creative ----
    @{ Name = 'SoundCloud'; Cat = 'Creative'; Lower = $true; Url = 'https://soundcloud.com/{u}'
       Rule = '[a-z0-9_-]{3,25}'; Hint = '3-25 letters, numbers, _ or -'
       Check = { param($c, $b, $u) Get-CodeResult $c }
       Url2 = 'https://soundcloud.com/oembed?format=json&url=https%3A%2F%2Fsoundcloud.com%2F{u}'
       Check2 = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'DeviantArt'; Cat = 'Creative'; Url = 'https://www.deviantart.com/{u}'
       Rule = '[A-Za-z0-9-]{3,20}'; Hint = '3-20 letters, numbers or -'
       Check = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'Medium'; Cat = 'Creative'; Url = 'https://medium.com/@{u}'
       Rule = '[A-Za-z0-9_.]{1,30}'; Hint = '1-30 letters, numbers, _ or .'
       Check = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'Letterboxd'; Cat = 'Creative'; Url = 'https://letterboxd.com/{u}/'
       Rule = '[A-Za-z0-9_]{2,15}'; Hint = '2-15 letters, numbers or _'
       Check = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'itch.io'; Cat = 'Creative'; Lower = $true; Url = 'https://itch.io/profile/{u}'
       Rule = '[A-Za-z0-9_-]{2,30}'; Hint = '2-30 letters, numbers, _ or -'
       Check = { param($c, $b, $u) Get-CodeResult $c } }

    # ---- Dev & other ----
    @{ Name = 'GitHub'; Cat = 'Dev & other'; Url = 'https://github.com/{u}'
       Rule = '(?!-)(?!.*--)[A-Za-z0-9-]{1,39}(?<!-)'; Hint = '1-39 letters, numbers or single -'
       Check = { param($c, $b, $u) Get-CodeResult $c }
       Url2 = 'https://api.github.com/users/{u}'; Headers2 = @{ 'Accept' = 'application/vnd.github+json' }
       Check2 = { param($c, $b, $u) Get-CodeResult $c }
       Url3 = 'https://github.com/{u}.keys'
       Check3 = { param($c, $b, $u) Get-CodeResult $c } }

    @{ Name = 'GitLab'; Cat = 'Dev & other'
       Url = 'https://gitlab.com/api/v4/users?username={u}'; Profile = 'https://gitlab.com/{u}'
       Rule = '[A-Za-z0-9][A-Za-z0-9_.-]{1,254}'; Hint = '2+ letters, numbers, _ - or .'
       Check = { param($c, $b, $u)
           if ($c -eq 200) {
               if ($b.Trim() -eq '[]') { return New-Result 'available' 'No account found' }
               return New-Result 'taken' 'Account exists' }
           Get-CodeResult $c @() @() } }

    @{ Name = 'Hacker News'; Cat = 'Dev & other'
       Url = 'https://hacker-news.firebaseio.com/v0/user/{u}.json'; Profile = 'https://news.ycombinator.com/user?id={u}'
       Rule = '[A-Za-z0-9_-]{2,15}'; Hint = '2-15 letters, numbers, _ or -'
       Check = { param($c, $b, $u)
           if ($c -eq 200) {
               if ($b.Trim() -eq 'null') { return New-Result 'available' 'No account found' }
               return New-Result 'taken' 'Account exists' }
           Get-CodeResult $c @() @() }
       Url2 = 'https://hn.algolia.com/api/v1/users/{u}'
       Check2 = { param($c, $b, $u)
           if ($c -eq 200 -and $b.Contains('"username"')) { return New-Result 'taken' 'Account exists' }
           if ($c -eq 404) { return New-Result 'available' 'No account found' }
           Get-CodeResult $c @() @() } }

    @{ Name = 'Duolingo'; Cat = 'Dev & other'
       Url = 'https://www.duolingo.com/2017-06-30/users?username={u}'; Profile = 'https://www.duolingo.com/profile/{u}'
       Rule = '[A-Za-z0-9_.-]{1,40}'; Hint = 'letters, numbers, _ - or .'
       Check = { param($c, $b, $u)
           if ($c -eq 200) {
               if ($b -match '"users"\s*:\s*\[\s*\]') { return New-Result 'available' 'No account found' }
               return New-Result 'taken' 'Account exists' }
           Get-CodeResult $c @() @() } }
)

# --------------------------------------------------------------------------- #
#  How much each source's vote counts, in order (Url, Url2, Url3)
#    3 = the site's own official "is this name free?" answer or account database
#    2 = the site's own API or real profile page
#    1 = backup or third-party lookup
#  A name is only AVAILABLE (verified) when nothing says taken and the free
#  votes add up to 3 or more. Weaker evidence shows as LIKELY FREE.
# --------------------------------------------------------------------------- #
$SourceWeights = @{
    'TikTok' = @(2, 2); 'Instagram' = @(2, 1); 'YouTube' = @(2, 1); 'Reddit' = @(3, 2, 1)
    'Bluesky' = @(3, 2, 2); 'Mastodon' = @(3, 1); 'Telegram' = @(1); 'Tumblr' = @(2); 'Linktree' = @(2)
    'Roblox' = @(3, 2, 1); 'Minecraft' = @(3, 2, 1); 'Twitch' = @(3, 2, 1); 'Kick' = @(2)
    'Steam' = @(2, 2); 'Chess.com' = @(3); 'Lichess' = @(3); 'Speedrun.com' = @(3, 2)
    'SoundCloud' = @(2, 2); 'DeviantArt' = @(2); 'Medium' = @(2); 'Letterboxd' = @(2); 'itch.io' = @(2)
    'GitHub' = @(2, 3, 1); 'GitLab' = @(3); 'Hacker News' = @(3, 1); 'Duolingo' = @(3)
}

# Sources that read a public profile page (numbered 1, 2, 3). A "taken" answer from
# these only counts if we really landed on that user's page - not a login wall,
# a cookie page or a redirect to the home page.
$PageSources = @{
    'YouTube' = @(1, 2); 'Mastodon' = @(2); 'Reddit' = @(3); 'Tumblr' = @(1); 'Linktree' = @(1)
    'Steam' = @(1); 'SoundCloud' = @(1); 'DeviantArt' = @(1); 'Medium' = @(1); 'Letterboxd' = @(1)
    'itch.io' = @(1); 'GitHub' = @(1)
}

# Well-known accounts used by -SelfTest (each should come back TAKEN)
$KnownAccounts = @{
    'TikTok' = 'tiktok'; 'Instagram' = 'instagram'; 'YouTube' = 'mrbeast'; 'Reddit' = 'spez'
    'Bluesky' = 'jay'; 'Mastodon' = 'Gargron'; 'Telegram' = 'durov'; 'Tumblr' = 'staff'; 'Linktree' = 'linktree'
    'Roblox' = 'builderman'; 'Minecraft' = 'Notch'; 'Twitch' = 'ninja'; 'Kick' = 'xqc'
    'Steam' = 'gabelogannewell'; 'Chess.com' = 'hikaru'; 'Lichess' = 'DrNykterstein'; 'Speedrun.com' = 'zfg'
    'SoundCloud' = 'skrillex'; 'DeviantArt' = 'spyed'; 'Medium' = 'ev'; 'Letterboxd' = 'dave'; 'itch.io' = 'leafo'
    'GitHub' = 'torvalds'; 'GitLab' = 'gitlab'; 'Hacker News' = 'pg'; 'Duolingo' = 'luis'
}

$VoteText = @{ available = 'free'; taken = 'taken'; unknown = 'blocked'; error = 'error'; invalid = 'not allowed' }
$RetryCodes = @(429, 500, 502, 503, 504)

# --------------------------------------------------------------------------- #
#  Checking
# --------------------------------------------------------------------------- #
function Get-ErrorText($err) {
    $e = $err.Exception
    while ($e.InnerException) { $e = $e.InnerException }
    if ($e -is [System.Threading.Tasks.TaskCanceledException] -or $e -is [TimeoutException]) { return 'timed out' }
    $e.Message
}

function Start-Request($chk, [string]$u) {
    # $chk = one source: Url, Headers, Method, Body
    $url = $chk.Url.Replace('{u}', [uri]::EscapeDataString($u))
    $method = if ($chk.Method -eq 'POST') { [System.Net.Http.HttpMethod]::Post } else { [System.Net.Http.HttpMethod]::Get }
    $req = New-Object System.Net.Http.HttpRequestMessage($method, $url)
    [void]$req.Headers.TryAddWithoutValidation('User-Agent', $UserAgent)
    [void]$req.Headers.TryAddWithoutValidation('Accept-Language', 'en-US,en;q=0.9')
    $accept = 'text/html,application/json;q=0.9,*/*;q=0.8'
    if ($chk.Headers) {
        foreach ($k in $chk.Headers.Keys) {
            if ($k -eq 'Accept') { $accept = $chk.Headers[$k] }
            else { [void]$req.Headers.TryAddWithoutValidation($k, $chk.Headers[$k]) }
        }
    }
    [void]$req.Headers.TryAddWithoutValidation('Accept', $accept)
    if ($chk.Body) {
        $req.Content = New-Object System.Net.Http.StringContent($chk.Body.Replace('{u}', $u), [System.Text.Encoding]::UTF8, 'application/json')
    }
    $Client.SendAsync($req)
}

function Confirm-PageResult($r, [string]$body, [string]$u, [string]$final) {
    # A page "taken" only counts if we really landed on that user's page
    if ($r.Status -ne 'taken') { return $r }
    $lu = $u.ToLower()
    if ($final -and -not $final.ToLower().Contains($lu)) {
        return New-Result 'unknown' 'Site redirected away from the profile, open it to look' }
    if (-not $body.ToLower().Contains($lu)) {
        return New-Result 'unknown' "Page didn't show that name, open it to look" }
    $r
}

function Complete-Request($job) {
    # returns a result, or $null when the network failed (so it can be retried)
    try {
        $resp = $job.Task.GetAwaiter().GetResult()
        $code = [int]$resp.StatusCode
        $body = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $final = $resp.RequestMessage.RequestUri.AbsoluteUri
        $resp.Dispose()
    } catch {
        $job.LastError = Get-ErrorText $_
        return $null
    }
    $job.Code = $code
    if ($null -eq $body) { $body = '' }
    try { $r = & $job.Chk.Check $code $body $job.U $final } catch { $r = $null }
    if (-not ($r -is [hashtable] -and $StatusOrder.ContainsKey($r.Status))) {
        return New-Result 'unknown' 'Site sent something unexpected, open it to look' }
    if ($job.IsPage) { $r = Confirm-PageResult $r $body $job.U $final }
    $r
}

function Merge-Results($jobs) {
    # Weighted vote. Sources that were blocked don't vote.
    #  - taken weight >= free weight (a tie counts as taken)  -> TAKEN
    #  - no taken votes and free weight >= 3                    -> AVAILABLE (verified)
    #  - anything else that leans free                          -> LIKELY FREE
    $jobs = @($jobs)
    foreach ($j in $jobs) { if ($j.Result.Status -eq 'invalid') { return $j.Result } }
    $t = 0; $f = 0; $tN = 0; $fN = 0; $firstTaken = $null; $firstFree = $null
    foreach ($j in $jobs) {
        if ($j.Result.Status -eq 'taken') {
            $t += $j.Weight; $tN++
            if ($null -eq $firstTaken) { $firstTaken = $j.Result }
        } elseif ($j.Result.Status -eq 'available') {
            $f += $j.Weight; $fN++
            if ($null -eq $firstFree) { $firstFree = $j.Result }
        }
    }
    $n = $jobs.Count
    if ($t + $f -eq 0) { return $jobs[0].Result }
    $silent = $n - $tN - $fN
    if ($tN -eq 0 -or $fN -eq 0) { $agree = "$($tN + $fN)/$n sources agree" } else { $agree = "$fN free vs $tN taken" }
    if ($silent -gt 0) { $agree += ", $silent blocked" }
    if ($t -ge $f) { return New-Result 'taken' ("$($firstTaken.Detail)  [$agree]") }
    if ($t -eq 0 -and $f -ge 3) { return New-Result 'available' ("$($firstFree.Detail)  [$agree]") }
    New-Result 'likely' ("$($firstFree.Detail)  [$agree, not fully confirmed]")
}

function New-Entry($p, [string]$Username) {
    # Sets up every source for one platform + name and starts the requests
    $u = if ($p.Lower) { $Username.ToLower() } else { $Username }
    $profileTemplate = if ($p.Profile) { $p.Profile } else { $p.Url }
    $row = [pscustomobject]@{
        Username = $Username; Platform = $p.Name; Category = $p.Cat
        Status = ''; Details = ''; Sources = ''; Url = $profileTemplate.Replace('{u}', [uri]::EscapeDataString($u))
    }
    $entry = [pscustomobject]@{ P = $p; Row = $row; Jobs = @() }
    if ($p.Rule -and -not ($u -cmatch "^(?:$($p.Rule))$")) {
        $row.Status = 'invalid'; $row.Details = $p.Hint
        return $entry
    }
    $weights = $SourceWeights[$p.Name]
    $pages = $PageSources[$p.Name]
    $i = 0
    foreach ($n in @('', '2', '3', '4')) {
        if (-not $p["Url$n"]) { continue }
        $chk = @{ Url = $p["Url$n"]; Check = $p["Check$n"]; Headers = $p["Headers$n"]; Method = $p["Method$n"]; Body = $p["Body$n"] }
        $w = 1
        if ($weights -and $weights.Count -gt $i) { $w = $weights[$i] } elseif ($i -eq 0) { $w = 2 }
        $entry.Jobs += [pscustomobject]@{
            Chk = $chk; U = $u; Weight = $w; IsPage = ($pages -contains ($i + 1))
            Task = (Start-Request $chk $u); LastError = ''; Code = 0; Result = $null
        }
        $i++
    }
    $entry
}

function Resolve-Entries($entries) {
    # Waits for every source of every entry (all running at the same time),
    # retries network failures and rate limits once, then votes.
    $entries = @($entries)
    $jobs = @()
    foreach ($e in $entries) { $jobs += $e.Jobs }
    for ($attempt = 1; $attempt -le 2 -and $jobs.Count -gt 0; $attempt++) {
        $again = @()
        foreach ($job in $jobs) {
            $r = Complete-Request $job
            if ($null -eq $r) {
                if ($attempt -eq 1) { $again += $job; continue }
                $r = New-Result 'error' ("Network error: " + $job.LastError)
            } elseif ($attempt -eq 1 -and $r.Status -eq 'unknown' -and $RetryCodes -contains $job.Code) {
                $again += $job; continue
            }
            $job.Result = $r
        }
        if ($again.Count -gt 0) {
            Start-Sleep -Milliseconds 1200
            foreach ($job in $again) { $job.Code = 0; $job.Task = Start-Request $job.Chk $job.U }
        }
        $jobs = $again
    }
    foreach ($e in $entries) {
        if ($e.Jobs.Count -gt 0) {
            $m = Merge-Results $e.Jobs
            $e.Row.Status = $m.Status; $e.Row.Details = $m.Detail
            $parts = @()
            for ($k = 0; $k -lt $e.Jobs.Count; $k++) { $parts += "#$($k + 1) $($VoteText[$e.Jobs[$k].Result.Status])" }
            $e.Row.Sources = $parts -join ' | '
        }
        $e.Row
    }
}

function Test-Username([string]$Username, $Plats) {
    $entries = @(foreach ($p in $Plats) { New-Entry $p $Username })
    Resolve-Entries $entries
}

function Invoke-SelfTest {
    $chars = 'abcdefghijklmnopqrstuvwxyz0123456789'
    $rand = 'q' + (-join (1..11 | ForEach-Object { $chars[(Get-Random -Maximum 36)] }))
    Write-Host ''
    Write-Host '  SELF-TEST' -ForegroundColor Magenta
    Write-Host "  Every source should say TAKEN for a well-known account and FREE for '$rand'." -ForegroundColor DarkGray
    Write-Host '  Running...' -ForegroundColor DarkGray
    $pairs = @()
    foreach ($p in $Plats) {
        $known = $KnownAccounts[$p.Name]
        if (-not $known) { continue }
        $pairs += [pscustomobject]@{ P = $p; Known = $known; KE = (New-Entry $p $known); RE = (New-Entry $p $rand) }
    }
    $all = @(); foreach ($x in $pairs) { $all += $x.KE; $all += $x.RE }
    [void](Resolve-Entries $all)

    $ok = 0; $wrong = 0; $blocked = 0
    Write-Host ''
    Write-Host ('  ' + 'PLATFORM'.PadRight(14) + 'SOURCE'.PadRight(10) + 'KNOWN ACCT'.PadRight(13) + 'RANDOM NAME'.PadRight(14) + 'RESULT') -ForegroundColor DarkGray
    foreach ($x in $pairs) {
        for ($i = 0; $i -lt $x.KE.Jobs.Count; $i++) {
            $kr = $x.KE.Jobs[$i].Result.Status; $rr = $x.RE.Jobs[$i].Result.Status
            if ($kr -eq 'available' -or $rr -eq 'taken') { $res = 'WRONG'; $col = 'Red'; $wrong++ }
            elseif ($kr -eq 'taken' -and $rr -eq 'available') { $res = 'OK'; $col = 'Green'; $ok++ }
            else { $res = 'blocked (no vote)'; $col = 'Yellow'; $blocked++ }
            $label = if ($i -eq 0) { $x.P.Name } else { '' }
            Write-Host ('  ' + $label.PadRight(14) + ("#$($i + 1) (x$($x.KE.Jobs[$i].Weight))").PadRight(10) + $VoteText[$kr].PadRight(13) + $VoteText[$rr].PadRight(14)) -NoNewline
            Write-Host $res -ForegroundColor $col
        }
        $kv = $StatusText[$x.KE.Row.Status]; $rv = $StatusText[$x.RE.Row.Status]
        $good = ($x.KE.Row.Status -eq 'taken') -and (@('available', 'likely') -contains $x.RE.Row.Status)
        Write-Host ('  ' + ''.PadRight(14) + 'final'.PadRight(10) + $kv.PadRight(13) + $rv.PadRight(14)) -ForegroundColor DarkGray -NoNewline
        if ($good) { Write-Host 'correct' -ForegroundColor DarkGray } else { Write-Host 'CHECK THIS ONE' -ForegroundColor Yellow }
    }
    Write-Host ''
    Write-Host "  $ok sources correct, $wrong wrong, $blocked blocked on this network." -ForegroundColor White
    if ($wrong -gt 0) { Write-Host '  A WRONG source means that site changed how it works. Report it so the check can be fixed.' -ForegroundColor Yellow }
}

# --------------------------------------------------------------------------- #
#  Output
# --------------------------------------------------------------------------- #
function Show-Results($Username, $Rows, $Seconds) {
    $Rows = @($Rows)
    foreach ($r in $Rows) {
        if (-not $r.Status -or -not $StatusOrder.ContainsKey($r.Status)) {
            $r.Status = 'error'; if (-not $r.Details) { $r.Details = 'Something went wrong with this check' } }
    }
    $verified = @($Rows | Where-Object { $_.Status -eq 'available' }).Count
    $likely   = @($Rows | Where-Object { $_.Status -eq 'likely' }).Count
    Write-Host ''
    Write-Host ('  ' + $Username) -ForegroundColor White -NoNewline
    Write-Host ("   available on $verified of $($Rows.Count)") -ForegroundColor Green -NoNewline
    if ($likely -gt 0) { Write-Host ("  +$likely likely") -ForegroundColor Cyan -NoNewline }
    Write-Host ("   ({0:N1}s)" -f $Seconds) -ForegroundColor DarkGray
    Write-Host ('  ' + ('-' * 76)) -ForegroundColor DarkGray
    $sorted = $Rows | Sort-Object @{ Expression = { $StatusOrder[$_.Status] } }, Platform
    foreach ($r in $sorted) {
        if ($AvailableOnly -and @('available', 'likely') -notcontains $r.Status) { continue }
        Write-Host ('  ' + $StatusText[$r.Status].PadRight(13)) -ForegroundColor $StatusColor[$r.Status] -NoNewline
        Write-Host ($r.Platform.PadRight(14)) -ForegroundColor White -NoNewline
        Write-Host $r.Details -ForegroundColor Gray
        if ($ShowSources -and $r.Sources) { Write-Host ('  ' + ''.PadRight(27) + $r.Sources) -ForegroundColor DarkGray }
    }
    if ($AvailableOnly -and ($verified + $likely) -eq 0) { Write-Host '  (not free anywhere)' -ForegroundColor DarkGray }
}

function Get-NameList([string[]]$Raw) {
    $seen = @{}
    foreach ($part in ($Raw -split '[\s,;]+')) {
        $n = $part.Trim().TrimStart('@')
        if ($n -and -not $seen.ContainsKey($n.ToLower())) { $seen[$n.ToLower()] = $true; $n }
    }
}

function Get-Variations([string]$n) {
    $n, "${n}_", "${n}x", "x$n", "the$n", "its$n", "real$n", "${n}hq", "${n}tv", "${n}official", "${n}1", "${n}_x"
}

function Invoke-Search([string[]]$RawNames) {
    $names = @(Get-NameList $RawNames)
    if ($Variations) { $names = @(Get-NameList ($names | ForEach-Object { Get-Variations $_ })) }
    if ($names.Count -eq 0) { return }

    Write-Host ''
    Write-Host ("  Checking $($names.Count) name(s) on $($Plats.Count) platforms...") -ForegroundColor DarkGray
    $all = @()
    $i = 0
    foreach ($n in $names) {
        $i++
        Write-Progress -Activity 'Username Finder' -Status "Checking $n ($i of $($names.Count))" -PercentComplete ([int](100 * ($i - 1) / $names.Count))
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $rows = @(Test-Username $n $Plats)
        $sw.Stop()
        Show-Results $n $rows $sw.Elapsed.TotalSeconds
        $all += $rows
    }
    Write-Progress -Activity 'Username Finder' -Completed

    if ($names.Count -gt 1) {
        $best = $all | Where-Object { @('available', 'likely') -contains $_.Status } | Group-Object Username |
                Sort-Object Count -Descending | Select-Object -First 3
        if ($best) {
            Write-Host ''
            Write-Host '  Most free: ' -ForegroundColor Green -NoNewline
            Write-Host (($best | ForEach-Object { "$($_.Name) ($($_.Count))" }) -join '   ') -ForegroundColor White
        }
    }
    $script:AllResults += $all
}

# --------------------------------------------------------------------------- #
#  Generate: find free names that fit a pattern (3c, 4l, 5n ...)
# --------------------------------------------------------------------------- #
$PatternSets  = @{ c = 'abcdefghijklmnopqrstuvwxyz0123456789'; l = 'abcdefghijklmnopqrstuvwxyz'; n = '0123456789' }
$PatternWords = @{ c = 'letters/numbers'; l = 'letters'; n = 'numbers' }
$PlatformAliases = @{
    mc = 'Minecraft'; yt = 'YouTube'; ig = 'Instagram'; insta = 'Instagram'; tt = 'TikTok'; gh = 'GitHub'
    rbx = 'Roblox'; chess = 'Chess.com'; itch = 'itch.io'; hn = 'Hacker News'; sc = 'SoundCloud'; dc = 'Discord'
}
$Rng = New-Object System.Random

function Resolve-PlatformName([string]$text) {
    $t = $text.Trim()
    if ($PlatformAliases.ContainsKey($t.ToLower())) { $t = $PlatformAliases[$t.ToLower()] }
    if ($t -eq 'Discord') { return 'Discord' }
    $plain = ($t -replace '[^A-Za-z0-9]', '').ToLower()
    foreach ($p in $Platforms) {
        if (($p.Name -replace '[^A-Za-z0-9]', '').ToLower() -eq $plain) { return $p.Name }
    }
    return $null
}

# Hands out random names of one length/charset, never the same one twice
function New-NamePool([int]$Length, [string]$Chars) {
    $space = [math]::Pow($Chars.Length, $Length)
    $pool = @{ Length = $Length; Chars = $Chars; Space = $space; Seen = @{}; List = $null; Next = 0 }
    if ($space -le 120000) {
        # small enough to list every name, then shuffle
        $list = New-Object 'System.Collections.Generic.List[string]'
        $sb = New-Object System.Text.StringBuilder
        for ($i = 0; $i -lt $space; $i++) {
            [void]$sb.Clear(); $v = $i
            for ($k = 0; $k -lt $Length; $k++) { [void]$sb.Insert(0, $Chars[$v % $Chars.Length]); $v = [math]::Floor($v / $Chars.Length) }
            $list.Add($sb.ToString())
        }
        for ($i = $list.Count - 1; $i -gt 0; $i--) { $j = $Rng.Next($i + 1); $tmp = $list[$i]; $list[$i] = $list[$j]; $list[$j] = $tmp }
        $pool.List = $list
    }
    $pool
}

function Get-PoolName($pool) {
    if ($pool.List) {
        if ($pool.Next -ge $pool.List.Count) { return $null }
        $n = $pool.List[$pool.Next]; $pool.Next = $pool.Next + 1
        return $n
    }
    if ($pool.Seen.Count -ge $pool.Space) { return $null }
    do {
        $n = -join (1..$pool.Length | ForEach-Object { $pool.Chars[$Rng.Next($pool.Chars.Length)] })
    } while ($pool.Seen.ContainsKey($n))
    $pool.Seen[$n] = $true
    $n
}

# Asks Mojang about up to 10 names at once. Returns @{ name = $true } for names that HAVE an
# account, or $null if Mojang didn't answer (rate limit / outage).
function Test-MinecraftBatch([string[]]$names) {
    $body = '[' + (($names | ForEach-Object { '"' + $_ + '"' }) -join ',') + ']'
    foreach ($url in 'https://api.minecraftservices.com/minecraft/profile/lookup/bulk/byname', 'https://api.mojang.com/profiles/minecraft') {
        try {
            $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Post, $url)
            [void]$req.Headers.TryAddWithoutValidation('User-Agent', $UserAgent)
            $req.Content = New-Object System.Net.Http.StringContent($body, [System.Text.Encoding]::UTF8, 'application/json')
            $resp = $Client.SendAsync($req).GetAwaiter().GetResult()
            $code = [int]$resp.StatusCode
            $text = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            $resp.Dispose()
            if ($code -eq 429) { return $null }
            if ($code -ne 200) { continue }
            $taken = @{}
            $profiles = $text | ConvertFrom-Json   # (kept in a variable: PS 5.1 hands a JSON list back as one object)
            foreach ($prof in $profiles) { if ($prof.name) { $taken[$prof.name.ToLower()] = $true } }
            return $taken
        } catch { }
    }
    return $null
}

function Write-NameGrid([string[]]$names, $color) {
    $w = ($names | Measure-Object -Property Length -Maximum).Maximum + 4
    $perRow = [math]::Max(1, [math]::Floor(72 / $w))
    for ($i = 0; $i -lt $names.Count; $i += $perRow) {
        $row = $names[$i..([math]::Min($i + $perRow, $names.Count) - 1)]
        Write-Host ('  ' + (($row | ForEach-Object { $_.PadRight($w) }) -join '')) -ForegroundColor $color
    }
}

# Esc or Ctrl+C stops a /find search and goes back to the prompt (instead of closing the app)
function Test-StopKey {
    try {
        while ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            if ($k.Key -eq [ConsoleKey]::Escape) { return $true }
            if ($k.Key -eq [ConsoleKey]::C -and ($k.Modifiers -band [ConsoleModifiers]::Control)) { return $true }
        }
    } catch { }
    return $false
}

# Waits, but returns $true early if you press Esc / Ctrl+C
function Wait-OrStop([int]$Milliseconds) {
    $until = (Get-Date).AddMilliseconds($Milliseconds)
    while ((Get-Date) -lt $until) {
        if (Test-StopKey) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

function Invoke-Generate([string]$Pattern, [string]$Where, [int]$Want) {
    $Want = [math]::Max(1, [math]::Min(500, $Want))
    # Ctrl+C becomes a normal key press while searching, so it can stop just the search
    $oldCtrlC = $null
    try { $oldCtrlC = [Console]::TreatControlCAsInput; [Console]::TreatControlCAsInput = $true } catch { }
    try { Invoke-GenerateCore $Pattern $Where $Want }
    finally { if ($null -ne $oldCtrlC) { try { [Console]::TreatControlCAsInput = $oldCtrlC } catch { } } }
}

function Invoke-GenerateCore([string]$Pattern, [string]$Where, [int]$Want) {
    if ($Pattern -notmatch '^(\d{1,2})([clnCLN])$') {
        Write-Warning "Pattern should look like 3c (3 letters/numbers), 4l (4 letters) or 5n (5 numbers)."
        return
    }
    $len = [int]$Matches[1]; $kind = $Matches[2].ToLower()
    $chars = $PatternSets[$kind]
    $label = "$len-character ($($PatternWords[$kind]))"
    if ($kind -eq 'l') { $label = "$len-letter" } elseif ($kind -eq 'n') { $label = "$len-number" }

    if (-not $Where) { Write-Warning "Say which platform, e.g.  -Generate $Pattern -On Minecraft"; return }
    $platName = Resolve-PlatformName $Where
    if (-not $platName) { Write-Warning "Unknown platform '$Where'. Use -List to see them."; return }

    # ---- Discord: can't be checked ----
    if ($platName -eq 'Discord') {
        Write-Host ''
        Write-Host '  Discord names can''t be checked.' -ForegroundColor Yellow
        Write-Host '  Discord only tells you if a name is free while you''re logged in, and making a script check names' -ForegroundColor DarkGray
        Write-Host '  on your account breaks Discord''s rules (it can get the account banned). So these are NOT checked:' -ForegroundColor DarkGray
        Write-Host '  paste them into Discord > Settings > My Account > Username to see which ones are free.' -ForegroundColor DarkGray
        if ($len -lt 2 -or $len -gt 32) { Write-Warning 'Discord usernames are 2-32 characters.'; return }
        $pool = New-NamePool $len $chars
        $list = @(for ($i = 0; $i -lt $Want; $i++) { $n = Get-PoolName $pool; if ($null -eq $n) { break }; $n })
        Write-Host ''
        Write-Host "  $($list.Count) random $label names (NOT CHECKED)" -ForegroundColor White
        Write-NameGrid $list 'Gray'
        try { Set-Clipboard -Value ($list -join "`r`n"); Write-Host '  Copied to your clipboard.' -ForegroundColor DarkGray } catch { }
        return
    }

    $plat = $Platforms | Where-Object { $_.Name -eq $platName } | Select-Object -First 1
    $sample = -join (1..$len | ForEach-Object { $chars[0] })
    $u = if ($plat.Lower) { $sample.ToLower() } else { $sample }
    if ($plat.Rule -and -not ($u -cmatch "^(?:$($plat.Rule))$")) {
        Write-Warning "$($plat.Name) doesn't allow $label names: $($plat.Hint)"
        return
    }

    $pool = New-NamePool $len $chars
    $limit = [math]::Min($MaxChecks, $pool.Space)
    Write-Host ''
    Write-Host "  Looking for $Want free $label names on $($plat.Name)..." -ForegroundColor Magenta
    if ($pool.Space -le 50000 -and $len -le 3) {
        Write-Host "  Heads up: almost every short name like this is already taken, so this may find few or none." -ForegroundColor DarkGray
    }
    Write-Host "  Press Esc or Ctrl+C to stop early (you'll keep what it found). Stops by itself after $limit checks." -ForegroundColor DarkGray
    Write-Host ''

    $free = New-Object 'System.Collections.Generic.List[string]'
    $likely = New-Object 'System.Collections.Generic.List[string]'
    $checked = 0; $unclearStreak = 0; $blocked = $false; $stopped = $false
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    $found = {
        param($row)
        $script:AllResults += $row
        if ($row.Status -eq 'available') {
            $free.Add($row.Username)
            Write-Host ("  {0,3}. {1}" -f $free.Count, $row.Username) -ForegroundColor Green
        } elseif ($row.Status -eq 'likely') {
            $likely.Add($row.Username)
        }
    }

    while ($free.Count -lt $Want -and $checked -lt $limit -and -not $blocked) {
        if (Test-StopKey) { $stopped = $true; break }
        Write-Progress -Activity "Finding $label names on $($plat.Name)" -Status "Checked $checked, found $($free.Count) of $Want" -PercentComplete ([int](100 * $free.Count / $Want))

        if ($plat.Name -eq 'Minecraft') {
            # fast path: 10 names per question to Mojang, then confirm the free ones properly
            $batch = @(for ($i = 0; $i -lt 10 -and $checked + $i -lt $limit; $i++) { $n = Get-PoolName $pool; if ($null -eq $n) { break }; $n })
            if ($batch.Count -eq 0) { break }
            $taken = Test-MinecraftBatch $batch
            if ($null -eq $taken) {
                $unclearStreak++
                if ($unclearStreak -ge 6) { $blocked = $true; break }
                if (Wait-OrStop (5000 * $unclearStreak)) { $stopped = $true; break }   # Mojang said slow down
                continue
            }
            $unclearStreak = 0
            $checked += $batch.Count
            $maybe = @($batch | Where-Object { -not $taken.ContainsKey($_.ToLower()) })
            if ($maybe.Count) {
                $entries = @(foreach ($n in $maybe) { New-Entry $plat $n })
                foreach ($row in (Resolve-Entries $entries)) { & $found $row; if ($free.Count -ge $Want) { break } }
            }
            if (Wait-OrStop 400) { $stopped = $true; break }
        } else {
            # any other platform: its normal checks, a few names at a time
            $batch = @(for ($i = 0; $i -lt 6 -and $checked + $i -lt $limit; $i++) { $n = Get-PoolName $pool; if ($null -eq $n) { break }; $n })
            if ($batch.Count -eq 0) { break }
            $entries = @(foreach ($n in $batch) { New-Entry $plat $n })
            foreach ($row in (Resolve-Entries $entries)) {
                $checked++
                if (@('unknown', 'error') -contains $row.Status) { $unclearStreak++ } else { $unclearStreak = 0 }
                & $found $row
                if ($free.Count -ge $Want) { break }
            }
            if ($unclearStreak -ge 24) { $blocked = $true; break }
            if (Wait-OrStop 800) { $stopped = $true; break }
        }
    }
    Write-Progress -Activity 'Username Finder' -Completed
    $sw.Stop()

    Write-Host ''
    if ($stopped) { Write-Host '  Stopped.' -ForegroundColor Yellow }
    if ($free.Count) {
        Write-Host ("  {0} free {1} names on {2}  (checked {3} in {4:N0}s)" -f $free.Count, $label, $plat.Name, $checked, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
        Write-Host ('  ' + ('-' * 76)) -ForegroundColor DarkGray
        Write-NameGrid @($free) 'White'
        try { Set-Clipboard -Value (@($free) -join "`r`n"); Write-Host '  Copied the list to your clipboard.' -ForegroundColor DarkGray } catch { }
    } else {
        Write-Host ("  No free {0} names found on {1} after checking {2}." -f $label, $plat.Name, $checked) -ForegroundColor Yellow
    }
    if ($likely.Count) {
        Write-Host ''
        Write-Host '  Likely free too (not fully confirmed):' -ForegroundColor Cyan
        Write-NameGrid @($likely) 'Cyan'
    }
    if ($blocked) {
        Write-Host ''
        Write-Host "  Stopped early: $($plat.Name) started blocking checks. Wait a few minutes and try again." -ForegroundColor Yellow
    } elseif (-not $stopped -and $free.Count -lt $Want -and $checked -ge $limit) {
        Write-Host ''
        Write-Host "  Stopped after $checked checks. Try a longer pattern, or raise the limit with -MaxChecks 10000." -ForegroundColor DarkGray
    }
    if ($plat.Name -eq 'Minecraft' -and $free.Count) {
        Write-Host '  Note: a few "free" Minecraft names still can''t be claimed (blocked words or a name on its 37-day hold).' -ForegroundColor DarkGray
    }
}

# --------------------------------------------------------------------------- #
#  Main
# --------------------------------------------------------------------------- #
if ($List) {
    $Platforms | ForEach-Object { [pscustomobject]@{ Platform = $_.Name; Category = $_.Cat } } |
        Format-Table -AutoSize
    return
}

$Plats = $Platforms
if ($Only) {
    $want = @($Only -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $Plats = @($Platforms | Where-Object { $want -contains $_.Name })
    $unknownNames = @($want | Where-Object { $Platforms.Name -notcontains $_ })
    if ($unknownNames) { Write-Warning ("Unknown platform(s): " + ($unknownNames -join ', ') + ". Use -List to see them.") }
}
if ($Skip) {
    $skipList = @($Skip -split ',' | ForEach-Object { $_.Trim() })
    $Plats = @($Plats | Where-Object { $skipList -notcontains $_.Name })
}
if ($Plats.Count -eq 0) { Write-Warning 'No platforms selected.'; return }

$script:AllResults = @()

if ($SelfTest) {
    Invoke-SelfTest
} elseif ($Generate) {
    Invoke-Generate $Generate $Platform $Count
} elseif ($Name) {
    Invoke-Search $Name
} else {
    # interactive mode (also used when double-clicked)
    try { $Host.UI.RawUI.WindowTitle = 'Username Finder' } catch {}

    function Show-Banner {
        $banner = @(
            '   _   _ ___ ___ ___ _  _   _   __  __ ___ ',
            '  | | | / __| __| _ \ \| | /_\ |  \/  | __|',
            '  | |_| \__ \ _||   / .` |/ _ \| |\/| | _| ',
            '   \___/|___/___|_|_\_|\_/_/ \_\_|  |_|___|'
        )
        Write-Host ''
        foreach ($b in $banner) { Write-Host $b -ForegroundColor Magenta }
        Write-Host '                F  I  N  D  E  R' -ForegroundColor White
        Write-Host ''
        Write-Host "  Type names to check them on $($Plats.Count) platforms, or a command. Type /help to see everything." -ForegroundColor DarkGray
    }

    function Show-Help {
        Write-Host ''
        Write-Host '  CHECK NAMES' -ForegroundColor Magenta
        Write-Host '    coral                     check a name on every platform'
        Write-Host '    coral, veil, kason        check several names'
        Write-Host '    coral*                    also try variations (coral_, xcoral, coralhq...)'
        Write-Host ''
        Write-Host '  FIND FREE NAMES' -ForegroundColor Magenta
        Write-Host '    /find 4c minecraft        25 free 4-character names on Minecraft'
        Write-Host '    /find 5l roblox 50        50 free 5-letter names on Roblox'
        Write-Host '    /find 4n github 10        10 free 4-number names on GitHub'
        Write-Host '      c = letters and numbers   l = letters only   n = numbers only' -ForegroundColor DarkGray
        Write-Host '      Press Esc or Ctrl+C to stop a search. You stay in Username Finder.' -ForegroundColor DarkGray
        Write-Host ''
        Write-Host '  OTHER' -ForegroundColor Magenta
        Write-Host '    /list                     show every platform'
        Write-Host '    /clear                    clear the screen'
        Write-Host '    /help                     show this'
        Write-Host '    /quit                     close Username Finder'
        Write-Host ''
        Write-Host '  AVAILABLE = confirmed by strong sources.  LIKELY FREE = leans free, not fully confirmed.' -ForegroundColor DarkGray
    }

    Show-Banner
    $quit = $false
    while (-not $quit) {
        Write-Host ''
        $line = Read-Host '  Username'
        if ($null -eq $line) { break }   # input closed
        $line = ($line -replace '[\x00-\x1F]', '').Trim()
        if (-not $line) { continue }      # an empty line no longer closes the app

        if ($line.StartsWith('/')) {
            $parts = @($line.Substring(1).Trim() -split '\s+' | Where-Object { $_ })
            $cmd = ''
            if ($parts.Count) { $cmd = $parts[0].ToLower() }
            switch ($cmd) {
                { $_ -in 'find', 'f', 'gen', 'generate' } {
                    if ($parts.Count -lt 3) {
                        Write-Host '  Usage: /find <pattern> <platform> [how many]    e.g.  /find 4c minecraft 25' -ForegroundColor Yellow
                        break
                    }
                    $want = 25
                    $last = $parts.Count - 1
                    if ($parts.Count -ge 4 -and $parts[$last] -match '^\d{1,3}$') { $want = [int]$parts[$last]; $last-- }
                    $where = ($parts[2..$last]) -join ' '
                    Invoke-Generate $parts[1] $where $want
                }
                { $_ -in 'check', 'c' } {
                    if ($parts.Count -lt 2) { Write-Host '  Usage: /check coral veil' -ForegroundColor Yellow; break }
                    Invoke-Search ($parts[1..($parts.Count - 1)])
                }
                { $_ -in 'list', 'platforms' } {
                    $Platforms | ForEach-Object { [pscustomobject]@{ Platform = $_.Name; Category = $_.Cat } } | Format-Table -AutoSize | Out-Host
                    Write-Host '  Discord is also accepted by /find, but its names can''t be checked (see /help).' -ForegroundColor DarkGray
                }
                { $_ -in 'help', '?', 'h' } { Show-Help }
                { $_ -in 'clear', 'cls' } { Clear-Host; Show-Banner }
                { $_ -in 'quit', 'exit', 'q' } { $quit = $true }
                default { Write-Host "  Unknown command '/$cmd'. Type /help to see the commands." -ForegroundColor Yellow }
            }
            continue
        }

        # the old way still works too: "4l minecraft 25"
        if ($line -match '^(\d{1,2}[clnCLN])\s+(.+?)(?:\s+(\d{1,3}))?$') {
            $want = 25
            if ($Matches[3]) { $want = [int]$Matches[3] }
            Invoke-Generate $Matches[1] $Matches[2] $want
            continue
        }

        $plain = @(); $varied = @()
        foreach ($n in (Get-NameList $line)) {
            if ($n.EndsWith('*')) { $varied += $n.TrimEnd('*') } else { $plain += $n }
        }
        if ($plain)  { Invoke-Search $plain }
        if ($varied) { $Variations = $true; Invoke-Search $varied; $Variations = $false }
    }
}

if ($Csv -and $script:AllResults.Count -gt 0) {
    $script:AllResults | Select-Object Username, Platform, Category,
        @{ n = 'Status'; e = { $StatusText[$_.Status] } }, Details, Sources, Url |
        Export-Csv -Path $Csv -NoTypeInformation -Encoding UTF8
    Write-Host ''
    Write-Host "  Saved $($script:AllResults.Count) results to $Csv" -ForegroundColor Cyan
}
Write-Host ''
$Client.Dispose()
'@
    [System.IO.File]::WriteAllText($Script, $appCode, $Utf8Bom)
    Remove-Item (Join-Path $Dir 'UsernameFinder.ps1') -Force -ErrorAction SilentlyContinue   # old name

    # ---- "usernamefinder" command ----
    $shim = "@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0username-finder-app.ps1`" %*`r`n"
    [System.IO.File]::WriteAllText((Join-Path $Dir 'usernamefinder.cmd'), $shim, [System.Text.Encoding]::ASCII)

    # ---- uninstaller ----
    $uninstall = @'
$Dir = Join-Path $env:LOCALAPPDATA 'UsernameFinder'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if ($userPath) {
    $kept = @($userPath -split ';' | Where-Object { $_ -and ($_.TrimEnd('\') -ne $Dir) })
    [Environment]::SetEnvironmentVariable('Path', ($kept -join ';'), 'User')
}
foreach ($folder in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))) {
    if ($folder) {
        $lnk = Join-Path $folder 'Username Finder.lnk'
        if (Test-Path $lnk) { Remove-Item $lnk -Force }
    }
}
Set-Location $env:TEMP
Remove-Item $Dir -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
Write-Host '  Username Finder has been removed.' -ForegroundColor Cyan
Write-Host ''
'@
    [System.IO.File]::WriteAllText((Join-Path $Dir 'uninstall.ps1'), $uninstall, $Utf8Bom)

    # ---- add the folder to your PATH (just for your user account) ----
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @()
    if ($userPath) { $parts = @($userPath -split ';' | Where-Object { $_ }) }
    if ($parts -notcontains $Dir) {
        [Environment]::SetEnvironmentVariable('Path', (($parts + $Dir) -join ';'), 'User')
    }
    if (($env:Path -split ';') -notcontains $Dir) { $env:Path = "$env:Path;$Dir" }

    # ---- desktop + Start menu shortcuts ----
    try {
        $shell = New-Object -ComObject WScript.Shell
        foreach ($folder in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))) {
            if (-not $folder) { continue }
            $lnk = $shell.CreateShortcut((Join-Path $folder "$AppName.lnk"))
            $lnk.TargetPath = $PsExe
            $lnk.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$Script`""
            $lnk.WorkingDirectory = $Dir
            $lnk.IconLocation = "$PsExe,0"
            $lnk.Description = 'Check where a username is free'
            $lnk.Save()
        }
    } catch {
        Write-Host "  (Couldn't make shortcuts: $($_.Exception.Message))" -ForegroundColor DarkGray
    }

    Write-Host '  Done!' -ForegroundColor Green
    Write-Host '  Next time, type ' -ForegroundColor DarkGray -NoNewline
    Write-Host 'usernamefinder' -ForegroundColor White -NoNewline
    Write-Host ' in any PowerShell window, or use the desktop shortcut.' -ForegroundColor DarkGray

    # ---- launch it ----
    & $PsExe -NoProfile -ExecutionPolicy Bypass -File $Script
}
