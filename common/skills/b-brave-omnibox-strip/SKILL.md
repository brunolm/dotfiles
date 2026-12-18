---
name: b-brave-omnibox-strip
description: Use this skill when the user wants to remove Brave address-bar autocomplete suggestions for something they describe. Triggers include "/b-brave-omnibox-strip", "clear brave autocomplete for X", "stop brave suggesting X when I type", "remove X from the brave address bar", "wipe omnibox matches for this site", or any phrasing pairing Brave's address bar / omnibox suggestions with deleting a site, domain, or search. Everything after the trigger is the description of what to remove.
version: 1.0.0
model: sonnet
effort: low
---

# Clear Brave address-bar matches

The argument is a free-text description of what should disappear from Brave's address bar. Turn it into the script's query string: keep domains and names the user wrote, and add an obvious hostname if they named a site without one. If there is no argument, ask for it.

Do not edit Bookmarks, passwords, or cookies.

## Steps

1. Dry-run against the live profile (Brave may stay open):

```powershell
python "$HOME\.claude\skills\b-brave-omnibox-strip\clear.py" --dry-run --profile Default '<query>'
```

2. If the dry-run prints `total=0`, say so and stop.
3. If it found rows, close Brave, apply, then reopen it:

```powershell
taskkill /IM brave.exe /F
python "$HOME\.claude\skills\b-brave-omnibox-strip\clear.py" --profile Default '<query>'
Start-Process -FilePath "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\Application\brave.exe"
```

4. Report the deleted counts from the script and that Brave was restarted. Mention the backup path it printed.

## Notes

- Default profile folder is `Default` under `%LOCALAPPDATA%\BraveSoftware\Brave-Browser\User Data`. Use another folder name only if the user named a different profile.
- The script skips mail-host rows unless the query itself targets that host.
- Temporary copies and backups go under `B:\dotfiles\.tmp\brave-omnibox`.
