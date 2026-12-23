<p align="center"><img src="docs/tek.png" width="96" alt="The TeK logo"></p>

<h1 align="center">NerdyTeK GoXLR <sup>beta</sup></h1>

<p align="center">▶ <a href="https://youtu.be/2jPUFPE1hp8"><b>Watch the full guide to all three audio apps (5 min)</b></a></p>
<p align="center"><a href="https://youtu.be/2jPUFPE1hp8?t=180">Jump to NerdyTeK GoXLR</a> · <a href="https://youtu.be/GKbp9LlBJrc">33-second film</a> · <a href="https://youtube.com/shorts/0D9K0Fo5xUQ">Short</a></p>

<p align="center">A small, clean control panel for the TC-Helicon GoXLR.<br>Your four faders and your mic in a little bar on top of your game, with everything else one click away.</p>

<p align="center"><a href="../../releases/latest"><b>Download the latest release</b></a> · made by TeK</p>

> [!WARNING]
> **This app is not finished.** It runs day to day on the maker's own GoXLR, but it is still being built and it can have errors. It has been tested on one full-size GoXLR on Windows 11. If something goes wrong, see [Found a problem?](#found-a-problem)

<p align="center"><img src="docs/img/bar.png" width="88%" alt="The small bar, linked under the NerdyTeK Music bar"></p>

<p align="center"><img src="docs/img/mixer.png" width="88%" alt="The Mixer page"></p>

<p align="center"><sub>Pictures are drawn with example names. Yours will show your own.</sub></p>

## What it does

> **Want both apps?** NerdyTeK Music and NerdyTeK GoXLR come together in one download: [NerdyTeK Apps](https://github.com/NerdyTeK/NerdyTeK-Apps/releases/latest). Each works alone, and they link when both are running.

- **A small bar:** four fader tiles (name, a bar in the fader's own color, its level) and a mic button. Scroll the mouse wheel on a fader to change it, click it to mute. It floats on top of games that run in Borderless or Windowed Fullscreen and never takes the keyboard away from the game.
- **A big window, one click away:**
  - **Mixer:** the four faders, the cough button and every channel's volume. A gear on each fader changes what it controls, what its mute button mutes and the name on its screen.
  - **Routing:** who hears what.
  - **Mic:** gain, noise gate, compressor, de-esser and the 10-band EQ.
  - **Effects:** the six presets, and reverb, echo, pitch, gender, megaphone, robot and hard tune.
  - **Lights:** every light on the GoXLR, quick looks that change them all at once, and Undo.
  - **Sampler:** the pads in banks A, B and C and how each one plays.
  - **Scenes:** save your whole mix under a name and bring it back with one click.
  - **Windows:** every program's own volume and mute, live level bars for each program and device, and a list of your playback and recording devices with which one is the default.
- **Looks:** 26 of them, including one that follows [NerdyTeK Music](https://github.com/NerdyTeK/NerdyTeK-Music), one whose color slowly flows, and one that takes the color of your GoXLR's lights. The edge of the window turns red while your mic is muted to everything, and amber when it is muted to only some outputs (for example stream only).
- **Pairs with NerdyTeK Music:** run both and the small mixer bar sits right under the Music bar and moves with it, so the two look like one tool. Each app works fine alone.
- **Help built in:** the **?** button shows what every button and icon does.

## What you need

- Windows 10 or 11, with the PowerShell that comes with Windows. Nothing to install for this app itself.
- A GoXLR or GoXLR Mini with its normal TC-Helicon driver.
- [GoXLR Utility](https://github.com/GoXLR-on-Linux/goxlr-utility) (free, open source). This app does not talk to the GoXLR directly. GoXLR Utility does, and this app is a remote control for GoXLR Utility.

GoXLR Utility and the official GoXLR App cannot both run at the same time. That is how the GoXLR works, not a choice made here.

## Start it

1. Download `NerdyTeK-GoXLR-….zip` from [Releases](../../releases/latest) and unzip it anywhere, for example your Desktop.
2. Double-click **Start NerdyTeK GoXLR.cmd**. The small bar opens. The arrows button on it opens the big window.

It starts in **Preview**. To look around with your own settings, put a *copy* of your profile (a `.goxlr` file from `Documents\GoXLR\Profiles`) in the app's `Preview` folder. Nothing in Preview can reach your GoXLR.

To control your GoXLR for real: install GoXLR Utility, close the official GoXLR App, load your profile in GoXLR Utility, then in this app open **Settings > Live control** and switch on **Control my GoXLR (Live)**. It asks before it turns on.

> [!IMPORTANT]
> **Run your game in Borderless Window or Windowed (Fullscreen) mode.** In exclusive Fullscreen the game draws over everything on the screen, including this bar.

## Is this safe for my sound?

Windows may warn about running a downloaded script. That's normal for any script, and this one is plain text you can open in Notepad and read. Here is everything it touches:

- **Your GoXLR:** only through GoXLR Utility on your own PC (`127.0.0.1`), and only while Live is on. It never touches the GoXLR driver and never edits `Documents\GoXLR`.
- **Windows sound:** the only things it can change are one program's volume and one program's mute, on the Windows page, when you move that slider or press that button. Those are the same two things the Windows volume mixer changes. It cannot change your default devices. The level bars only read the meters Windows already keeps.
- **The internet:** nothing. It never goes online.
- **Your files:** its settings and a log in `%APPDATA%\NerdyTeK`. If you use NerdyTeK Music, it reads that app's look and bar position from the same folder.
- **Your keyboard:** nothing, unless you switch on its hotkeys in Settings (they are off by default).

Closing the app never changes your sound. To go back to the official GoXLR App, close this app and GoXLR Utility and start the official app.

## Found a problem?

Open **Settings > Report a problem**. It builds one block of text: the app version, your Windows version, your settings, and the last lines of the app's log. It leaves out your Windows user name, your PC name and your GoXLR's serial number, and nothing is sent by itself. Copy it and paste it into a new [issue](../../issues/new), with a line about what went wrong and what you were doing.

If the app won't open at all, the log is at `%APPDATA%\NerdyTeK\goxlr.log`.

## License

© 2026 TeK (NerdyTeK). All rights reserved. Free to download, use and share as the original zip; not to be sold, or republished as someone else's, without permission. See [LICENSE.txt](LICENSE.txt).

GoXLR and TC-Helicon are the trademarks of their owner, and GoXLR Utility is its own open-source project. This app is not made or endorsed by any of them.
