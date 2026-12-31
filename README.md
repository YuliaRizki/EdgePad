# EdgePad

A tiny Mac menu bar app that turns the edges of your trackpad into controls for volume, brightness and music.

![The blue light and the small messages](preview.png)

Tap the Command key twice, quickly. The Caps Lock light and a blue light on the screen show for 2 seconds: the edges are on.

- **Right edge** of the trackpad: slide up or down for volume
- **Left edge**: slide up or down for brightness
- **Top edge**: tap left for the previous song, middle for play/pause, right for the next song
- **Slide along the top edge**, either way: open the macOS screenshot bar

It stays on until you tap Command twice again. The lights then show for 2 seconds once more: the edges are off.
The icon in the menu bar is bright while the edges are on. Its menu can switch them too, and has "Show me how", "Open at login" and Quit.

If Caps Lock is already on, EdgePad leaves it alone and shows only the light on the screen.
`EdgePad --open-at-login` makes it open by itself after a restart.

## Install

You need a MacBook with Apple silicon (M1 or newer) and macOS 14 or newer. So far it has been tried on one Mac, with macOS 27.

1. Download `EdgePad.zip` from the [latest release](https://github.com/YuliaRizki/EdgePad/releases/latest) and open it.
2. Move `EdgePad.app` to your Applications folder and open it.
3. The app is not checked by Apple (not notarized), so macOS will stop it the first time. Only if you trust it, go to
   System Settings > Privacy & Security and click **Open Anyway**.

Or build it yourself, see below. EdgePad asks for no permissions.

## Privacy

EdgePad does not use the internet and saves only its on/off setting. It checks whether Command is down and
how many times and how recently keys and mouse buttons were pressed, never which key. It reads the trackpad only
while the edges are on.

## Build

Run `./build.sh`. It needs Xcode, and puts the app in `~/Applications/EdgePad.app`.
It is signed for this Mac only; set `EDGEPAD_SIGN` to use a certificate.

## Files

- `Sources/Logic.swift`: double tap, edges, slides, taps, timing (no system calls)
- `Sources/SelfTest.swift`: checks for the logic, run with `EdgePad --self-test`
- `Sources/System.swift`: Command key, volume, brightness, music, trackpad, pointer
- `Sources/Overlay.swift`: the blue light and the small pill
- `Sources/App.swift`: menu, help window, edge mode
- `Sources/Diagnose.swift`: checks on a real Mac (`--diagnose <file> --plan <steps>`), and the app icon

## Good to know

Trackpad, brightness and music use private parts of macOS (MultitouchSupport, DisplayServices, MediaRemote).
A macOS update could break them. To remove EdgePad, turn off "Open at login", quit it, and delete the app.
The song buttons control the app macOS sees as playing, which can be a browser. The Caps Lock light works by switching
Caps Lock on for 2 seconds; it goes back as soon as you type, but the first letter may be a capital.

## License

MIT, see `LICENSE`.
