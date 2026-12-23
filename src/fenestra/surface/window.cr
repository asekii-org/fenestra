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

    private STATE_FLAGS = {
      Wayland::XdgToplevel::State::MAXIMIZED  => WindowStates::Maximized,
      Wayland::XdgToplevel::State::FULLSCREEN => WindowStates::Fullscreen,
      Wayland::XdgToplevel::State::ACTIVATED  => WindowStates::Activated,
      Wayland::XdgToplevel::State::SUSPENDED  => WindowStates::Suspended,
    }

    private TILED_EDGES = {
      Wayland::XdgToplevel::State::TILED_LEFT   => Edges::Left,
      Wayland::XdgToplevel::State::TILED_RIGHT  => Edges::Right,
      Wayland::XdgToplevel::State::TILED_TOP    => Edges::Top,
      Wayland::XdgToplevel::State::TILED_BOTTOM => Edges::Bottom,
    }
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
    getter bounds : {Int32, Int32}?
    # The window this one is a dialog or child window of.
    getter parent : Window?
    getter? modal = false

    protected getter toplevel : Wayland::XdgToplevel

    protected getter xdg : Wayland::XdgSurface
    @decoration : Wayland::ZxdgToplevelDecorationV1?
    @dialog : Wayland::XdgDialogV1?
    @exported : Wayland::ZxdgExportedV2?
    @handle : String?
    @imported : Wayland::ZxdgImportedV2?
    @icon_buffer : ShmBuffer?
    @pending_size = {0, 0}
    @pending_states = [] of UInt32
    @pending_decorated = false
    @min_size = {0, 0}
    @max_size = {0, 0}

    # Opens a window titled *title*, *width* x *height* logical pixels.
    #
    # *app_id* names the program to the desktop, which matches it to a
    # `.desktop` file. A *decorated* window asks the compositor for a title
    # bar and border; `#decorated?` tells whether it got them. A *parent*
    # makes the window a dialog or child window of another, shown above it.
    # Raises `Error` when no Wayland compositor is reachable.
    def initialize(@title : String, width : Int32, height : Int32, *, @resizable : Bool = true,
                   decorated : Bool = true, @app_id : String? = nil, parent : Window? = nil, modal : Bool = false)
      raise ArgumentError.new("Window size must be positive, got #{width}x#{height}") if width <= 0 || height <= 0
      super(width, height)
      @xdg = @connection.wm_base.get_xdg_surface(@surface)
      @xdg.on_event { |opcode, args| configure(args[0].u) if opcode == Wayland::XdgSurface::ON_CONFIGURE }
      @toplevel = @xdg.get_toplevel
      @toplevel.on_event { |opcode, args| toplevel_event(opcode, args) }
      @toplevel.set_title(@title)
      @app_id.try { |id| @toplevel.set_app_id(id) }
      if manager = @connection.decorations
        decoration = manager.get_toplevel_decoration(@toplevel)
        decoration.on_event do |opcode, args|
          if opcode == Wayland::ZxdgToplevelDecorationV1::ON_CONFIGURE
            @pending_decorated = args[0].u == Wayland::ZxdgToplevelDecorationV1::Mode::SERVER_SIDE
          end
        end
        decoration.set_mode(decoration_mode(decorated))
        @decoration = decoration
      end
      apply_size_limits
      self.parent = parent if parent
      self.modal = true if modal
      map
      if token = ENV.delete("XDG_ACTIVATION_TOKEN")
        @connection.activation.try &.activate(token, @surface)
      end
      capture.setup(pixel_width, pixel_height)
    end

    # Sets the title.
    def title=(title : String) : String
      @toplevel.set_title(title)
      @title = title
    end

    # Sets the app id, which the desktop matches to a `.desktop` file.
    def app_id=(app_id : String) : String
      @toplevel.set_app_id(app_id)
      @app_id = app_id
    end

    # Sets the smallest size, in logical pixels, a user can resize the
    # window to; 0 for no limit.
    def min_size(width : Int32, height : Int32) : Nil
      @min_size = {width, height}
      apply_size_limits
      @surface.commit
    end

    # Sets the largest size, in logical pixels, a user can resize the
    # window to; 0 for no limit.
    def max_size(width : Int32, height : Int32) : Nil
      @max_size = {width, height}
      apply_size_limits
      @surface.commit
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
        resized_now
      end
      true
    end

    # Sets whether the user can resize the window.
    def resizable=(resizable : Bool) : Bool
      @resizable = resizable
      apply_size_limits
      @surface.commit
      resizable
    end

    private def apply_size_limits : Nil
      if @resizable
        @toplevel.set_min_size(*@min_size)
        @toplevel.set_max_size(*@max_size)
      else
        @toplevel.set_min_size(@width, @height)
        @toplevel.set_max_size(@width, @height)
      end
    end

    # Asks the compositor for a title bar and border, or for none; a
    # `StateEvent` reports the answer. Compositors without server-side
    # decorations ignore it, and the window stays undecorated.
    def decorated=(decorated : Bool) : Bool
      if decoration = @decoration
        decoration.set_mode(decoration_mode(decorated))
        @surface.commit
        @connection.flush
      end
      decorated
    end

    private def decoration_mode(decorated : Bool) : UInt32
      decorated ? Wayland::ZxdgToplevelDecorationV1::Mode::SERVER_SIDE : Wayland::ZxdgToplevelDecorationV1::Mode::CLIENT_SIDE
    end

    # Asks the compositor to make the window fill its screen, or to stop.
    def fullscreen=(fullscreen : Bool) : Bool
      fullscreen ? fullscreen(nil) : (@toplevel.unset_fullscreen; @connection.flush)
      fullscreen
    end

    # Asks the compositor to make the window fill *output*, or the screen
    # it picks when nil.
    def fullscreen(output : Output?) : Nil
      @toplevel.set_fullscreen(output.try &.proxy)
      @connection.flush
    end

    # Asks the compositor to maximize the window, or to restore it.
    def maximized=(maximized : Bool) : Bool
      maximized ? @toplevel.set_maximized : @toplevel.unset_maximized
      @connection.flush
      maximized
    end

    # Asks the compositor to minimize the window. Nothing reports when it
    # is minimized or restored.
    def minimize : Nil
      @toplevel.set_minimized
      @connection.flush
    end

    # Starts moving the window with the pointer, as dragging a title bar
    # does; call it from the mouse press that starts the move.
    def start_move : Nil
      return unless seat = @connection.seat
      @toplevel.move(seat, @connection.serial)
      @connection.flush
    end

    # Starts resizing the window with the pointer from *edges*, as dragging
    # a border or corner does; call it from the mouse press that starts the
    # resize.
    def start_resize(edges : Edges) : Nil
      return unless seat = @connection.seat
      @toplevel.resize(seat, @connection.serial, edges.value)
      @connection.flush
    end

    # Shows the compositor's window menu (move, resize, maximize, close and
    # such) at *x*, *y* in logical pixels; call it from the mouse press
    # that opens it.
    def show_window_menu(x : Int32, y : Int32) : Nil
      return unless seat = @connection.seat
      @toplevel.show_window_menu(seat, @connection.serial, x, y)
      @connection.flush
    end

    # Makes the window a dialog or child window of *parent*, shown above it,
    # or a standalone window when nil.
    def parent=(parent : Window?) : Window?
      raise Error.new("The parent window is closed") if parent.try &.closed?
      raise ArgumentError.new("A window cannot be its own parent") if parent.same?(self)
      @toplevel.set_parent(parent.try &.toplevel)
      @connection.flush
      @parent = parent
    end

    # Asks the compositor to treat the window as a modal dialog of its
    # `#parent`, blocking input to the parent, or to stop. Compositors
    # without dialog support ignore it.
    def modal=(modal : Bool) : Bool
      if manager = @connection.wm_dialog
        dialog = @dialog ||= manager.get_xdg_dialog(@toplevel)
        modal ? dialog.set_modal : dialog.unset_modal
        @connection.flush
      end
      @modal = modal
    end

    # Returns a handle another program passes to `#parent_handle=` to make
    # its window a child of this one; nil when the compositor cannot export
    # windows.
    def export_handle : String?
      return @handle if @handle
      return unless exporter = @connection.exporter
      exported = exporter.export_toplevel(@surface)
      exported.on_event do |opcode, args|
        @handle = Wayland.string(args, 0) if opcode == Wayland::ZxdgExportedV2::ON_HANDLE
      end
      @exported = exported
      @connection.roundtrip
      @handle
    end

    # Makes the window a child of another program's window, from the handle
    # that program's `#export_handle` returned; nil detaches it. Ignored
    # when the compositor cannot import windows.
    def parent_handle=(handle : String?) : String?
      @imported.try &.destroy
      @imported = nil
      if handle && (importer = @connection.importer)
        imported = importer.import_toplevel(handle)
        imported.on_event do |opcode, _|
          if opcode == Wayland::ZxdgImportedV2::ON_DESTROYED
            imported.destroy
            @imported = nil if @imported.same?(imported)
          end
        end
        imported.set_parent_of(@surface)
        @imported = imported
      end
      @connection.flush
      handle
    end

    # Sets the window's icon to the icon theme's *name*, or back to the one
    # from its `.desktop` file when nil. Compositors without window icons
    # ignore it.
    def icon=(name : String?) : String?
      return name unless manager = @connection.toplevel_icon
      if name
        icon = manager.create_icon
        icon.set_name(name)
        manager.set_icon(@toplevel, icon)
        icon.destroy
      else
        manager.set_icon(@toplevel, nil)
      end
      release_icon_buffer
      @connection.flush
      name
    end

    # Sets the window's icon to *rgba*, a square of straight RGBA pixels
    # *size* pixels wide. Compositors without window icons ignore it.
    # Raises `ArgumentError` when *rgba* does not hold *size* x *size*
    # pixels.
    def icon(rgba : Bytes, size : Int32) : Nil
      raise ArgumentError.new("Icon needs #{size * size * 4} bytes, got #{rgba.size}") if size <= 0 || rgba.size != size * size * 4
      return unless manager = @connection.toplevel_icon
      buffer = ShmBuffer.new(@connection.shm, size, size)
      buffer.write(rgba)
      icon = manager.create_icon
      icon.add_buffer(buffer.buffer, 1)
      manager.set_icon(@toplevel, icon)
      icon.destroy
      release_icon_buffer
      @icon_buffer = buffer
      @connection.flush
    end

    private def release_icon_buffer : Nil
      @icon_buffer.try &.destroy
      @icon_buffer = nil
    end

    # Sets a tag that tells apart the program's windows across sessions,
    # such as `"main"` or `"settings"`, for compositors that remember window
    # rules; *description* names it to the user. Compositors without
    # window tags ignore it.
    def tag(tag : String, description : String? = nil) : Nil
      return unless manager = @connection.toplevel_tag
      manager.set_toplevel_tag(@toplevel, tag)
      manager.set_toplevel_description(@toplevel, description) if description
      @connection.flush
    end

    protected def destroy_role : Nil
      release_icon_buffer
      @imported.try &.destroy
      @exported.try &.destroy
      @dialog.try &.destroy
      @decoration.try &.destroy
      @toplevel.destroy
      @xdg.destroy
    end

    private def toplevel_event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Wayland::XdgToplevel::ON_CONFIGURE
        @pending_size = {args[0].i, args[1].i}
        @pending_states = words(args, 2)
      when Wayland::XdgToplevel::ON_CLOSE
        close_requested
      when Wayland::XdgToplevel::ON_CONFIGURE_BOUNDS
        width, height = args[0].i, args[1].i
        @bounds = width > 0 && height > 0 ? {width, height} : nil
      when Wayland::XdgToplevel::ON_WM_CAPABILITIES
        @capabilities = words(args, 0).reduce(Capabilities::None) do |all, word|
          case word
          when Wayland::XdgToplevel::WmCapabilities::WINDOW_MENU then all | Capabilities::WindowMenu
          when Wayland::XdgToplevel::WmCapabilities::MAXIMIZE    then all | Capabilities::Maximize
          when Wayland::XdgToplevel::WmCapabilities::FULLSCREEN  then all | Capabilities::Fullscreen
          when Wayland::XdgToplevel::WmCapabilities::MINIMIZE    then all | Capabilities::Minimize
          else                                                        all
          end
        end
      end
    end

    private def words(args : Wayland::Args, i : Int32) : Array(UInt32)
      bytes = Wayland.bytes(args, i)
      Array(UInt32).new(bytes.size // 4) { |j| IO::ByteFormat::SystemEndian.decode(UInt32, bytes[j * 4, 4]) }
    end

    private def configure(serial : UInt32) : Nil
      @xdg.ack_configure(serial)
      first = !@configured
      resized = configure_size(*@pending_size)
      states = @pending_states
      flags = STATE_FLAGS.reduce(WindowStates::None) { |all, (state, flag)| states.includes?(state) ? all | flag : all }
      flags |= WindowStates::Decorated if @decoration && @pending_decorated
      tiled = TILED_EDGES.reduce(Edges::None) { |all, (state, edge)| states.includes?(state) ? all | edge : all }
      if first || flags != @states || tiled != @tiled
        @states = flags
        @tiled = tiled
        @events << StateEvent.new(flags, tiled)
      end
      resized_now if resized
    end
  end
end
