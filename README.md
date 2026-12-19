<div align="center">

<a href="https://littleboy9.github.io/clean-your-mac/"><img src="docs/banner.png" alt="clean-your-mac: free, open-source Mac cleaner. See what's eating your Mac's disk, clean only what you pick." width="100%"></a>

# clean-your-mac: free, open-source Mac cleaner for the terminal

**See what's eating your Mac's disk. Clean only what you pick.**

One bash script · no dependencies · free and open source · macOS only

[![CI](https://github.com/LittleBoy9/clean-your-mac/actions/workflows/ci.yml/badge.svg)](https://github.com/LittleBoy9/clean-your-mac/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/LittleBoy9/clean-your-mac)](https://github.com/LittleBoy9/clean-your-mac/releases)
![macOS](https://img.shields.io/badge/macOS-11%2B-black?logo=apple)
![bash 3.2+](https://img.shields.io/badge/bash-3.2%2B-4EAA25?logo=gnubash&logoColor=white)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[Website](https://littleboy9.github.io/clean-your-mac/) · [Install](#install) · [What it cleans](#what-it-looks-at) · [FAQ](#faq)

<img src="docs/demo.gif" alt="clean-your-mac demo: the scan lists caches, Xcode DerivedData, npm, Gradle and idle node_modules with sizes and safety ratings, then cleans everything marked safe and frees 16.1 GB" width="760">

</div>

---

## What is clean-your-mac?

**clean-your-mac is a free, open-source command-line tool that frees up disk space on macOS.** It scans your Mac for caches, logs, developer junk (Xcode DerivedData, Homebrew, npm, Gradle, Docker, CocoaPods…) and old `node_modules` in projects you're no longer working on. It shows how big each item is and how safe it is to delete, and removes only what you choose. Think of it as a transparent, terminal-based alternative to paid Mac cleaner apps, built for developers.

Most cleanup scripts run `rm -rf` on a long list of folders and hope for the best. **clean-your-mac scans first.** It shows you every place space is going, how big each one is, and **how safe it is to delete**. Then it removes only what you choose.

### Why use it

| | clean-your-mac | Paid cleaner apps | Typical cleanup scripts |
|---|---|---|---|
| Price | Free, MIT licensed | Subscription | Free |
| Shows what it found before deleting | ✅ with sizes and a safety rating | ✅ | ❌ deletes straight away |
| Developer junk (Xcode, Docker, node_modules, Gradle, Homebrew…) | ✅ 40+ categories | Partly | Partly |
| Uses each tool's own cleanup (`brew cleanup`, `docker prune`, `simctl`) | ✅ | ❌ | Rarely |
| Open source, one file you can read | ✅ | ❌ | ✅ |
| Runs in the terminal, scriptable, schedulable | ✅ | ❌ | ✅ |

```text
  Disk: 41.3 GB free of 494.4 GB

  System & apps
    1  App caches (52)                                  2.4 GB   ● safe
    2  Electron & Chromium app caches (38)              1.3 GB   ● safe
    3  Downloads untouched for 90+ days (112)           6.1 GB   ▲ review · to Trash
       Files in Downloads not modified for 90+ days. Moved to the Trash so you can restore them.
    4  Browser caches (3)                               812 MB   ● safe

  Developer tools
    5  Xcode DerivedData (14)                          18.2 GB   ● safe
    6  Old iOS DeviceSupport (5)                       11.6 GB   ▲ review
       Debug symbols for older OS versions of devices you plugged in. The newest per platform is kept.
    7  Homebrew downloads & old versions (23)           3.1 GB   ● safe
    8  Gradle caches (3)                                2.7 GB   ● safe
    9  npm cache (2)                                    1.9 GB   ● safe

  Docker
   10  Docker build cache & dangling images (9)         7.4 GB   ● safe
   11  Unused Docker images (6)                         4.2 GB   ▲ review

  Your projects (idle for 30+ days)
   12  node_modules & Pods in idle projects (17)        9.8 GB   ▲ review
       Installed dependencies. Run npm install / pod install / terraform init to get them back.
   13  Build output in idle projects (8)                3.3 GB   ● safe

  Worth a look (never deleted automatically)
  • Docker & VM disk images  — 64.0 GB
        64.0 GB  Docker Desktop disk
  • Apps not opened in 6+ months  — 5.8 GB
         3.9 GB  Final Cut Pro Trial.app  ·  last opened 2025-01-12
         1.9 GB  Unity Hub.app  ·  last opened 2024-11-03

  ──────────────────────────────────────────────────────────────────────────
  Safe to clean: 43.1 GB     Needs your review: 31.7 GB
  ──────────────────────────────────────────────────────────────────────────

  What should I clean?
  s all safe (43.1 GB)   a everything above   1 3 5-7 pick   i 4 details   q quit
  ›
```

<sub>Example output. Your categories and sizes will differ.</sub>

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/LittleBoy9/clean-your-mac/main/install.sh | bash
```

This installs the `clean-your-mac` command to `/usr/local/bin`, asking for your password if that folder needs it.

**Try it without installing:**

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/LittleBoy9/clean-your-mac/main/clean-your-mac.sh)
```

**Or install by hand:** download [`clean-your-mac.sh`](clean-your-mac.sh), read it, then run `bash clean-your-mac.sh`.

## Use it

```bash
clean-your-mac                    # scan, see the report, pick what to clean
clean-your-mac scan               # report only, never deletes anything
clean-your-mac inspect xcode_derived   # every file/folder in one category
clean-your-mac clean --safe       # clean everything marked safe (asks first)
clean-your-mac clean --safe --dry-run  # print exactly what would be deleted
clean-your-mac clean --only npm,gradle,xcode_derived --yes
clean-your-mac list               # all categories and their ids
clean-your-mac schedule weekly    # clean safe developer caches every Monday
clean-your-mac update             # get the latest version
```

At the prompt you can type `s` (everything safe), `a` (everything listed), numbers and ranges like `1 3 5-7`, `i 4` to see what's inside row 4, or `q` to quit. Before anything is deleted you get a summary and have to confirm.

### Options

| Option | What it does |
|---|---|
| `-s`, `--safe` | Pick every category marked safe |
| `-a`, `--all` | Pick safe + review categories ("worth a look" is never included) |
| `--only <ids>` / `--exclude <ids>` | Pick or skip categories by id (comma-separated) |
| `-n`, `--dry-run` | Show exactly what would be deleted; delete nothing |
| `-y`, `--yes` | Don't ask for confirmation |
| `--trash` | Move items to the Trash instead of deleting them |
| `--days <n>` | A project counts as idle after `n` days (default 30) |
| `--roots <paths>` | Where to look for projects (default `~`), e.g. `--roots ~/code,/Volumes/SSD/dev` |
| `--start-docker` / `--no-docker` | Start Docker for the scan without asking / never start it |
| `--no-sudo` | Skip everything that needs an admin password |
| `--no-color`, `-q` | Plain output, less output |

## What it looks at

Each category has one of three safety levels:

- **● safe**: rebuilds by itself. Caches, logs and build output. Deleting it loses no data; at worst the next build or launch is slower.
- **▲ review**: fine to delete, but it costs a re-download or rebuild, or it's yours to judge (e.g. the Trash, old Downloads).
- **info**: shown so you know where your space went. **Never deleted by this tool.** You get the command or the place in Settings to deal with it yourself.

| Group | Categories |
|---|---|
| **System & apps** | App caches (`~/Library/Caches`) · Electron/Chromium app caches (Slack, Discord, VS Code, Teams, Figma…) · Browser caches (Chrome, Brave, Edge, Arc, Firefox, Opera, Vivaldi, Safari) · Logs & crash reports · Old iOS firmware · Trash · Installers and 90-day-old files in Downloads *(moved to Trash)* · System caches & logs *(admin)* · Time Machine local snapshots *(admin)* |
| **Xcode** | DerivedData · Xcode/SwiftUI-preview/Simulator/SwiftPM/Carthage caches · Unavailable simulators (`simctl delete unavailable`) · Old iOS DeviceSupport (keeps the newest) · Archives |
| **Package managers** | Homebrew (`brew cleanup`) · unused Homebrew dependencies (`brew autoremove`) · npm/npx · Yarn · pnpm (`pnpm store prune`) · Bun · pip/Poetry/Pipenv/uv · Conda · CocoaPods · Gradle · Android Studio · Maven · Cargo · Go · Dart/Flutter pub |
| **Other dev tools** | JetBrains IDE caches · Playwright/Puppeteer/Cypress browsers · Hugging Face & PyTorch model cache |
| **Docker** | Build cache & dangling images · stopped containers · unused images. If Docker isn't running, it offers to start it (Docker Desktop, OrbStack, Colima, Rancher Desktop…) and to quit it again afterwards. |
| **Your projects** | In projects you haven't touched for 30+ days: `node_modules`, `Pods`, `.terraform`, virtualenvs, and build output (`target`, `build`, `.gradle`, `.next`, `.nuxt`, `.turbo`, `.dart_tool`, `.build`, …). Only removed when the matching project file is next to them (`package.json`, `Cargo.toml`, `Podfile`, `build.gradle`, …). |
| **Worth a look** *(info only)* | Files over 1 GB · apps not opened in 6+ months · Docker & VM disk images · unused Docker volumes · extra Node/Rust/Python/Flutter/Xcode versions · Android emulators & simulator runtimes · Ollama/LM Studio models · iPhone backups · Messages attachments |

## How it keeps you safe

- **Nothing is deleted without you seeing it first.** The default command only scans; cleaning needs your selection plus a confirmation, or an explicit `--yes`.
- **A safety guard checks every single path** before removing it. It refuses anything outside the expected places, anything too close to the top of your home folder (`~/Documents`, `~/Library/Caches` itself…), paths with `..`, and anything in iCloud Drive, Mail, Messages, Photos, keychains, app containers or `~/.ssh`. [The tests](tests/run.sh) cover the guard.
- **It uses each tool's own cleanup command where one exists** (`brew cleanup`, `docker … prune`, `xcrun simctl delete unavailable`, `pnpm store prune`, `go clean`) instead of deleting their folders behind their back.
- **Your files go to the Trash, not oblivion.** Items from Downloads are always moved to the Trash. `--trash` does the same for everything.
- **Idle means idle.** A project's age comes from its files and its git activity, so a project you're working on is never touched.
- **Everything is logged.** Every deleted path is written to `~/.local/state/clean-your-mac/history.log`.
- **It never runs as root.** It asks for your password only when you pick an item that needs it.

## Configuration

**Never touch certain paths:** list them, one per line, in `~/.config/clean-your-mac/ignore`:

```text
# Keep this app's cache, it takes ages to rebuild
~/Library/Caches/com.example.BigApp
~/code/client-project/node_modules
```

**Change defaults:** create `~/.config/clean-your-mac/config`:

```bash
DAYS=60                          # idle threshold for projects
DOWNLOADS_DAYS=180               # "old" threshold for Downloads
ROOTS=~/code,/Volumes/SSD/dev    # where your projects live
EXCLUDE=browser_caches,trash     # categories to always skip
START_DOCKER=no                  # ask | yes | no
```

## Automatic cleaning

```bash
clean-your-mac schedule weekly   # or daily / monthly / status / off
```

This adds a small launchd job that runs `clean --safe` every Monday at noon. It skips app and browser caches (so running apps aren't disturbed), anything that needs an admin password, and everything marked review. Output goes to `~/.local/state/clean-your-mac/schedule.log`.

## FAQ

### How do I free up disk space on my Mac?
Run `clean-your-mac`. It scans caches, logs, the Trash, old Downloads, developer tools and idle projects, and lists them by size. Type `s` to clean everything marked safe, or pick rows by number. For files only you can judge, like big videos or apps you never open, it lists them under "Worth a look" so you can decide.

### What is "System Data" on my Mac, and how do I reduce it?
In System Settings › General › Storage, "System Data" mostly holds caches, logs, Time Machine local snapshots, Xcode and simulator data, Docker's virtual disk and other app support files. clean-your-mac finds the parts of it that are safe to remove (caches, logs, DerivedData, simulators, local snapshots) and shows Docker/VM disk images separately.

### Is it safe to delete ~/Library/Caches on a Mac?
Yes. Caches exist to speed things up, and apps rebuild them when needed. You lose no data, though some apps start a little slower the first time. Quit the apps you're cleaning first (especially browsers and Xcode). clean-your-mac leaves out iCloud and other Apple caches that are better left alone.

### How do I clear Xcode DerivedData and simulator junk?
`clean-your-mac clean --only xcode_derived,xcode_caches,xcode_simulators` removes DerivedData, Xcode/SwiftUI-preview/Simulator caches and simulators whose runtime is gone (via `xcrun simctl delete unavailable`). Old iOS DeviceSupport files and Archives are listed separately as "review", because Archives hold the dSYMs you need for crash reports.

### How do I delete old node_modules folders on my Mac?
clean-your-mac finds `node_modules`, `Pods`, `target`, `build`, `.next`, `.gradle`, virtualenvs and similar folders in projects you haven't touched for 30+ days (judged by file dates and git activity). Clean them with `clean-your-mac clean --only proj_deps,proj_builds`, and change the cut-off with `--days 60`.

### How do I reclaim Docker disk space on a Mac?
clean-your-mac removes Docker build cache, dangling images, stopped containers and unused images with Docker's own `prune` commands. If Docker isn't running it offers to start it. Docker's virtual disk grows but rarely shrinks on its own, so afterwards use your Docker app's "clean up" or "reset disk" option to hand the space back to macOS.

### I cleaned 10 GB but free space only went up by 2 GB. Why?
APFS can keep deleted data in local Time Machine snapshots until macOS releases it, usually within a day. Items moved to the Trash only free space once you empty it.

### It says it couldn't read my Trash.
macOS protects the Trash. Give your terminal app Full Disk Access (System Settings › Privacy & Security › Full Disk Access), or empty the Trash from Finder.

### Does it work on Apple silicon, Intel Macs and older macOS?
Yes. It needs only the bash 3.2 and standard tools that ship with every Mac. Moving to the Trash uses macOS's built-in `trash` command on macOS 15+ and Finder on older versions.

### Is clean-your-mac free?
Yes. It's free and open source under the MIT license, with no account and no telemetry. It never sends your data anywhere.

## Uninstall

```bash
clean-your-mac schedule off 2>/dev/null
sudo rm "$(command -v clean-your-mac)"
rm -rf ~/.config/clean-your-mac ~/.local/state/clean-your-mac
```

## Contributing

New categories are welcome. Each one is a `reg` line plus a `scan_<id>` function that lists what it found. Add a `clean_<id>` function only if the tool has its own cleanup command. Please run the tests before opening a pull request:

```bash
bash tests/run.sh        # safety-guard unit tests + a real clean inside a throwaway fake home folder
```

## License

[MIT](LICENSE)
