# Tiny Mouse Jiggler <!-- agentfence-smoke-test -->

A small macOS menu-bar app that keeps the pointer moving after the mouse has been idle. It posts real macOS mouse-move events so browsers and web apps can observe coordinate changes.

## Demo

![Tiny Mouse Jiggler menu bar demo](images/demo_1.gif)

![Browser coordinate movement demo](images/demo_2.gif)

## Behavior

- Starts enabled.
- Waits until the mouse has been still for 3 seconds.
- Moves the pointer around a small 5 px radius circle at 60 Hz.
- Uses HID mouse-move events first, with a Core Graphics fallback.
- Stops resetting the idle timer for its own tiny movements.
- Gives control back as soon as macOS reports real mouse, scroll, drag, or click input.
- Menu-bar icon can turn the jiggler on or off.
- Global shortcut: `Control` + `Option` + `Command` + `J`.

## Permissions

macOS may require Accessibility or Input Monitoring permission before injected mouse events are delivered. If prompted, allow Tiny Mouse Jiggler in System Settings, then relaunch the app.

If the cursor moves but browser coordinates do not update, remove any old Tiny Mouse Jiggler entry from System Settings, open the rebuilt app bundle, grant the requested permission, and relaunch it.

## Run

```sh
swift run TinyMouseJiggler
```

The app lives in the macOS menu bar. Quit it from the menu-bar menu.

## Build an app bundle

```sh
sh scripts/build-app.sh
open dist/TinyMouseJiggler.app
```

The build script creates and ad-hoc signs the app bundle in `dist/`.
