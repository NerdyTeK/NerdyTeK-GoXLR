# What's new

## 2026-12-22: NerdyTeK GoXLR 0.8.13

- **Fixed: the live mic level bar on the Mic page only ever showed empty or full.** It follows your voice now.
- **A new icon of its own,** on the taskbar and by the clock.
- Your settings are kept.

## 2026-12-21: NerdyTeK GoXLR 0.8.12

- **Clearer mic mute:** the red edge and the "MIC MUTED" sign now mean your mic is muted to everything. A mute to only some outputs (for example stream only) shows amber, with a "!" on the small bar, so you can tell the two apart.
- Mute buttons wait for GoXLR Utility to confirm a change and show "Pending" until it does.
- Scenes remember exactly how each fader was muted and put it back the same way. If a fader controls a different channel than when you saved the scene, the scene is skipped and the app tells you why.
- Preview can never line up anything to send to your GoXLR.
- Loading or saving a profile now says "requested", and checks that nothing changed while the question was open.
- With Live on and GoXLR Utility closed, your game scene no longer runs again every few seconds, and Undo is kept.
- Your settings are kept.

## 2026-12-14: NerdyTeK GoXLR 0.8.11

- **The small bar remembers your second screen:** a small bar left on a screen to the left of (or above) your main one used to jump back to the main screen every time the app started. It now stays where you put it.
- Your settings are kept.

## 2026-12-07: NerdyTeK GoXLR 0.8.10

- **Much less memory:** it now hands back memory it isn't using, so it sits around 100 MB instead of about 280 MB.
- **The Windows page doesn't stall:** program names are looked up once and remembered, instead of every 2 seconds.
- **The big window's X can't be hidden:** while you use the big window it sits above the small bars.
- Your settings are kept.

## 2026-12-06: NerdyTeK GoXLR 0.8.9

- **Your settings can't be lost to a crash:** settings are saved to a temp file first and then swapped in. If the file is ever damaged, it's kept as a copy instead of being overwritten, so your scenes, game rules and saved looks are safe.
- **Opening it again while it's open** brings the open window forward, and it now re-reads the Live setting when it does.
- Your settings are kept.

## 2026-12-03: NerdyTeK GoXLR 0.8.8

- **American spelling on screen:** every label, tooltip and message now uses American spelling.
- Nothing else changed. Your settings are kept.

## 2026-12-03: NerdyTeK GoXLR 0.8.7

- **Stays on top everywhere:** when the small bar follows the NerdyTeK Music bar to another screen or over another window, it now puts itself back on top. Before, it could end up hidden behind a browser.
- **Moves with the Music bar:** while you drag the Music bar, the linked small bar follows it closely instead of trailing behind. (Needs NerdyTeK Music 1.9.2 for the full effect.)
- Fixed: the bar could keep an old place if it read the Music bar's position at the exact moment it was being saved.

## 2026-12-03: NerdyTeK GoXLR 0.8.5

- **Small bar sliders:** the color bar on each fader tile is now a slider. Drag it to set the fader.
- **Mute button on every tile:** a small speaker button next to the percent mutes or unmutes that fader.
- **Smoother scrolling:** the mouse wheel moves a fader 2% a notch, 5% when you spin it fast, and lands on whole numbers.
- **Link button:** while NerdyTeK Music is running, a link button on the small bar unlinks it from the Music bar or links it again. Dragging the bar away also unlinks it, so nobody is forced to keep the two together.
- **"Small" does what it says:** it puts the big window away and shows the small bar.
- Fixed: the two animation sliders on the Lights page could go past what the GoXLR accepts.

## 2026-12-03: NerdyTeK GoXLR 0.8.3

- The small bar now fades like the NerdyTeK Music bar: see-through until your mouse is on it. If Music is installed it uses the same amount of fade. Settings has a switch for it.

## 2026-12-03: NerdyTeK GoXLR 0.8.2 (first public beta)

- A small bar with your four faders and your mic that floats on top of your game or stream. Scroll on a fader to change it, click it to mute.
- A big window one click away: mixer, routing, mic, effects, lights, sampler, scenes, Windows sound, settings.
- Windows page: every program's own volume and mute, live level bars, and your playback and recording devices.
- Looks: follows NerdyTeK Music if you use it, plus 25 others. The edge turns red while your mic is muted.
- Pairs with NerdyTeK Music: the small bar sits right under the Music bar and moves with it.
- Help built in (the ? button) and Settings > Report a problem.
- Starts in Preview, which cannot change your sound. Live control is off until you turn it on.
