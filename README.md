# Steam Accessible

An applet that makes Steam run accessibly on the Mac with VoiceOver.

## Setup

1. Download Steam Accessible from [the latest release](https://github.com/rashadnaqeeb/steam-accessible/releases/latest).
2. Copy the app into your Applications folder.
3. Always start Steam using Steam Accessible, not Steam itself. The first time Steam Accessible has to restart Steam, macOS asks whether it may control Steam; allow it.
4. In Steam, turn off starting Steam at login. Steam's settings open with Command + comma.
5. Optionally, to have Steam start accessibly whenever you restart your computer, add Steam Accessible as a login item in System Settings, under General, Login Items & Extensions.
6. Enjoy.

## What it does

Steam Accessible starts Steam with two settings:

- `-cef-force-accessibility` makes Steam's interface readable by VoiceOver.
- `-gamepadui` starts Steam in Big Picture mode.

If Steam is already running without them, Steam Accessible restarts it with them.

It also stops Steam from jumping to the front on its own, for example when a game starts or quits. Steam still comes to the front once when it starts, and whenever you switch to it yourself. If Steam restarts itself, for example to install an update, Steam Accessible notices and restarts it once more so this keeps working.

It also takes over `steam://` links, so game shortcuts and Steam links from your browser start Steam accessibly too.

## Uninstalling

Run this in Terminal:

```
"/Applications/Steam Accessible.app/Contents/Resources/steam-a11y.sh" uninstall
```

This puts your game shortcuts back, returns `steam://` links to Steam, and deletes Steam Accessible.
