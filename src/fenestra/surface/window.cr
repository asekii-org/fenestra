require "./surface"

module Fenestra
  # A desktop window on Wayland: a surface to show pixels or draw with
  # OpenGL, and the keyboard, mouse and window events aimed at it.
  #
  # Events wait in a queue until the program takes them with
  # `#each_event`, `#poll_event` or `#drain_events`. Taking one updates
  # the state lookups (`#key_down?`, `#mouse_position` and friends) and
  # runs the callbacks registered with `#on` for it.
  #
  # ```
  # window = Fenestra::Window.new("Demo", 640, 480)
  # until window.should_close?
  #   window.wait_events
  #   window.each_event do |event|
  #     case event
  #     when Fenestra::KeyEvent
  #       window.close_requested if event.key.escape?
  #     end
  #   end
  #   window.blit(pixels, window.pixel_width, window.pixel_height)
  # end
  # window.close
  # ```
  #
  # A window the compositor does not decorate (see `#decorated?`) draws its
  # own title bar and border, and calls `#start_move`, `#start_resize` and
  # `#show_window_menu` from their mouse presses.
  #
  # A window belongs to the thread that created it; only `#wake` may be
  # called from other threads.
  class Window < Surface
    # What the compositor lets a window do; a title bar drawn by the
    # program shows only the buttons for these.
    @[Flags]
    enum Capabilities
      WindowMenu
      Maximize
      Fullscreen
      Minimize
    end

    getter title : String
    # Returns the app id the desktop knows the window by, nil when it has none.
    getter app_id : String?
    getter? resizable : Bool
    # The edges the window is tiled against (see `StateEvent#tiled`).
    getter tiled = Edges::None
    getter capabilities = Capabilities::All

    @states = WindowStates::None

    def maximized? : Bool
      @states.maximized?
    end

    def fullscreen? : Bool
      @states.fullscreen?
    end

    def activated? : Bool
      @states.activated?
    end

    # Whether the compositor draws the title bar and border; false on
    # compositors that leave decorations to the program.
    def decorated? : Bool
      @states.decorated?
    end

    # Whether the window is hidden from the user (see `StateEvent#suspended?`).
    def suspended? : Bool
      @states.suspended?
    end

    # The largest size, in logical pixels, the window can usefully take,
    # such as the work area of its screen; nil until the compositor says.
    def bounds : {Int32, Int32}?
      bounds = native.bounds
      bounds if bounds && bounds[0] > 0 && bounds[1] > 0
    end

    # The window this one is a dialog or child window of.
    getter parent : Window?
    getter? modal = false

    @exported : Wayland::Protocol::ZxdgExportedV2?
    @handle : String?
    @states_known = false
    @imported : Wayland::Protocol::ZxdgImportedV2?
    @min_size = {0, 0}
    @max_size = {0, 0}

    # Opens a dialog of *parent*, shown above it.
    #
    # A *modal* dialog blocks input to the parent, on compositors with
    # dialog support. The other options are those of `.new`. Raises `Error`
    # when *parent* is closed.
    #
    # ```
    # dialog = Fenestra::Window.dialog(window, "Confirm", 300, 150)
    # ```
    def self.dialog(parent : Window, title : String, width : Int32, height : Int32, *, modal : Bool = true,
                    resizable : Bool = true, decorated : Bool = true, app_id : String? = nil) : self
      new(title, width, height, resizable: resizable, decorated: decorated, app_id: app_id, parent: parent, modal: modal)
    end

    # Opens a window titled *title*, *width* x *height* logical pixels.
    #
    # *app_id* names the program to the desktop, which matches it to a
    # `.desktop` file. A *decorated* window asks the compositor for a title
    # bar and border; `#decorated?` tells whether it got them. A *parent*
    # makes the window a dialog or child window of another, shown above it.
    # Raises `Error` when no Wayland compositor is reachable.
    def initialize(@title : String, width : Int32, height : Int32, *, @resizable : Bool = true,
                   decorated : Bool = true, @app_id : String? = nil, parent : Window? = nil, modal : Bool = false)
      raise ArgumentError.new("Window size must be positive, got #{width}x#{height}") unless width > 0 && height > 0
      raise Error.new("The parent window is closed") if parent.try(&.closed?)
      super(width, height)
      size = {width, height}
      native = @connection.app.window(WindowUtil::Window::Role::Toplevel.new(@title, @app_id, above: parent.try(&.native)), size: size, style: style)
      @native = native
      native.decorated = decorated
      apply_size_limits
      self.parent = parent if parent
      self.modal = true if modal
      map(native)
      capture.setup(pixel_width, pixel_height)
    end

    # Sets the title.
    def title=(title : String) : String
      native.title = title
      @connection.flush
      @title = title
    end

    # Sets the app id, which the desktop matches to a `.desktop` file.
    def app_id=(app_id : String) : String
      native.app_id = app_id
      @connection.flush
      @app_id = app_id
    end

    # Sets the smallest size, in logical pixels, a user can resize the
    # window to; 0 for no limit.
    def min_size(width : Int32, height : Int32) : Nil
      @min_size = {width, height}
      apply_size_limits
      @connection.flush
    end

    # Sets the largest size, in logical pixels, a user can resize the
    # window to; 0 for no limit.
    def max_size(width : Int32, height : Int32) : Nil
      @max_size = {width, height}
      apply_size_limits
      @connection.flush
    end

    # Makes the window *width* x *height* logical pixels, within
    # `#min_size` and `#max_size`; returns false where the compositor sets
    # the size: maximized, fullscreen and tiled. A `ResizeEvent` follows when
    # the size changes; the window shows it with the next frame drawn.
    def resize(width : Int32, height : Int32) : Bool
      raise ArgumentError.new("Window size must be positive, got #{width}x#{height}") if width <= 0 || height <= 0
      return false if maximized? || fullscreen? || !@tiled.none?
      width = Math.max(width, @min_size[0])
      height = Math.max(height, @min_size[1])
      width = Math.min(width, @max_size[0]) if @max_size[0] > 0
      height = Math.min(height, @max_size[1]) if @max_size[1] > 0
      if configure_size(width, height)
        apply_size_limits
        native.resize(width, height)
        resized_now
      end
      true
    end

    # Sets whether the user can resize the window.
    def resizable=(resizable : Bool) : Bool
      @resizable = resizable
      apply_size_limits
      @connection.flush
      resizable
    end

    private def apply_size_limits : Nil
      minimum, maximum = @resizable ? {@min_size, @max_size} : { {@width, @height}, {@width, @height} }
      native.min_size = minimum
      native.max_size = maximum
    end

    # Asks the compositor for a title bar and border, or for none; a
    # `StateEvent` reports the answer. Compositors without server-side
    # decorations ignore it, and the window stays undecorated.
    def decorated=(decorated : Bool) : Bool
      native.decorated = decorated
      @connection.flush
      decorated
    end

    # Asks the compositor to make the window fill its screen, or to stop.
    def fullscreen=(fullscreen : Bool) : Bool
      native.fullscreen = fullscreen
      @connection.flush
      fullscreen
    end

    # Asks the compositor to make the window fill *output*, or the screen
    # it picks when nil.
    def fullscreen(output : Output?) : Nil
      if output
        native.fullscreen = output.native
      else
        native.fullscreen = true
      end
      @connection.flush
    end

    # Asks the compositor to maximize the window, or to restore it.
    def maximized=(maximized : Bool) : Bool
      native.maximized = maximized
      @connection.flush
      maximized
    end

    # Asks the compositor to minimize the window. Nothing reports when it
    # is minimized or restored.
    def minimize : Nil
      native.minimize
      @connection.flush
    end

    # Starts moving the window with the pointer, as dragging a title bar
    # does; call it from the mouse press that starts the move.
    def start_move : Nil
      native.begin_move
      @connection.flush
    end

    # Starts resizing the window with the pointer from *edges*, as dragging
    # a border or corner does; call it from the mouse press that starts the
    # resize.
    def start_resize(edges : Edges) : Nil
      native.begin_resize(WindowUtil::Window::ResizeEdge.new(edges.value.to_u32))
      @connection.flush
    end

    # Shows the compositor's window menu (move, resize, maximize, close and
    # such) at *x*, *y* in logical pixels; call it from the mouse press
    # that opens it.
    def show_window_menu(x : Int32, y : Int32) : Nil
      native.show_menu(x, y)
      @connection.flush
    end

    # Makes the window a dialog or child window of *parent*, shown above it,
    # or a standalone window when nil.
    def parent=(parent : Window?) : Window?
      raise Error.new("The parent window is closed") if parent.try &.closed?
      raise ArgumentError.new("A window cannot be its own parent") if same?(parent)
      native.parent = parent.try &.native
      @connection.flush
      @parent = parent
    end

    # Asks the compositor to treat the window as a modal dialog of its
    # `#parent`, blocking input to the parent, or to stop. Compositors
    # without dialog support ignore it.
    def modal=(modal : Bool) : Bool
      native.modal = modal
      @connection.flush
      @modal = modal
    end

    # Returns a handle another program passes to `#parent_handle=` to make
    # its window a child of this one; nil when the compositor cannot export
    # windows.
    def export_handle : String?
      return @handle if @handle
      @exported ||= @connection.export(native.surface) { |handle| @handle = handle }
      @connection.roundtrip if @exported
      @handle
    end

    # Makes the window a child of another program's window, from the handle
    # that program's `#export_handle` returned; nil detaches it. Ignored
    # when the compositor cannot import windows.
    def parent_handle=(handle : String?) : String?
      @imported.try &.destroy
      @imported = nil
      if handle
        @imported = @connection.import(handle) do
          @imported.try &.destroy
          @imported = nil
        end
        @imported.try &.set_parent_of(native.surface)
      end
      @connection.flush
      handle
    end

    # Sets the window's icon to the icon theme's *name*, or back to the one
    # from its `.desktop` file when nil. Compositors without window icons
    # ignore it.
    def icon=(name : String?) : String?
      native.icon = name.try { |name| WindowUtil::Window::Icon.new(name) }
      @connection.flush
      name
    end

    # Sets the window's icon to *rgba*, a square of straight RGBA pixels
    # *size* pixels wide. Compositors without window icons ignore it.
    # Raises `ArgumentError` when *rgba* does not hold *size* x *size*
    # pixels.
    def icon(rgba : Bytes, size : Int32) : Nil
      if size <= 0 || rgba.size != size * size * 4
        raise ArgumentError.new("Icon needs #{size * size * 4} bytes, got #{rgba.size}")
      end
      native.icon = WindowUtil::Window::Icon.new(size) do |canvas|
        size.times do |y|
          size.times do |x|
            at = (y * size + x) * 4
            color = IO::ByteFormat::BigEndian.decode(UInt32, rgba[at, 4])
            canvas.fill_rect(x, y, 1, 1, WindowUtil::Window::Color.new(color))
          end
        end
      end
      @connection.flush
    end

    # Sets a tag that tells apart the program's windows across sessions,
    # such as `"main"` or `"settings"`, for compositors that remember window
    # rules; *description* names it to the user. Compositors without
    # window tags ignore it.
    def tag(tag : String, description : String? = nil) : Nil
      manager = @connection.toplevel_tag
      toplevel = native.shell.xdg_toplevel
      return if manager.nil? || toplevel.nil?
      manager.set_toplevel_tag(toplevel, tag)
      manager.set_toplevel_description(toplevel, description) if description
      @connection.flush
    end

    protected def destroy_role : Nil
      @imported.try(&.destroy)
      @imported = nil
      @exported.try(&.destroy)
      @exported = nil
    end

    protected def surface_event(event : WindowUtil::Window::Event::Any) : Nil
      case event
      when WindowUtil::Window::Event::StatesChanged, WindowUtil::Window::Event::DecorationChanged
        sync_states if @configured
      when WindowUtil::Window::Event::CapabilitiesChanged
        @capabilities = Capabilities::None
        @capabilities |= Capabilities::WindowMenu if event.capabilities.window_menu?
        @capabilities |= Capabilities::Maximize if event.capabilities.maximize?
        @capabilities |= Capabilities::Fullscreen if event.capabilities.fullscreen?
        @capabilities |= Capabilities::Minimize if event.capabilities.minimize?
      else
        super
      end
    end

    # States come before the size they led to.
    private def resized_now : Nil
      sync_states
      super
    end

    private def sync_states : Nil
      from = native.states
      states = WindowStates::None
      states |= WindowStates::Maximized if from.maximized?
      states |= WindowStates::Fullscreen if from.fullscreen?
      states |= WindowStates::Activated if from.activated?
      states |= WindowStates::Suspended if from.suspended?
      states |= WindowStates::Decorated if native.decorated?
      tiled = Edges::None
      tiled |= Edges::Top if from.tiled_top?
      tiled |= Edges::Bottom if from.tiled_bottom?
      tiled |= Edges::Left if from.tiled_left?
      tiled |= Edges::Right if from.tiled_right?
      return if @states_known && states == @states && tiled == @tiled
      @states_known = true
      @states = states
      @tiled = tiled
      push(StateEvent.new(states, tiled))
    end
  end
end
