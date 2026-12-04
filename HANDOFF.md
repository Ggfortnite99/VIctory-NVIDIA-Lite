# HANDOFF — GTA VI on VIctory-NVIDIA-Lite (8 GB VRAM / 16 GB RAM)

Written 2026-12-01 (local, UTC−6). Everything below was read off this machine's logs and files, not from
memory of a conversation. Where a number is a single sample, it says so.

Read this, then `docs/README-foxhound.md`, `docs/findings.md` and `docs/bug-journal.md`. Those are the
project's own record; this file is the session state on top of them.

---

## 1. Where this stands

- **It runs and presents.** The `lite` build renders the prologue with textures, lighting, DLSS and frame
  generation. No crash at the current profile.
- **It is not at 30 fps.** Best honest steady state measured on the lite build: **112 ms/frame at ~6,600 draws**
  (≈9 rendered, ≈18 presented with frame gen 2×) over 1,374 gameplay samples. The 14 fps / 70.7 ms figure that
  circulated last session was the **other tree** — `nvidia\` — with frame generation *off*, at 960×540 internal.
  It is not a lite measurement and not a 30 fps result.
- **The remaining cost is in the layer, not the settings.** ~32 ms fixed per frame plus ~12–17 µs per draw.
  30 rendered fps needs ~100 draws at that slope; the prologue issues 6,000–10,000. No combination of the
  title's or the layer's knobs closes that gap. It needs code work in the per-draw translation path and the
  ~84 MB of copies per frame.
- **One unexplained lead is open** (section 6, item 1): the lite build waits **44.8 ms for flights** per frame
  while the `nvidia` tree waits 5.7 ms on the same kind of work. The difference is `VICTORY_CARD_STEPS` — 1 on
  lite, 2 on `nvidia` — and it is being A/B'd.

## 2. Machine and installs

| | |
|---|---|
| CPU | i5-12400F, 6C/12T |
| GPU | RTX 4060 8 GB, driver 617.14.0 |
| RAM | 2×8 GB DDR4-3200 (XMP on), 15.8 GB usable, ~30 GB pagefile on NVMe |
| Title | `C:\Users\brody\Downloads\GTA\game_scarlett_master.exe` (~209 GB install, moved from `Downloads\GTA6`) |
| Layer | `C:\Users\brody\Downloads\victory-corgi-main\victory-corgi-main\lite` |
| Binary | `lite\target\release\victory.exe`, SHA-256 `A6FAFB68…5CB1EE`, built 2026-11-29 23:06 |
| Baseline | `lite\target\release\victory-baseline.exe` — the A/B control, same size/date |
| Branch | `perf/list-refresh`, HEAD `c7150278` (merge of `origin/main`; fork commit `14dc9b0` merged) |
| NVIDIA files | `lite\nvidia-sdk\Streamline\bin\x64\` — `sl.interposer.dll`, `nvngx_dlss.dll` (310.9.16), `nvngx_dlssg.dll` |

No `victory.toml` in the repo root, so the profile comes entirely from environment variables.

## 3. Launch it

Shortcut on the desktop: **"GTA VI (Best)"** →
`powershell -NoProfile -ExecutionPolicy Bypass -File "…\lite\scripts\play-foxhound.ps1" -Exe "C:\Users\brody\Downloads\GTA\game_scarlett_master.exe" -Build release`

From a terminal:

```powershell
cd C:\Users\brody\Downloads\victory-corgi-main\victory-corgi-main
.\lite\scripts\play-foxhound.ps1 -Exe 'C:\Users\brody\Downloads\GTA\game_scarlett_master.exe' -Build release
```

What the launcher does, in order: reads `lite\victory-settings.txt` (the F1 menu's file) and lets it override
its own defaults → clears leftover `VICTORY_*` from the window → starts `keep-saves.ps1 -ExitWithoutGame`
hidden → starts `fullscreen.ps1` (borderless on the game's monitor; `VICTORY_WINDOWED=1` disables) → writes
`%LOCALAPPDATA%\victory\logs\foxhound-<yyyyMMdd-HHmmss>.log` with the full switch list on line 1 → runs
`victory.exe run <exe> --console series-s --execute`.

Notes that matter:

- **Run from a normal window, never elevated.** The driver keeps its shader cache somewhere else for admins.
- There is **no warm-up wait** any more; the pipeline pre-warm was deliberately disabled.
- The first line of the log is the ground truth of what actually ran. Check it before believing any setting.
- Frame generation is prepared at every start whether or not it is on, so the F1 menu can toggle it live.

## 4. The profile that is actually running

`lite\victory-settings.txt` (written by the in-game F1 menu, applied over the launcher's defaults):

```
console=series-s   res=1080to1440   dlss=performance   framegen=2   fps=1000 (uncapped)
VICTORY_SECTION_MB=2            VICTORY_LIGHT_REFRESH=0      VICTORY_LEVELS_ON_DEMAND=0
VICTORY_TEXTURE_ROOM_PERCENT=80 VICTORY_CARD_STEPS=1 (launcher default)
VICTORY_LEAVE_OUT=02384a60fda6f2d0,731a39171b568298
```

Why each of the load-bearing ones is there:

- `SECTION_MB=2` — physical pages from small sections; measured win on this 16 GB host.
- `LIGHT_REFRESH=0` — the reentrancy-guarded refresh cost 30 % when tried the other way.
- `LEVELS_ON_DEMAND=0` — on-demand levels give `first_level=3` mips and a black road.
- `TEXTURE_ROOM_PERCENT=80` — frame generation takes 1.5–2 GB; 80 % leaves it room on 8 GB.
- `CARD_STEPS=1` — two steps saturate the card (100.3 ms vs 81.8 ms at 2,000+ draws, 2026-11-28).
- `FRAME_INTERVAL_US=1000` — uncapped; the title asks for 1/30 and is not given it.

**`victory-settings.best.txt` is a snapshot from 2026-11-29 23:49, not a curated known-good.** It differs in
three lines and two of them should not be restored blindly:

| line | live | best.txt | verdict |
|---|---|---|---|
| `VICTORY_LEAVE_OUT` | `02384a60fda6f2d0,731a39171b568298` | `731a39171b568298` | `02384a60fda6f2d0` is the mesh relocation pass. If characters look stretched/sheared, drop it from the list. Only change if the glitch is visible. |
| `VICTORY_CARD_ROOM_FOR_TARGETS_SETTLE_MS` | unset | `3600000` | **Known bad.** Holding the render targets' ~2 GB reserve for the whole session starved the texture queue (5,142 slots due, oldest 126 frames old, stale map/paint). Leave it unset; the 20 s default is correct. |
| `VICTORY_PIPELINE_COMPUTE_WAIT` | unset | `1` | Untested in isolation. Leave off. |

## 5. Measurements (gameplay samples only, draws ≥ 3,000)

| log | build / profile | frame gen | samples | median ms/frame | median draws | ms per 1,000 draws |
|---|---|---|---|---|---|---|
| `foxhound-20261130-041724.log` | **lite**, tuned menu profile, 2 h 30 m session | 2× | 1,374 | **112.1** | 6,587 | 17.4 |
| `play-20261202-025334-12888.log` | **nvidia**, `victory play` defaults | off | 44 | 91.9 | 7,470 | 13.0 |
| `play-20261202-025907-8656.log` | **nvidia**, `victory play` defaults | off | 48 | 74.1 | 6,771 | 11.5 |
| `play-20261202-030611-19144.log` | **nvidia**, `victory play` defaults | off | 13 | 88.5 | 8,966 | 11.5 |

Both builds render at **960×540 internal, 1080p output** in these runs (`display output: … 1920×1080`, DLSS at
the 0.5 performance scale), so the rows are comparable on resolution. The lite run is tight (IQR 107.3–116.3 ms)
— a long park at one spot, not thrashing. Representative frame:

> 8.4 fps, 118.5 ms/frame (65.1 preparing: copies 30.5 ms / 83.9 MB, textures 7.5 ms / 27.5 MB; 42.2 on the
> GPU; 26.0 copying back 9.1 MB), 6,557 draws/frame

And the best sample anyone has seen, `nvidia` at 7,392 draws:

> 14.1 fps, 70.7 ms/frame (38.4 preparing: copies 13.9 ms / 40.8 MB, textures 1.1 ms / 19.7 MB; 13.6 on the
> GPU; 19.2 copying back 1.0 MB)

The lite build's own preparing line names the difference:

| | lite | nvidia |
|---|---|---|
| `VICTORY_CARD_STEPS` | 1 | 2 |
| waiting for flights | **44.8 ms** | 5.7 ms |
| copies per frame | 30.5 ms / 84 MB | 13.9 ms / 41 MB |
| GPU | 42.2 ms | 13.6 ms |

Two steps on the card trade CPU waiting for card work. lite has been paying 44.8 ms a frame for flights it
could have done on the card — that is the single largest line item in its frame, and it is what the A/B in
section 6 measures.

## 6. Open leads, cheapest first

1. **A/B `VICTORY_CARD_STEPS` at a matched scene (running now).** `scripts\measure.ps1` launches the title
   from a switch file in `measure\`, waits for 50 gameplay intervals, stops it and writes the distribution to
   `measure\results.txt`. Configs: `A-lite.env` (as shipped) vs `A2-lite-steps2.env` (only `CARD_STEPS=2`,
   `TEXTURE_NO_WAIT=1` changed). If the flight wait falls from 44.8 ms, that alone is the 30 fps.
2. **CPU profile the per-draw path.** Park the game at a load point, capture with `wpr.exe` (needs elevation),
   open `%TEMP%\victory.etl` in `C:\Users\brody\AppData\Local\Temp\PerfView.exe` → CPU Stacks → filter to
   `victory`. PerfView 4.0.2 has no headless report command; the .etl has to be opened by hand.
   Target: the 30 ms copy and the ~15 ms list refresh inside "preparing".
3. **Texture-queue saturation over long sessions.** The log counts what is held and why (`VICTORY_MEMORY_MAP=1`
   lists allocators). 6 GB uploaded and "no room" is the difference between the 112 ms session and the 74 ms
   one. Look at eviction and at which slots stay pinned.
4. **Visual check, user only:** is the magenta vegetation actually gone with `VICTORY_LIGHT_REFRESH=0`?
5. **Whiplash** (section 10) is secondary. Do not split attention while the lite build is being measured.

## 7. Tried and rejected — do not re-litigate without new evidence

| change | result |
|---|---|
| `lodScale 0.7` (title settings) | noise, no fps |
| `smallCullThreshold 2.0` | inert |
| `VICTORY_CARD_STEPS=2` | mixed A/B; saturates the card |
| `VICTORY_LIGHT_REFRESH=1` + reentrancy guard | 30 % slower |
| `VICTORY_LEVELS_ON_DEMAND=1` | black road (`first_level=3` mips) |
| texture cap 1,600 MB | sweep → `0x887A0005` device removed |
| `WIDE_MERGE`, `LAND_THREADS=6` | hang / worse |
| safecopy off | copy-back 27 → 82 ms |
| `CARD_ROOM_FOR_TARGETS_SETTLE_MS=3600000` | texture-queue starvation, stale map/paint |
| Series X native 1440, 4K | VRAM over budget → `0x887A0005` |
| frame gen 3×+ | the layer asks the driver and is given 2× on RTX 40; MFG needs RTX 50 |

## 8. Hard constraints

- **One change at a time**, A/B against `victory-baseline.exe` at matched draw counts. Revert anything that
  regresses or crashes.
- **Never press F1 RESET** — it deletes `victory-settings.txt` (it has happened twice). The `.bak-20261130-040637`
  next to it is the same profile (same `LEAVE_OUT`), so it restores the file but not a different tuning;
  `.best.txt` has the older three-line difference described in section 4.
- **Saves are sacred.** `keep-saves.ps1` runs beside the title and snapshots on every checkpoint change
  (newest 20 in `%LOCALAPPDATA%\victory\saves-backup`). Restore only with the title closed:
  `.\lite\scripts\keep-saves.ps1 -List` / `-Restore latest` / `-Restore 20261130-064651`.
  There is no save-anywhere state; the layer cannot make the title save on demand.
- Do not bump resolution or texture budget to "fix" quality. 8 GB is the wall.
- Do not build trainer/stat-write offsets or synthetic input for the strength stat. No verified address
  exists (`ped_entity=0`, no stat strings in the saves), and `C:\Users\brody\Downloads\vehicle-spawner\AGENTS.md`
  is the authoritative rulebook for that project.

## 9. Failure signatures

| signature | cause |
|---|---|
| `0x887A0005` device removed | VRAM over budget (native 1440 / 4K / texture caps) |
| `0x8007000E` | command-list OOM |
| `0x80070057` at 853×480 on boot | Series X defaults or `VICTORY_NATIVE_1440P=1` loaded on 8 GB |
| black road | `VICTORY_LEVELS_ON_DEMAND=1` |
| stretched/sheared characters | `02384a60fda6f2d0` in `VICTORY_LEAVE_OUT` |
| white screen | stale `victory.exe` that never initialises `Host.presenter`; rebuild |
| `Frame rate over 100.00ms, reseting frame timer` in the log | normal at this frame time, not an error |

## 10. Whiplash (secondary track, not adopted)

`C:\Users\brody\Downloads\Whiplash\Whiplash-NVIDIA\target\release\whiplash-nvidia.exe`, desktop shortcut
"Whiplash Launcher". DLSS and frame generation load; stable profile is **Series S, 1080, DLAA, frame gen 2×,
`VICTORY_BVH_BUILDER=1`** (saved in `%LOCALAPPDATA%\victory\victory-settings.txt`). 4K / Series X crashes with
`0x887A0005`. Runtime files were installed by hand into `%LOCALAPPDATA%\victory\nvidia-sdk\Streamline\bin\x64\`.
A preload of its archive was stopped around 35,000/35,406; completion is only confirmed by `PRELOAD_EXIT=0`
from `C:\Users\brody\Downloads\Whiplash\Watch-Preload.cmd`. The torrent was ~40 % down at last check, so no
full malware clearance.

## 11. File map

```
lite\victory-settings.txt                     live profile the F1 menu writes (and applies at every start)
lite\victory-settings.best.txt                older snapshot — see the table in section 4
lite\scripts\play-foxhound.ps1                the real launcher (the shortcut calls this)
lite\scripts\play.ps1                         upstream preset launcher (the 12/1 runs used this)
lite\scripts\keep-saves.ps1                   save snapshots / restore
lite\scripts\fullscreen.ps1                   borderless full screen on the game's monitor
lite\target\release\victory.exe               measured binary
lite\target\release\victory-baseline.exe      A/B control
lite\crates\victory-gpu\src\pipeline\make.rs  VICTORY_PIPELINE_COMPUTE_WAIT lives here
%LOCALAPPDATA%\victory\logs\foxhound-*.log    per-run logs (launcher runs)
%LOCALAPPDATA%\victory\logs\play-*.log        per-run logs (play.ps1 runs)
%LOCALAPPDATA%\victory\data\7952987A\storage\settings\settings.xml   title settings (lodScale 1.0, smallCull 1.0)
%LOCALAPPDATA%\victory\saves-backup\          save snapshots
docs\findings.md, docs\bug-journal.md         the project's measured history — append to these
```

Repo published at `https://github.com/Ggfortnite99/VIctory-NVIDIA-Lite` (fork commit `3fc0b79`).
