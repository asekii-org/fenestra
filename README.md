# fenestra

Desktop windows on Wayland with no toolkit, for Crystal. A window shows
pixels, GPU buffers or OpenGL drawing, and hands out full keyboard and mouse
input, input method text, clipboard, drag and drop, cursors, pointer locking,
and screenshots and GIF recordings of itself. Besides windows and dialogs
there are popups, layer surfaces (panels, docks, wallpapers, overlays),
subsurfaces and session lock surfaces.

Linux and Wayland only.

## Installation

Add the dependency to your `shard.yml`:

```yaml
dependencies:
  fenestra:
    github: asekii-org/fenestra
```

System libraries: `wayland-client`, `wayland-egl`,
`xkbcommon` and `egl`.

## Usage

```crystal
require "fenestra"

window = Fenestra::Window.new("Hello", 640, 400)
until window.should_close?
  window.wait_events
  window.each_event do |event|
    case event
    when Fenestra::KeyEvent
      window.close_requested if event.key.escape?
    when Fenestra::MousePressEvent
      puts "#{event.button} pressed at #{event.x}, #{event.y} (click #{event.count})"
    end
  end
  pixels = Bytes.new(window.pixel_width * window.pixel_height * 4, 255_u8)
  window.blit(pixels, window.pixel_width, window.pixel_height)
end
window.close
```

### Surfaces

Every kind of surface is a `Surface`, sharing events, drawing, input and
capture; the sections below apply to each.

| Type           | What                                                              |
|----------------|-------------------------------------------------------------------|
| `Window`       | a desktop window, or a dialog with `parent:` (and `modal:`)       |
| `Popup`        | a menu or tooltip placed against a window, popup or layer surface |
| `LayerSurface` | a panel, dock, wallpaper or overlay stuck to screen edges         |
| `Subsurface`   | a surface inside another one, moved with it                       |
| `LockSurface`  | a screen's surface while a `SessionLock` holds                    |

`Fenestra.outputs` lists the screens as `Output`s (`name`,
`description`, `make`, `model`, `x`, `y`, `width`, `height`, `pixel_width`,
`pixel_height`, `refresh_rate`, `scale`, `connected?`); a surface's `outputs`
are the screens it shows on. `Edges` (`Top`, `Bottom`, `Left`, `Right`)
names sides of a window or screen.

Constructors for the common uses fill in the options; `new` takes them all:

```crystal
Fenestra::Window.dialog(window, "Confirm", 300, 150)      # modal, above its parent
Fenestra::Popup.menu(window, 160, 200, at: {x, y, 1, 1})  # closed by a click elsewhere
Fenestra::Popup.tooltip(window, 120, 24, at: {x, y, w, h})
Fenestra::LayerSurface.panel(:top, 32)                    # keeps its space free of windows
Fenestra::LayerSurface.wallpaper(output)
Fenestra::LayerSurface.overlay(400, 200)                  # centered above all windows
```

Closing a surface closes the popups and subsurfaces on it first.

### Events

Events queue up per window. Take them with `#each_event`, `#poll_event` or
`#drain_events`; `#wait_events(timeout)` blocks until some arrive, and
`#wake` ends that wait from any thread. `Event` is the union of all types.

`#watch(fd, ready) { |ready| }` adds a file descriptor to that wait: the
block runs when it is ready to read or write (or hung up) and the wait
returns. `#unwatch(fd)` removes it.

Taking events also updates state lookups: `#key_down?`, `#key_pressed?` and
`#key_released?` (edges since the previous take), `#mouse_down?`,
`#mouse_pressed?`, `#mouse_released?`, `#mouse_buttons`, `#mouse_position`,
`#mouse_inside?`, `#mods`, `#focused?`. Callbacks registered with
`window.on(KeyEvent) { |e| ... }` (or any event type, or `Event`) run while
events are taken.

| Event                                  | When                                                                                                    |
|----------------------------------------|---------------------------------------------------------------------------------------------------------|
| `KeyEvent`                             | key press, repeat or release: logical `key`, `physical` key, `mods`, Linux `code`, XKB `keysym`, `text` |
| `TextEvent`                            | text typed, by keys or committed by the input method                                                    |
| `PreeditEvent`                         | input method composition in progress                                                                    |
| `MousePressEvent`, `MouseReleaseEvent` | mouse button, with click `count`                                                                        |
| `MouseMotionEvent`                     | pointer moved                                                                                           |
| `ScrollEvent`                          | scrolling                                                                                               |
| `MouseEnterEvent`, `MouseLeaveEvent`   | pointer entered or left the window                                                                      |
| `RelativeMotionEvent`                  | raw mouse movement while the pointer is locked or `relative_motion` is on                               |
| `FocusEvent`                           | keyboard focus gained or lost                                                                           |
| `ResizeEvent`                          | size or scale changed                                                                                   |
| `StateEvent`                           | maximized, fullscreen, activated, tiled edges, suspended or decorated changed                           |
| `PointerLockEvent`                     | pointer lock taken or lost                                                                              |
| `DragEvent`, `DropEvent`               | data dragged over or dropped on the window                                                              |
| `DragSourceEvent`                      | progress of a drag started with `offer_drag`                                                            |
| `FrameEvent`                           | good time to draw the next frame                                                                        |
| `CloseEvent`                           | the user asked to close the window, or the compositor dismissed a popup or layer surface                |

### Mouse events

Mouse events carry the data of kitty's detailed mouse reporting protocol.
All include `MouseEvent`, so `when MouseEvent` matches every one:

- `serial`: identifies the event; never 0, unique among recent events.
- `x`, `y`: position in logical pixels from the window's top left corner,
  negative left of or above it while a held button grabs the pointer.
- `buttons`: `MouseButtons` held after the event; a press includes its
  button, a release does not.
- `mods`: `Mods` held: shift, alt, control, super, hyper, meta, caps lock,
  num lock (the bits of the kitty protocols, in that order).
- `time`: when the system saw the input, as a `Time::Span`; only differences
  mean something and times never decrease.

Buttons are numbered 1 left, 2 middle, 3 right, 4 back, 5 forward, 6–8
further buttons. Presses and releases carry `button` and `count`: successive
presses of one button within 400 ms and 4 pixels count up without limit, and
a release has the count of its press.

Enter and leave alternate, starting with enter. A press grabs the pointer
until every pressed button is released, and every reported press gets its
release. When the pointer is taken away while buttons are held, by drag and
drop for instance, the releases come right before the leave.

`start_drag(text = nil, paths = [] of String)` drags text and files out of
the window while a button is held in it; it returns false when no drag can
start. The system takes the pointer, so the release and leave arrive at
once, and the drop lands as a `DropEvent` on whatever window receives it,
this one included.

### Drag and drop by MIME type

`DragEvent` carries the `phase` (enter, move, leave), the position, `files?`,
the `mimes` the source offers and the `actions` (`DragAction` flags `Copy`,
`Move`, `Ask`) it allows. By default the window accepts files or text, copying,
and reads the drop itself into `DropEvent#paths` and `#text`. To choose:

- `accept_drag(mime, actions, preferred)` while the drag is over the window
  tells the source which type the window would take (nil: none) and how.
- With `hold_drops = true` a drop arrives as a `DropEvent` with `held?` set,
  its `mimes` and no data. Read it with `read_drop(mime) { |bytes| }` (nil
  bytes on failure; reads run without blocking, any number of them), then
  `finish_drop(action)` (`DragAction::None` cancels) or `take_drop`, which reads
  files or text as without holding and queues the ordinary `DropEvent`. Only
  the latest held drop is kept.

`offer_drag(mimes, actions = DragAction::Copy)` starts a drag of any types
while a button is held, like `start_drag`, and reports through
`DragSourceEvent`: `status` `Target` (the `mime` the target would take, nil
none), `Action` (the `action` chosen), `Dropped`, `Request` (the target wants
`mime`: answer `request.reply(bytes)` or `request.fail`, once), then
`Finished` or `Cancelled`.

`ScrollEvent` adds:

- `dx`, `dy`: amount scrolled; positive `dy` towards the end of the content
  (wheel down), positive `dx` right, natural scrolling already applied.
- `unit`: `ScrollUnit::Wheel` (120 to a wheel click; high resolution wheels
  send parts) or `ScrollUnit::Pixels` (logical pixels).
- `source`: `Unknown`, `Wheel`, `Finger`, `Continuous`, `WheelTilt`.
- `phase`: `None` for wheels; `Began`, `Continued`, `Ended` over a touchpad
  or continuous gesture; `Cancelled` when the pointer leaves mid-gesture.
  Phase-only events have both deltas 0.
- `momentum?`: kinetic scrolling (Wayland compositors send none).
- `inverted?`: the deltas run against the physical movement.

### Drawing

- `blit(rgba, width, height)`: shows straight-alpha RGBA rows, top row first.
- `present(dmabuf) { released }`: shows a GPU buffer without copying; the
  block runs once the compositor no longer reads it. `Dmabuf.new(width,
  height, fourcc, planes, modifier)` describes it. `dmabuf?` tells whether
  the compositor takes them (headless software compositors may not).
- `create_gl_context(GLHints.new(...))`, `make_current`, `swap_buffers`,
  `swap_interval=`, `Fenestra.gl_proc_address(name)` for OpenGL. The EGL
  and GL bindings come from the [gfxutil](https://github.com/asekii-org/gfxutil)
  shard; `GfxUtil::GL.load` with `gl_proc_address` gives typed GL calls.

Sizes are logical pixels; `pixel_width`, `pixel_height` and `scale` give the
buffer size to draw at.

### Window

`title=`, `min_size`, `max_size`, `resizable=`, `fullscreen=`, `maximized=`,
`minimize`, `activate`, `request_attention` (urgent, without the focus), `request_activation_token { |token| }` (XDG activation token
for another program, nil when unsupported), `close_requested`, `close`.

- Decorations: `Window.new(..., decorated: false)` or `decorated=` asks the
  compositor for no title bar and border; `decorated?` tells what it chose
  (compositors may ignore the request either way; GNOME never decorates).
  An undecorated window draws its own and calls `start_move`,
  `start_resize(edges)` and `show_window_menu(x, y)` from a button press.
- `fullscreen(output)` goes fullscreen on that `Output` (nil lets the
  compositor pick); `fullscreen = false` leaves it.
- State: `maximized?`, `fullscreen?`, `activated?`, `tiled` (`Edges`
  touching other windows or the screen edge), `suspended?` (hidden, draw
  nothing), `capabilities` (`Window::Capabilities`: `WindowMenu`,
  `Maximize`, `Fullscreen`, `Minimize` the compositor offers), `bounds`
  (largest useful size, or nil).
- Dialogs: `Window.dialog(parent, title, w, h)` opens a modal one.
  `parent:`/`parent=` stacks a window over another; `modal:`/
  `modal=` blocks input to the parent. `export_handle` returns a string
  another program passes to `parent_handle=` to parent its window across
  processes (nil when unsupported).
- `icon = "name"` sets an icon theme name, `icon(rgba, size)` a square
  image; `tag("main", "Main window")` tells the compositor which of the
  program's windows this is, for its rules.

### Popups

```crystal
menu = Fenestra::Popup.menu(window, 160, 200, at: {x, y, 1, 1})
submenu = Fenestra::Popup.menu(menu, 160, 120, at: {0, 40, 160, 20}, anchor: :top_right)
tip = Fenestra::Popup.tooltip(window, 120, 24, at: {x, y, w, h})
```

`menu` grabs, `tooltip` does not; both take `anchor:`, `gravity:` and
`offset:`, and `at:` is the `anchor_rect` of `new`.

A popup sits relative to its parent (`Window`, `Popup` or `LayerSurface`):
`anchor_rect` (`{x, y, width, height}` on the parent) and `anchor`
(`Popup::Anchor`, the point of that rect, default `BottomLeft`) give the
point; `gravity` (default `BottomRight`) the direction it extends; `offset`
shifts it. When it would leave the screen, `adjust` (`Popup::Adjust`
flags `SlideX`, `SlideY`, `FlipX`, `FlipY`, `ResizeX`, `ResizeY`; default
`SlideX | SlideY | FlipY`) moves it. `x`, `y` give the position the
compositor chose. `grab: true` (needs a recent key or button press)
dismisses it on a click elsewhere, the parent included: `CloseEvent`, then
`close` it. Keys may still go to the parent (sway), so handle them on both. `reposition(rect, width:, height:, ...)` moves an open popup.

### Layer surfaces

```crystal
bar = Fenestra::LayerSurface.panel(:top, 32)
wallpaper = Fenestra::LayerSurface.wallpaper(output)
launcher = Fenestra::LayerSurface.overlay(400, 200, keyboard: :exclusive)
corner = Fenestra::LayerSurface.new(200, 80, anchor: Fenestra::Edges[Top, Right])
```

`panel` stretches along one edge and keeps its space free of windows unless
`reserve: false`; `wallpaper` covers a screen behind all windows; `overlay`
sits above them, centered unless given an `anchor:`.

Needs a compositor with layer shell (KDE Plasma, sway, Hyprland, niri; not
GNOME): check `LayerSurface.supported?`. Options and setters: `layer`
(`Background`, `Bottom`, `Top`, `Overlay`), `anchor` (`Edges`), a size of
0 stretching between two anchored edges, `exclusive_zone` (space kept free
of windows; -1 ignores other zones), `margin` (`{top, right, bottom,
left}`), `keyboard` (`None`, `Exclusive`, `OnDemand`), `output` (nil: the
compositor picks), `namespace`; `resize(w, h)`.

`hide` takes the surface off the screen and `show` puts it back
(`hidden?`), as a drop-down terminal does: it keeps its settings, draws
nothing while hidden and gets a `ResizeEvent` when shown, so draw it
whole then. `show` sends the surface's settings again, as KWin forgets
them while it is hidden. Compositors drop the keyboard of a hidden surface; sway also
gives an `OnDemand` one no focus when it shows again while windows are
open, so a drop-down takes the keyboard `Exclusive` instead.

### Subsurfaces

```crystal
video = Fenestra::Subsurface.new(window, 320, 180, x: 16, y: 40)
```

A subsurface draws on its own inside its parent (any `Surface`):
`position(x, y)`, `resize(w, h)`, `place_above(sibling)`,
`place_below(sibling)` (the parent or its other subsurfaces), `sync=`
(drawing shows with the parent's next frame).

### Session lock

```crystal
lock = Fenestra::SessionLock.new
surfaces = Fenestra.outputs.map { |output| lock.surface(output) }
# draw a prompt, check the password, then
lock.unlock
```

For screen lockers; needs ext-session-lock (sway, Hyprland, niri, COSMIC;
not KDE Plasma or GNOME): check `SessionLock.supported?`. `new` raises
`Error` when refused. Each `LockSurface` covers its screen. The session
stays locked if the program exits without `unlock`. `finished?` turns true
when the compositor ends the lock.

`blur = true` asks the compositor to blur what shows through the window's
translucent pixels (`ext-background-effect-v1`, or KDE's blur protocol on
KWin); the compositor sets the strength. `blur?` returns whether the
compositor took the request: false where neither protocol is offered.

`resize(width, height)` makes the window another size, where the compositor does
not set it.

### Input

`cursor=` (`Cursor` shapes), `cursor_image(rgba, w, h, hot_x, hot_y)`,
`cursor_visible=`, `pointer_lock=`, `pointer_confine=`, `relative_motion=`,
`text_input=` (input method on), `text_cursor(x, y, w, h)`, `clipboard`,
`clipboard=`, `primary_selection` / `primary_selection=` (the text last
selected, pasted with the middle button; `primary_selection?` is false
where the compositor has none), data of any type with `set_clipboard({mime => bytes})`,
`clipboard_mimes` and `clipboard(mime)` (and `set_primary_selection`,
`primary_selection_mimes`, `primary_selection(mime)`), `start_drag(text, paths)`, `offer_drag(mimes, actions)`,
`accept_drag`, `hold_drops=`, `read_drop`, `finish_drop`, `take_drop`. `Combo.parse("ctrl+shift+f12")` and `Combo#matches?(event)`
match shortcuts.

### Light and dark

`Portal.open` reads the desktop's color scheme from the XDG desktop portal
(`org.freedesktop.appearance color-scheme`) on the D-Bus session bus; no
D-Bus library is needed. Watch `fd` in your poll loop and call `receive`
when it is readable; it returns true when the scheme changed.

```crystal
if portal = Fenestra::Portal.open
  portal.color_scheme # => Fenestra::Portal::ColorScheme::Dark (Default, Light; nil until known)
  # when portal.fd is readable:
  apply(portal.color_scheme) if portal.receive
end
```

`open` waits up to `timeout` (500 ms) for the answer; a later one comes
through `receive`. It returns nil without a session bus or when the bus
says no portal runs. `Default` is "no preference", the light mode of most
desktops.

### Screenshots and recordings

F12 saves a PNG screenshot, Shift+F12 starts and stops a GIF recording, both
into `captures` (default `.`). Change the keys with `screenshot_key=` and
`record_key=` (nil turns one off). Programs call `screenshot(path)`,
`record(path)`, `stop` and `recording?`.

Environment variables, for tests:

| Variable                   | Effect                                          |
|----------------------------|-------------------------------------------------|
| `FENESTRA_SCREENSHOT=path` | save a screenshot at close                      |
| `FENESTRA_RECORD=path`     | record from the first frame until close         |
| `FENESTRA_CLOSE=seconds`   | request closing that long after the first frame |

## License

MIT
