# fenestra for agents

Crystal shard: toolkit-free Wayland windows with pixels, dma-buf or OpenGL
output and full keyboard/mouse input. Linux + Wayland only (no X11).

## Install and require

```yaml
dependencies:
  fenestra:
    github: asekii-org/fenestra
```

Needs system libs `wayland-client`, `wayland-egl`,
`xkbcommon`, `egl`. `require "fenestra"`; everything is under
`Fenestra`.

## Built on `WindowUtil::Window`

`Connection` owns one `WindowUtil::Window::App`, and each `Surface` one
`WindowUtil::Window` (`native`). windowutil handles roles, configures, seats,
cursors, clipboard and drags; the files in `connection/` translate its
events into fenestra's. Handlers only queue events and never run user code.
`App#step` cannot nest, so `watch` blocks run after it returns.

## Minimal loop

```crystal
window = Fenestra::Window.new("Title", 640, 400)
until window.should_close?
  window.wait_events(16.milliseconds)
  window.each_event { |event| ... }
  window.blit(rgba, window.pixel_width, window.pixel_height)
end
window.close
```

## Surface kinds

All share the `Surface` base (events, drawing, input, capture, `close`):

- `Window.new(title, w, h, resizable:, decorated:, app_id:, parent:, modal:)`;
  `Window.dialog(parent, title, w, h, modal: true, ...)`.
  `decorated: false`/`decorated=` asks for no title bar or border;
  `decorated?` is the compositor's answer (sway honors it only for floating
  windows; GNOME never decorates). Undecorated windows draw their own and
  call `start_move`, `start_resize(Edges)`, `show_window_menu(x, y)` from a
  button press. `fullscreen(output)`; `parent=`, `modal=` for dialogs;
  `export_handle`/`parent_handle=` for cross-process parents; `icon=`,
  `icon(rgba, size)`, `tag(tag, description)`.
- `Popup.new(parent, w, h, anchor_rect:, anchor:, gravity:, adjust:,
  offset:, grab:)`; `Popup.menu(parent, w, h, at:)` grabs,
  `Popup.tooltip(parent, w, h, at:)` does not; parent is `Window`, `Popup`
  or `LayerSurface`. sway sends a grabbing popup no keyboard focus: keys
  stay on the parent. Position in `x`/`y` after `new`. Dismissal by the compositor gives `CloseEvent`;
  call `close`. `reposition` raises `Error` on xdg_wm_base < 3.
- `LayerSurface.new(w, h, layer:, anchor: Edges, exclusive_zone:, margin:,
  keyboard:, output:, namespace:)`; `supported?` first (`Error` otherwise).
  Size 0 needs both opposite edges anchored (`ArgumentError`).
  Presets: `panel(edge, thickness, reserve: true)` (one edge only),
  `wallpaper(output)`, `overlay(w, h)`. Several edges are
  `Edges[Top, Left]`; symbols do not combine with `|`.
  `hide` attaches no buffer (unmaps; `blit`, `present` and
  `swap_buffers` then do nothing, `@unmapped` in `Surface`), `show`
  commits again and waits for the configure (`ResizeEvent` follows);
  `hidden?`. sway's `arrange_layers` drops the focus of any non-exclusive
  layer surface, so an `OnDemand` one shown again under windows stays
  unfocused.
- `Subsurface.new(parent, w, h, x:, y:, sync:)`; `position`, `resize`,
  `place_above`/`place_below` (parent or sibling subsurface only).
- `SessionLock.new` (blocks until locked; `Error` if unsupported or
  refused), `surface(output) : LockSurface`, `unlock`. Lock surfaces get
  their size from the compositor (`ResizeEvent`). KWin and GNOME lack it.
- `Fenestra.outputs : Array(Output)`; `Surface#outputs` the screens a
  surface is on.
- `Portal.open(timeout = 500.milliseconds, address = $DBUS_SESSION_BUS_ADDRESS)
  : Portal?` reads `color-scheme` (`color_scheme : ColorScheme?`, nil
  until the portal answered); call `receive` when `fd` is readable (true
  when the scheme changed). Pure Crystal D-Bus over the bus socket:
  `ReadOne`, else `Read` on old portals, plus `SettingChanged`. A bus
  reporting no portal (`ServiceUnknown`) closes it (`closed?`); unwatch
  `fd` then. Specs: `spec/platform/portal_spec.cr` (a fake bus in a fiber).
- `LibSys` (`lib/sys.cr`) holds `dup` and `memfd_create`: a C function
  bound twice with different types fails to compile, so bind them only
  there. `poll` and `ppoll` are bound by windowutil and poltergeist; use
  `Wayland::LibPoll.poll` with `Wayland::LibPoll::PollFd`.
- `Fenestra::Wayland` is `WindowUtil::Wayland`, the protocol layer included in
  windowutil. A protocol interface missing there goes into windowutil's
  `wayland.yml`. Do not add the `wayland` shard: its types are different ones.
- Closing a surface closes its popups and subsurfaces first.
- `StateEvent` has `maximized?`, `fullscreen?`, `activated?`, `tiled :
  Edges`, `suspended?`, `decorated?`.

## Events

- Queue per window; `each_event`, `poll_event`, `drain_events`,
  `wait_events(timeout)`; `wake` from any other thread;
  `watch(fd, Ready::Read) { |ready| }` runs a block when a file descriptor
  is ready (hangup always reported) and ends the wait. State lookups
  (`key_pressed?` etc.) and `on(Type) { }` callbacks update while events are
  taken, so take events every iteration.
- Mouse events follow kitty's detailed mouse protocol data model: types
  `MousePressEvent`, `MouseReleaseEvent`, `MouseMotionEvent`, `ScrollEvent`,
  `MouseEnterEvent`, `MouseLeaveEvent`, all including module `MouseEvent`
  (`serial`, `x`, `y`, `buttons : MouseButtons`, `mods`, `time : Time::Span`).
  Press/release add `button : MouseButton` (Left=1, Middle=2, Right=3,
  Back=4, Forward=5, Button6–8) and `count` (click count, unbounded).
  `ScrollEvent` adds `dx`, `dy`, `unit` (Wheel = 120 per click, Pixels),
  `source`, `phase`, `momentum?`, `inverted?`.
- No cell coordinates: positions are logical pixels; callers convert.
- `Mods` bits match the kitty protocols: Shift=1, Alt=2, Control=4, Super=8,
  Hyper=16, Meta=32, CapsLock=64, NumLock=128. Hyper/Meta are set only when
  the keymap maps them apart from Super/Alt (most keymaps do not).
- `KeyEvent#text` is nil for releases and control keys; insert text from
  `TextEvent`, which also carries input method commits.
- Primary selection (`zwp_primary_selection_v1`): `primary_selection=`
  offers text (call it on a selection made with the pointer: it takes the
  latest input serial), `primary_selection` reads it (blocks up to 2 s,
  like `clipboard`); both do nothing / return nil when
  `primary_selection?` is false. It is separate from the clipboard.
- Drag and drop: `DragEvent` (`phase`, `mimes`, `actions : DragAction`)
  and `DropEvent` (`paths`, `text`, `mimes`, `held?`). Default: the window
  accepts files or text and reads the drop itself. `accept_drag(mime,
  actions, preferred)` picks what to take; `hold_drops = true` delivers the
  drop unread (`held?`), then `read_drop(mime) { |bytes| }` (async, nil on
  failure), `finish_drop(action)` or `take_drop` (read as files or text).
- Drags out: `start_drag(text, paths)` or `offer_drag(mimes, actions)`;
  the latter reports `DragSourceEvent` (`Target`, `Action`, `Dropped`,
  `Request`, `Finished`, `Cancelled`); answer each `Request` once with
  `request.reply(bytes)` or `request.fail`. Both need a button held in the
  window and return false otherwise.

## Output

- `blit(rgba, w, h)`: straight-alpha RGBA, top row first, buffer pixels
  (`pixel_width`/`pixel_height`, i.e. logical size × `scale`).
- `present(Dmabuf) { }`: zero-copy GPU buffer; the block runs on release.
  Caller owns and closes the plane fds. A `Dmabuf` shows in one window at a
  time. Check `dmabuf?` first: software compositors (e.g. headless sway
  with the pixman renderer) raise `Error`; fall back to `blit`.
- OpenGL: `create_gl_context(GLHints)`, then `make_current`,
  `swap_buffers`, `swap_interval=`; load functions with
  `Fenestra.gl_proc_address`. The EGL and GL bindings come from the
  `gfxutil` shard (`require "gfxutil/gl"`): `GfxUtil::GL.load { |n|
  Fenestra.gl_proc_address(String.new(n)) }` gives typed GL calls.

## Capture (testing)

- Keys: F12 screenshot PNG, Shift+F12 toggle GIF recording, into
  `window.captures` (default `.`); `screenshot_key=`/`record_key=` take a
  `Combo` or nil. Capture keys never reach the program.
- API: `screenshot(path)`, `record(path)`, `stop`, `recording?`.
- Env: `FENESTRA_SCREENSHOT=path` (shot at close),
  `FENESTRA_RECORD=path` (record whole run),
  `FENESTRA_CLOSE=seconds` (request close after first frame).
- stderr lines: `fenestra: saved PATH`, `fenestra: recording
  PATH`, `fenestra: saved PATH (N frames)`.

## Errors and gotchas

- `Fenestra::Error` when no compositor is reachable or the driver
  refuses; `ArgumentError` for bad sizes, combos or dma-buf planes.
- Only one thread may use the windows (the one that created them), except
  `wake`.
- Window sizes are logical pixels; with fractional scaling, draw at
  `pixel_width`×`pixel_height`.
- Headless tests: the `poltergeist` shard (`asekii-org/poltergeist`)
  starts a headless sway with a virtual keyboard and pointer;
  `Poltergeist::Nested.new(w, h).tap(&.export)` before opening windows.
  By hand: `sway` with `WLR_BACKENDS=headless WLR_RENDERER=pixman`, and
  point `WAYLAND_DISPLAY` at it.
- `blur = true` only shows where the drawn pixels are translucent: create
  the GL context with alpha (the default) and clear with alpha below 1.
  KWin blurs only when its Blur desktop effect is on; `blur?` cannot see
  that setting.
