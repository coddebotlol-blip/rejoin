# Roblox Rejoin Watchdog for Termux

A small watchdog that keeps a Roblox game running. It watches which app is in
the foreground and starts the same game again as soon as Roblox is gone — after
a crash, a kick, a lost connection or a manual exit.

Everything runs inside [Termux](https://termux.dev). **No root, no accessibility
service, no computer needed** (one optional `adb` grant, see
[Permissions](#permissions)).

```
┌──────────┐   every 25 s   ┌────────────────┐   not Roblox   ┌────────────────┐
│ rejoin.sh│ ─────────────▶ │ foreground app │ ─────────────▶ │ roblox://      │
│          │                │ com.roblox.… ?  │                │ placeId=123456 │
└──────────┘                └────────────────┘                └────────────────┘
```

---

## What it does

1. You pick a game from the list in `config.json`.
2. `menu.sh` saves the choice and starts the game with the Roblox deep link
   `roblox://placeId=<placeId>`.
3. `rejoin.sh` keeps running in the background. Every *poll interval* seconds
   it checks whether `com.roblox.client` is still the app in the foreground.
4. If Roblox is not in the foreground any more, the script waits a short grace
   period (loading screens still belong to Roblox), checks again and starts the
   same game again.

---

## Requirements

| What | Why | Needed? |
|---|---|---|
| [Termux](https://f-droid.org/packages/com.termux/) | runs the scripts | yes |
| `termux-api` (package + the Termux:API app) | `termux-open`, `termux-wake-lock`, notification list | yes for `termux-open` / wake lock |
| [Termux:Boot](https://f-droid.org/packages/com.termux.boot/) | starts the watchdog after a restart | optional |
| Android 8.0 or newer | — | yes |

`install.sh` installs the packages for you.

---

## Install

```sh
# 1. clone the project on the phone
cd ~
git clone <this-repo> roblox-rejoin-watchdog
cd roblox-rejoin-watchdog

# 2. install the packages, the boot hook and the permissions
./install.sh

# 3. pick the game
./menu.sh

# 4. check that the phone answers
./rejoin.sh --selftest
```

`menu.sh` prints the games from `config.json`, you enter a number, the game
starts and the watchdog takes over. Stop it with `./rejoin.sh --stop`.

### The games

`config.json` holds the games as name → placeId:

```json
{
  "games": {
    "Anime Vanguards": 123456789,
    "Blox Fruits": 987654321
  }
}
```

Replace the example numbers with the real ones. The placeId is the number in
the game link: `https://www.roblox.com/games/2753915549/Blox-Fruits` → the
placeId is `2753915549`.

---

## Permissions

Android does not let a normal app read the activity stack, so Termux asks for
the `DUMP` permission. Termux already declares it — it only has to be granted
**once**, from a computer, without root:

```sh
adb shell pm grant com.termux android.permission.DUMP
adb shell pm grant com.termux android.permission.PACKAGE_USAGE_STATS
```

Without this grant the watchdog still runs, but it can only watch: it will
never start a game, because it cannot tell whether Roblox is really gone.
`./rejoin.sh --selftest` shows the state and prints the command above when the
grant is missing.

> The permission can be taken away again with
> `adb shell pm revoke com.termux android.permission.DUMP`.

### Staying alive

* `termux-wake-lock` is held for the whole time the watchdog runs, so Doze
  does not suspend it when the screen is off.
* Termux:Boot starts the watchdog again after a restart, with the game that
  was chosen last.
* Exclude Termux from the battery optimisation of your phone
  (*Settings → Apps → Termux → Battery → Unrestricted*). Xiaomi, Huawei and
  Samsung are especially aggressive here.

---

## How the foreground app is found

The reading of the dump is the part that breaks when Android changes. It is
therefore kept in small functions inside `rejoin.sh`:

| Function | Command | Reads |
|---|---|---|
| `fg_from_dumpsys_activity` | `dumpsys activity activities` | `topResumedActivity=`, `mResumedActivity:`, `ResumedActivity:`, `mFocusedActivity=`, `mFocusedApp=`, `mCurrentFocus=`, `mFocusedWindow=` |
| `fg_from_dumpsys_window` | `dumpsys window` | `mCurrentFocus=`, `mFocusedApp=`, `mFocusedWindow=` |
| `fg_from_dumpsys_top` | `dumpsys activity top` | the `ACTIVITY …` line |

`detect_method` in `config.json` decides which one is used:

* `auto` (default) — try them in the order above until one answers
* `activity` / `window` / `top` — use exactly one

The field names really do differ. On a Samsung One UI phone with Android 14 the
dump says `ResumedActivity:`, while stock Android 10+ says
`topResumedActivity=` and older builds say `mResumedActivity:`. All of them
are tried, so one script works on all of them.

**If your phone prints something else**, `./rejoin.sh --selftest` shows the
first lines of the dump. Add your field to the list in
`fg_from_dumpsys_activity()` — one line, and the watchdog learns it.

### The trap in a failed dump

When the permission is missing, Android answers with

```
Permission Denial: can't dump ActivityManager from from pid=…, uid=… due to missing android.permission.DUMP permission
```

on **stdout**, in place of the dump. If that line is filtered away, the script
looks at an empty answer and would start the game over and over again. The
script therefore looks for that message and stops working instead of guessing.

---

## The notification shortcut (optional)

If Termux:API is installed and Termux has permission to read notifications,
the watchdog can also notice a disconnect right away, instead of waiting for
the next poll:

```json
"notification_watch": true,
"notification_interval": 5
```

It looks for a Roblox notification that mentions a disconnect or a kick. Give
Termux the notification permission in
*Settings → Apps → Termux → Notifications* (the Termux:API app needs it too).

---

## Configuration

| Key | Default | Meaning |
|---|---|---|
| `games` | — | name → placeId, the list of the menu |
| `poll_interval` | `25` | seconds between two checks |
| `grace_seconds` | `3` | seconds to wait before a relaunch, for loading screens |
| `min_launch_gap` | `20` | seconds between two starts, keeps a crashing game from looping |
| `notification_watch` | `false` | also watch the Roblox notifications |
| `notification_interval` | `5` | seconds between two notification checks |
| `detect_method` | `auto` | `auto`, `activity`, `window` or `top` |
| `roblox_package` | `com.roblox.client` | the package that counts as "Roblox is running" |
| `relaunch_mode` | `always` | `always` starts the game whenever Roblox is not in front, `process_gone` only when the Roblox process is really dead |
| `deep_link` | `roblox://placeId=%s` | the link that opens the game |

---

## Commands

```sh
./menu.sh              # pick the game and start the watchdog
./rejoin.sh            # run the watchdog
./rejoin.sh --once     # one single check, for the job scheduler
./rejoin.sh --selftest # show what the phone answers
./rejoin.sh --status   # is it running, what did it do last
./rejoin.sh --stop     # stop it
```

Everything is written into `rejoin.log`:

```
2026-12-10 16:24:01 [INFO ] Watchdog started for Blox Fruits (placeId 2753915549), every 25s
2026-12-10 16:24:26 [INFO ] Roblox is not in the foreground (com.android.launcher), waiting 3s
2026-12-10 16:24:29 [INFO ] Starting Blox Fruits (placeId 2753915549) because of Roblox left the foreground
```

---

## Instead of the endless loop: the job scheduler

If you would rather not keep a process running, let Android do the ticking.
`--once` runs a single check and exits:

```sh
termux-job-scheduler --period 900 --job-id 'robo-rejoin' \
    --permissions android.permission.SYSTEM_ALERT_WINDOW \
    --command "$HOME/roblox-rejoin-watchdog/rejoin.sh --once"
```

The job scheduler is not exact — Android decides when the job runs — so the
endless loop under a wake lock reacts much faster. Use the loop for the real
time behaviour and the scheduler as a safety net.

---

## Files

```
install.sh              packages, permissions, the Termux:Boot hook
config.json             the games and all settings
menu.sh                 the game picker
rejoin.sh               the watchdog
.termux/boot/start-watchdog   the entry point for Termux:Boot
rejoin.log              the log (created while running)
config/active.json      the game that was chosen (created by menu.sh)
```

---

## Troubleshooting

**The watchdog never starts a game.**
Run `./rejoin.sh --selftest`. If it prints `__DENIED__`, the `DUMP` permission
is missing — see [Permissions](#permissions). If it prints `__UNKNOWN__`, the
dump does not contain a known field, and the selftest shows you what your
phone prints.

**The game does not open.**
The deep link only works when the Roblox app is installed. Test it by hand:

```sh
termux-open "roblox://placeId=2753915549"
```

If nothing happens, use the web link instead:
`"deep_link": "https://www.roblox.com/games/start?placeId=%s"`.

**Termux keeps killing the watchdog.**
Take the wake lock, exclude Termux from the battery optimisation and disable
the "Termux:Boot" auto kill in the developer options of your phone.

**The game starts twice.**
`min_launch_gap` is the minimum number of seconds between two starts. Raise it
to 60 if the game crashes on the start.

**Xiaomi / Huawei / Oppo.**
These phones block `dumpsys activity` for normal apps. Grant the permission
again, use `detect_method: "window"` and check with the selftest. On HyperOS
the phone also needs the battery optimisation set to "no restrictions".

---

## A note about the rules of Roblox

Automating a game can break the
[Terms of Use of Roblox](https://en.help.roblox.com/hc/en-us/articles/115004647846). Use it
on your own account and at your own risk. Nothing in this project hides
anything from Roblox, and the watchdog does not touch the game — it only
reopens it.

## Licence

MIT.
