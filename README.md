# NowPlaying Overlay

A now-playing popup for Windows 11, bringing back the media overlay that Windows 10 used to show when you pressed a media key.

Windows 10 rendered a small card in the top-left corner — album art, track, transport controls — whenever you hit play/pause or skipped a track. Windows 11 removed it. Apps that opted into it (Spotify's *"Show desktop overlay when using media keys"*, internally `showSystemMediaControls`) were only asking the OS to draw that card, so when the OS stopped drawing it, the setting quietly became a no-op.

This puts it back, reading the same source Windows itself used.

## Screenshots

**Overlay** — the large card, anchored anywhere on screen:

![Overlay card](docs/overlay.png)

**Tray popup** — compact, right-aligned against the notification area, sized to sit inside the taskbar:

![Tray popup](docs/tray.png)

## How it works

Everything comes from **SMTC** (System Media Transport Controls), the Windows API that backs the lock screen and hardware media keys. Any app that publishes there works — Spotify, browsers, VLC, foobar2000 — with no per-app integration.

Because it reads the OS rather than the app, it's unaffected by the media app's version, UI changes, or any client-side modifications.

Triggers are media keypresses (play/pause, next, previous), playback state changes, and track changes.

## Requirements

- Windows 10 or 11
- .NET Framework 4.x (ships with Windows)
- Windows 10/11 SDK — only to build `NowPlayingReader.dll`; not needed to run

## Install

```powershell
git clone https://github.com/JsonHrdwick/NowPlayingOverlay.git
cd NowPlayingOverlay
.\NowPlaying.vbs     # that's it
```

First run compiles `NowPlayingReader.dll` and creates `NowPlaying.config.psd1` from the template, so there's no separate setup step.

To run at login, drop a shortcut to `NowPlaying.vbs` in your startup folder:

```powershell
$startup = [Environment]::GetFolderPath('Startup')
$shell = New-Object -ComObject WScript.Shell
$sc = $shell.CreateShortcut("$startup\NowPlayingOverlay.lnk")
$sc.TargetPath = "$env:SystemRoot\System32\wscript.exe"
$sc.Arguments = '"' + $PWD + '\NowPlaying.vbs"'
$sc.WorkingDirectory = $PWD
$sc.Save()
```

Launch via the `.vbs` rather than the `.ps1` directly. It starts PowerShell with a hidden window so nothing flashes on screen at login, and it passes `-ExecutionPolicy Bypass` — which matters because Windows defaults to `Restricted`, where no scripts run at all.

That default also blocks running anything in `src/` by hand. If you want to, either pass an explicit bypass:

```powershell
powershell -ExecutionPolicy Bypass -File .\src\build.ps1
```

or allow local scripts for your user once (no admin needed):

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

## Controlling it

Right-click the tray icon:

| Item | |
|---|---|
| *Current track* | Shows what's playing (label only) |
| **Show now** | Display the card immediately |
| **Reload config** | Re-read `NowPlaying.config.psd1` and apply it live — no restart |
| **Restart** | Relaunch the process |
| **Exit** | Shut down and remove the icon |

The cards themselves are interactive: **hover to keep one up** — the fade countdown pauses while the pointer is over it, and restarts fresh when you leave — and **click to dismiss** it immediately. Both are derived from the cursor position on each poll rather than from WPF's `MouseEnter`/`MouseLeave`/`MouseDown`, which proved unreliable on these windows (topmost, non-activating, layered): `MouseLeave` was observed firing about a second after entry with the pointer completely stationary. The windows carry `WS_EX_NOACTIVATE`, so clicking one never pulls focus from what you were typing in.

A pinned tray card (`TrayAlwaysVisible`) ignores both — it has no countdown to pause and is meant to stay up.

Windows 11 puts new tray icons in the hidden overflow by default. Click the `^` chevron and drag it onto the taskbar to keep it visible — there's no supported way for an app to promote itself.

Running `NowPlaying.vbs` again also restarts it, so double-clicking it after editing the config is equivalent to the menu's Restart. It identifies the running instance from the PID in `nowplaying.pid` rather than by scanning command lines, so unrelated processes that merely mention the script name are never touched.

## Configuration

Edit `NowPlaying.config.psd1`, then hit **Reload config** on the tray icon. Every setting is documented inline.

That file is gitignored — the repo tracks `NowPlaying.config.example.psd1` instead, and the script copies it into place on first run. So your settings stay yours and never show up as repository changes.

| Setting | Default | Notes |
|---|---|---|
| `Mode` | `Tray` | `Tray`, `Overlay`, or `Both` |
| `PollMs` | `350` | How often to sample SMTC |
| `OverlayAnchor` | `TopLeft` | `TopLeft`/`TopCenter`/`TopRight`/`BottomLeft`/`BottomCenter`/`BottomRight`/`Center` |
| `OverlayOffsetX` | `24` | Inset from the anchored left/right edge |
| `OverlayOffsetY` | `24` | Inset from the anchored top/bottom edge |
| `OverlayScale` | `1.5` | Size multiplier; `1.0` is the base layout |
| `OverlayHoldMs` | `3000` | Time on screen before fading |
| `ShowAlbum` | `$false` | Add the album on a third line (overlay only) |
| `TrayGap` | `8` | Gap between popup and the first tray icon |
| `TrayScale` | `1.0` | Size multiplier |
| `TrayHoldMs` | `4000` | Time on screen before fading; ignored when pinned |
| `TrayAlwaysVisible` | `$false` | Keep the tray card up permanently instead of fading |

Set `TrayAlwaysVisible = $true` for a persistent readout: the card appears at startup, updates in place as tracks change, and never hides. It re-anchors every poll, so it holds position as tray icons come and go and stays above the taskbar.

Offsets are insets from whichever edges the anchor implies, so the card stays put across resolution and monitor changes. Centered axes ignore their offset.

`ShowAlbum` is overlay-only — the tray card is sized to sit inside the taskbar and has no room for another line. It shows the album name with no release year: SMTC exposes no such field, so no media app can supply one. Its complete set is `AlbumArtist`, `AlbumTitle`, `AlbumTrackCount`, `Artist`, `Genres`, `PlaybackType`, `Subtitle`, `Thumbnail`, `Title`, `TrackNumber`. A year would require an external lookup such as MusicBrainz.

Settings can also be passed on the command line to try a value without editing the file — these win over the config file:

```powershell
powershell -File NowPlaying.ps1 -Mode Overlay -OverlayAnchor Center
```

The tray popup deliberately has no anchor setting: it locates the notification area every time it appears and right-aligns against it, so it tracks correctly as tray icons come and go.

## Layout

The root holds only what you interact with; everything else lives in `src/`.

```
NowPlaying.vbs                     start / restart - the only thing to run
NowPlaying.config.psd1             your settings (created on first run)
README.md  LICENSE
src/
  NowPlaying.ps1                   poll loop, both windows, tray icon
  NowPlayingReader.cs              SMTC reader - title, artist, status, art
  build.ps1                        compiles the reader
  NowPlaying.config.example.psd1   settings template
docs/                              screenshots
```

Build output (`NowPlayingReader.dll`) and runtime scratch (`nowplaying.pid`, `nowplaying-error.log`) are written into `src/` and gitignored, so they never clutter the root either.

## Notes from building it

A few things that weren't obvious, recorded in case they save someone else the time.

**The reader is C# because PowerShell can't do it.** PowerShell 5.1 cannot project the WinRT stream interfaces — `IRandomAccessStreamWithContentType` comes back as a bare `System.__ComObject`, so the album-art stream is unreadable from script. Casting to the interface fails, and forcing the projection with `[Type, Assembly, ContentType=WindowsRuntime]` doesn't help. Compiled against `Windows.winmd` it's routine.

**`Add-Type` can't reference a `.winmd`** — it tries to load it as a normal assembly and fails with `HRESULT 0x80131047`. `build.ps1` drives `csc.exe` directly instead, and also needs the .NET Framework facade assemblies, since `Windows.winmd` references `System.Runtime`.

**Async deadlock on the UI thread.** The reader is called from the WPF dispatcher thread, which has a `SynchronizationContext`. Awaiting directly schedules the continuations back onto that thread while `Wait()` is blocking it — a deadlock that surfaces only as a silent timeout returning `null`. Fixed with `Task.Run` plus `ConfigureAwait(false)`.

**`Topmost = $true` on an already-topmost window is a no-op.** The property doesn't change, so no `SetWindowPos` is issued and the window keeps its slot in the topmost band. The taskbar is itself topmost, so anything that raises it — clicking it, re-pinning icons — leaves the tray popup stranded behind it, invisible. Re-asserting `HWND_TOPMOST` via `SetWindowPos` on every show is what actually lifts it.

**Transport glyphs are vector `Path` geometry**, not an icon font, so there's no dependency on Segoe MDL2 being installed and they scale cleanly with the `LayoutTransform`.

**Scaling uses `LayoutTransform`, not `RenderTransform`**, so `SizeToContent` measures the scaled size and the window fits it exactly instead of clipping.

## Uninstall

Delete the startup shortcut and the folder. It writes nothing else — no registry keys, no AppData.

## License

MIT
