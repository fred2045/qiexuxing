# 且徐行 (QieXuXing) · Slow down. Walk on.

> 防工作上头的 macOS 休息提醒，完全离线，只在真正连续工作后提醒。

A native, fully offline macOS menu-bar app that watches your keyboard and mouse, and — only when you have *truly* been working non-stop — covers every screen with a full-screen overlay and asks you to take a break.

> "莫听穿林打叶声，何妨吟啸且徐行" — *Su Shi, «Ding Feng Bo»*

[简体中文](docs/README.zh-Hans.md) · [繁體中文](docs/README.zh-Hant.md)

---

## What it does

Most break reminders have the same flaw: they can't tell "you were working" from "you just took a break." Stand up for a glass of water, come back, and a minute later they nag you again — the reminder becomes the interruption.

且徐行 is different. It does one thing right that almost every similar tool misses:

> **It only reminds you when you have been working continuously, with no real break in between. Once you step away from the keyboard and mouse for more than five minutes, it counts that as a break and resets the timer to zero.**

When the reminder finally comes, it doesn't show a tiny badge. It puts a **full-screen overlay over every screen** — including the full-screen app you are using. You *can* skip it, but not instantly: the buttons stay locked for a few seconds to make you pause first, and skipping is capped (details below).

It is **completely offline** — no account, no login, no uploads, no network requests. Your work habits live only on your own machine.

![Break overlay](docs/screenshots/overlay.png)

---

## Features

- **Idle reset, not pause** — step away ≥ 5 minutes (configurable: off / 5 / 10 / 15 min) and the timer restarts from zero. No more "I just sat down and it's already nagging me."
- **Counts real activity only** — sleep, lock screen, and screen saver don't count; short pauses (< 90 s) are not treated as a break.
- **Full-screen overlay** — covers all displays, including full-screen app Spaces.
- **Friction, not lockdown** — the overlay lets you skip or postpone, but with caps:
  - Skip is fixed at **1×** per work episode, and is mutually exclusive with postpone.
  - Postpone is **⌊work interval ÷ 10 min⌋** (45 min → 4×10 min).
  - Combined, continuous work is capped at **2× the work interval** (45 min → 90 min).
  - Buttons stay greyed out for 5–10 s when the overlay appears.
- **Schedule enforcement** — force a break at fixed times (e.g. lunch 12:30–13:30, night 23:00–07:00). These are stricter: no skip, postpone at most 2× (10 min each); once used up, wait 1 min to recharge a single 5-min postpone, repeatable.
- **Pre-break toast** — a small card in the corner of each display warns you ~30 s before a break, so you can finish your thought.
- **Menu bar countdown** — a progress ring and live countdown right in the menu bar.
- **Multi-language** — Simplified Chinese, Traditional Chinese, and English.
- **Launch at login** — optional, via macOS `SMAppService`.

---

## Install

### Homebrew (recommended)

```bash
brew tap fred2045/tap
brew install --cask qiexuxing
```

Because the app is ad-hoc signed and not notarized, the cask clears the `com.apple.quarantine` flag for you after installing. To start it:

```bash
open -a QieXuXing
```

且徐行 lives in the menu bar (no Dock icon).

### Manual (GitHub Release)

1. Download `QieXuXing-<version>-arm64.zip` from the latest [release](https://github.com/fred2045/qiexuxing/releases).
2. Unzip and move `QieXuXing.app` to `/Applications`.
3. Remove the quarantine flag (macOS blocks unsigned downloads):

   ```bash
   xattr -dr com.apple.quarantine /Applications/QieXuXing.app
   ```

   On macOS 15+, right-click → Open no longer bypasses Gatekeeper; use the command above or System Settings → Privacy & Security → "Open Anyway".

4. Launch:

   ```bash
   open -a QieXuXing
   ```

---

## Build from source

Requires macOS 14+ and the Xcode Command Line Tools (Swift 5.9+). Apple Silicon only.

```bash
git clone https://github.com/fred2045/qiexuxing.git
cd qiexuxing
bash scripts/build-app.sh
open QieXuXing.app
```

The script builds the SwiftPM package, assembles `QieXuXing.app`, compiles the String Catalog, and ad-hoc signs it with a fixed bundle identifier (`dev.fred.qiexuxing`) so macOS privacy grants persist across rebuilds.

![Settings](docs/screenshots/settings.png)

---

## How it works

且徐行 is a three-state scheduler:

```
[working] ── continuous activity reaches interval ──► [resting] ── countdown ends ──► [restCompleted] ── key/mouse activity ──► [working]
    ▲                                                    │                                 ▲
    │                              postpone ⌊interval/10⌋ / skip 1 (mutually exclusive)  │
    └──────── idle ≥ natural-break threshold ── reset to zero ───────────────────────────┘
```

Idle is measured with `CGEventSource.secondsSinceLastEventType`, which reads only the system-maintained idle timer — no event content is ever inspected, and **no permission is required**.

![Menu bar popover](docs/screenshots/menubar.png)

---

## Privacy

- No network requests, ever.
- No account, no login, no telemetry.
- It never records *what* you type or *which* apps you use — only *whether* there is keyboard/mouse activity.
- All state and settings live in your local `UserDefaults`.

## Requirements

- macOS 14 (Sonoma) or later
- Apple Silicon (arm64)

## License

MIT

---

## FAQ

**Does it nag me right after I've sat back down?**
No. That's the core design: it only reminds you after continuous work with no real break (stepping away < 5 min). Once you're away ≥ 5 min, the timer resets.

**I'm in a meeting or watching a video — will it think I'm "resting"?**
It can, because it infers activity from keyboard/mouse only. This is a known limitation of the current version; future versions may add meeting/media detection. The good news: when idle, it only waits silently — it never falsely interrupts.

**Will it cover my full-screen app?**
Yes — the overlay joins every Space including full-screen ones.

**Does it upload my data?**
No. Fully offline, all local.

**Something looks wrong — where are the logs?**
It uses macOS Unified Logging, no custom log files. In Terminal:

```bash
/usr/bin/log show --last 1h --predicate 'subsystem == "dev.fred.qiexuxing"' --info
```

Key events (launch, config load, phase/trigger changes, schedule triggers, postpone/skip, wake calibration, errors) are logged there. Please include relevant lines when reporting an issue.

**Is it free?**
Yes, open source (MIT).
