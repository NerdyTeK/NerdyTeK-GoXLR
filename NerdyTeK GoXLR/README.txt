NerdyTeK GoXLR (beta)
A small, clean control panel for the TC-Helicon GoXLR. Made by TeK / NerdyTeK.

THIS APP IS NOT FINISHED. It works day to day on the maker's own GoXLR, but it is still being built and
it can have errors. If something goes wrong: Settings > Report a problem (see "If something goes wrong").


WHAT IT IS
  - A small bar with your four faders and your mic that floats on top of your game or stream.
  - A big window, one click away, with everything: mixer, routing, mic, effects, lights, sampler, scenes,
    Windows sound, settings.
  - It wears the same look as NerdyTeK Music if you use that too, and can sit right under the Music bar.

WHAT YOU NEED
  - Windows 10 or 11.
  - A GoXLR (full size or Mini) with its normal TC-Helicon driver installed.
  - GoXLR Utility (free, open source: github.com/GoXLR-on-Linux/goxlr-utility). This app does not talk to
    the GoXLR itself. GoXLR Utility does, and this app is a remote control for GoXLR Utility.
  - GoXLR Utility and the official GoXLR App cannot both run at once. That is a GoXLR rule, not ours.


IS IT SAFE FOR MY SOUND?
  - It never touches the GoXLR driver, never uninstalls anything, never edits Documents\GoXLR.
  - It starts in PREVIEW: it only shows a copy of a saved profile and cannot change anything.
  - LIVE is off until you switch it on in Settings, and it asks first.
  - On the Windows page the only things it can change are one program's volume and mute, the same two
    things the Windows volume mixer changes, and only when you move that slider or press that button.
    It cannot change your default devices.
  - Closing the app never changes your sound. Your GoXLR keeps doing what it was doing.


START IT
  Double-click "Start NerdyTeK GoXLR.cmd".
  The small bar opens. The arrow on it opens the big window.

FIRST TIME: PREVIEW
  Put a copy of your profile in the Preview folder next to the app (a .goxlr file, and a
  .goxlrMicProfile if you want the Mic page filled in). Your real profiles are in Documents\GoXLR.
  Copy them, do not move them. Now you can look around the whole app with nothing at risk.

GOING LIVE
  1. Install GoXLR Utility and close the official GoXLR App.
  2. In GoXLR Utility, load your profile and mic profile.
  3. In this app: Settings > Live control > "Control my GoXLR (Live)" > Yes.
  The pill at the top turns green and says Live. If GoXLR Utility is not running, nothing happens and
  the app shows the preview again.


THE SMALL BAR
  Grip (three lines)   Drag it, or any empty spot, to move the bar. Double-click the bar: the big window.
  Dot                  Green = Live. Orange = Preview.
  Fader tiles          Name, a bar in the fader's own color, its level, and a small speaker button.
                       Drag the color bar to set the fader, or scroll the mouse wheel on the tile
                       (2% a notch, 5% when you spin it fast). The speaker button mutes or unmutes.
  Mic icon             Plain = your mic is on. Red and crossed out = muted to everything.
                       Amber with a ! = muted to only some outputs (for example stream only).
                       Click to switch.
  Link icon            Only there while NerdyTeK Music is running. Click to unlink this bar from the
                       Music bar, or to link it again. Dragging this bar away also unlinks it.
  Arrows icon          More: opens the big window.
  Fade                 The bar goes see-through until your mouse is on it (Settings can turn that off).
  X                    Hides the bar while the big window is open. If the big window is closed, it closes
                       the app.

THE BIG WINDOW
  Mixer      The four faders, the cough button, every channel's volume. The gear on a fader changes what
             it controls, what its mute button mutes, and the name on its little screen.
  Routing    Who hears what. A lit square means that sound goes there (for example Music to Stream).
  Mic        Gain, noise gate, compressor, de-esser, 10-band EQ.
  Effects    The six presets, and reverb, echo, pitch, gender, megaphone, robot, hard tune.
  Lights     Every light. Quick looks change them all at once. Undo puts them back.
  Sampler    Pads in banks A, B and C and how each one plays.
  Scenes     Save your whole mix under a name; one click brings it back. "Back to how it was when I
             opened" is always there.
  Windows    Every program's own volume and mute, a green bar showing how loud each program and device is
             right now, and your playback and recording devices with which one is the default.
  Settings   Looks, colors that react, Live control, linking with NerdyTeK Music, help and reports.

  "Save to profile" (top of the Mixer): changes work straight away, but they are only kept for next time
  when you press this.

  The ? at the top right, or Settings > How to use, shows what every icon does.


LOOKS
  "Same as NerdyTeK Music" follows whatever look and color NerdyTeK Music is set to. Then the eight
  NerdyTeK looks, nine louder ones, Rainbow (the color slowly flows), My GoXLR (takes the color of your
  GoXLR's lights), and six soft glass looks.
  Colors that react: the edge turns red while your mic is muted to everything, and the color follows
  the fader you are moving. A mute to only some outputs (for example stream only) shows amber
  instead. Both are on-screen only and can be switched off.


USING IT WITH NerdyTeK Music
  Each app works on its own. If both are running and "Link with NerdyTeK Music" is on (Settings), the
  small bar sits right under the Music bar and moves with it, so the two look like one tool.
  For games: use Borderless or Windowed Fullscreen. True exclusive full screen hides every overlay.


IF SOMETHING GOES WRONG
  Settings > Report a problem. It builds one block of text: the app version, your Windows version, your
  settings, and the last lines of the app's log. It has no passwords, no Windows user name, no PC name
  and no GoXLR serial number. Nothing is sent by itself: you copy it (or save it to your Desktop) and
  paste it into a new issue at
  github.com/NerdyTeK/NerdyTeK-GoXLR/issues (the window has a button that opens that page).
  If the app will not open at all, the log is at %APPDATA%\NerdyTeK\goxlr.log.

GOING BACK TO THE OFFICIAL APP
  Close this app and GoXLR Utility, then start the official GoXLR App. Nothing of yours was changed, so it
  picks up where it left off.


WHERE IT KEEPS THINGS
  %APPDATA%\NerdyTeK\goxlr.json   your settings for this app
  %APPDATA%\NerdyTeK\goxlr.log    its plain-text log
  Nothing else. To remove the app, delete its folder and those two files.

NerdyTeK GoXLR is not made by, or connected to, TC-Helicon. GoXLR Utility is its own open-source project.
