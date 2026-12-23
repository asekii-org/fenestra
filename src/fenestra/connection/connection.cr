require "uri"
require "./cursor_theme"
require "./data_device"
require "./event_clock"
require "./fd_watches"
require "./keyboard_input"
require "./pointer_input"
require "./primary_selection"
require "./scroll_frame"
require "./text_input"

module Fenestra
  # :nodoc:
  # The process's connection to the Wayland compositor: its globals, the
  # seat's keyboard and pointer, and the loop that reads events and hands
  # them to the windows they belong to.
  class Connection
    @@instance : Connection?

    # Returns the connection, made on first use.
    def self.instance : Connection
      @@instance ||= new
    end

    getter display : Void*
    getter compositor : Wayland::WlCompositor
    getter shm : Wayland::WlShm
    getter wm_base : Wayland::XdgWmBase
    getter viewporter : Wayland::WpViewporter?
    getter fractional : Wayland::WpFractionalScaleManagerV1?
    getter decorations : Wayland::ZxdgDecorationManagerV1?
    getter activation : Wayland::XdgActivationV1?
    getter dmabuf : Wayland::ZwpLinuxDmabufV1?
    getter seat : Wayland::WlSeat?
    getter kde_blur : Wayland::OrgKdeKwinBlurManager?
    getter subcompositor : Wayland::WlSubcompositor?
    getter layer_shell : Wayland::ZwlrLayerShellV1?
    getter session_lock : Wayland::ExtSessionLockManagerV1?
    getter wm_dialog : Wayland::XdgWmDialogV1?
    getter exporter : Wayland::ZxdgExporterV2?
    getter importer : Wayland::ZxdgImporterV2?
    getter toplevel_icon : Wayland::XdgToplevelIconManagerV1?
    getter toplevel_tag : Wayland::XdgToplevelTagManagerV1?
    getter outputs = [] of Output
    @xdg_outputs : Wayland::ZxdgOutputManagerV1?
    @ready = false
    # The serial of the latest key press or button press, for requests
    # that need user input behind them.
    getter serial = 0_u32
    protected setter serial
    private getter keyboard_input : KeyboardInput { KeyboardInput.new(self) }
    private getter pointer_input : PointerInput do
      PointerInput.new(self, @compositor, @shm, @cursor_shapes, @relative_manager, @constraints)
    end
    getter egl : Egl { Egl.new(@display) }

    @registry : Wayland::WlRegistry
    @constraints : Wayland::ZwpPointerConstraintsV1?
    @relative_manager : Wayland::ZwpRelativePointerManagerV1?
    @cursor_shapes : Wayland::WpCursorShapeManagerV1?
    @data_manager : Wayland::WlDataDeviceManager?
    @data_device : DataDevice?
    @primary_manager : Wayland::ZwpPrimarySelectionDeviceManagerV1?
    @primary : PrimarySelection?

    # The types text is offered as, to clients that read any of them.
    private TEXT_OFFERS = {"text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "TEXT", "STRING"}
    # The text types read from offers, in order of preference.
    private TEXT_READS = {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"}
    @text_manager : Wayland::ZwpTextInputManagerV3?
    @text_input : TextInput?
    @background_effects : Wayland::ExtBackgroundEffectManagerV1?
    @background_blur = false
    @windows = {} of UInt64 => Surface
    @wake_fd : Int32
    @woken = false

    @fd_watches = FdWatches.new

    # ameba:disable Metrics/CyclomaticComplexity
    private def initialize
      @display = Wayland::LibWayland.wl_display_connect(nil)
      raise Error.new("Cannot connect to a Wayland compositor (is WAYLAND_DISPLAY set?)") if @display.null?
      wl_display = Wayland::WlDisplay.new(@display)
      @registry = wl_display.get_registry
      globals = [] of {UInt32, String, UInt32}
      @registry.on_event do |opcode, args|
        case opcode
        when Wayland::WlRegistry::ON_GLOBAL
          global = {args[0].u, Wayland.string(args, 1) || "", args[2].u}
          if !@ready
            globals << global
          elsif global[1] == Wayland::WlOutput::NAME
            add_output(global[0], global[2])
          end
        when Wayland::WlRegistry::ON_GLOBAL_REMOVE
          remove_output(args[0].u)
        end
      end
      roundtrip
      compositor = shm = wm_base = nil
      outputs = [] of {UInt32, UInt32}
      globals.each do |name, interface, version|
        case interface
        when Wayland::WlOutput::NAME then outputs << {name, version}
        when Wayland::ZxdgOutputManagerV1::NAME
          @xdg_outputs = bind(name, Wayland::ZxdgOutputManagerV1, version)
        when Wayland::WlSubcompositor::NAME  then @subcompositor = bind(name, Wayland::WlSubcompositor, version)
        when Wayland::ZwlrLayerShellV1::NAME then @layer_shell = bind(name, Wayland::ZwlrLayerShellV1, version)
        when Wayland::ExtSessionLockManagerV1::NAME
          @session_lock = bind(name, Wayland::ExtSessionLockManagerV1, version)
        when Wayland::XdgWmDialogV1::NAME  then @wm_dialog = bind(name, Wayland::XdgWmDialogV1, version)
        when Wayland::ZxdgExporterV2::NAME then @exporter = bind(name, Wayland::ZxdgExporterV2, version)
        when Wayland::ZxdgImporterV2::NAME then @importer = bind(name, Wayland::ZxdgImporterV2, version)
        when Wayland::XdgToplevelIconManagerV1::NAME
          @toplevel_icon = bind(name, Wayland::XdgToplevelIconManagerV1, version)
        when Wayland::XdgToplevelTagManagerV1::NAME
          @toplevel_tag = bind(name, Wayland::XdgToplevelTagManagerV1, version)
        when Wayland::WlCompositor::NAME then compositor = bind(name, Wayland::WlCompositor, version)
        when Wayland::WlShm::NAME        then shm = bind(name, Wayland::WlShm, version)
        when Wayland::XdgWmBase::NAME    then wm_base = bind(name, Wayland::XdgWmBase, version)
        when Wayland::WlSeat::NAME       then @seat ||= bind(name, Wayland::WlSeat, version)
        when Wayland::WpViewporter::NAME then @viewporter = bind(name, Wayland::WpViewporter, version)
        when Wayland::WpFractionalScaleManagerV1::NAME
          @fractional = bind(name, Wayland::WpFractionalScaleManagerV1, version)
        when Wayland::ZxdgDecorationManagerV1::NAME
          @decorations = bind(name, Wayland::ZxdgDecorationManagerV1, version)
        when Wayland::XdgActivationV1::NAME then @activation = bind(name, Wayland::XdgActivationV1, version)
        when Wayland::ZwpLinuxDmabufV1::NAME
          @dmabuf = bind(name, Wayland::ZwpLinuxDmabufV1, Math.min(version, 3_u32)) if version >= 2
        when Wayland::ZwpPointerConstraintsV1::NAME
          @constraints = bind(name, Wayland::ZwpPointerConstraintsV1, version)
        when Wayland::ZwpRelativePointerManagerV1::NAME
          @relative_manager = bind(name, Wayland::ZwpRelativePointerManagerV1, version)
        when Wayland::WpCursorShapeManagerV1::NAME
          @cursor_shapes = bind(name, Wayland::WpCursorShapeManagerV1, version)
        when Wayland::WlDataDeviceManager::NAME
          @data_manager = bind(name, Wayland::WlDataDeviceManager, version)
        when Wayland::ZwpPrimarySelectionDeviceManagerV1::NAME
          @primary_manager = bind(name, Wayland::ZwpPrimarySelectionDeviceManagerV1, version)
        when Wayland::ZwpTextInputManagerV3::NAME
          @text_manager = bind(name, Wayland::ZwpTextInputManagerV3, version)
        when Wayland::ExtBackgroundEffectManagerV1::NAME
          @background_effects = bind(name, Wayland::ExtBackgroundEffectManagerV1, version)
        when Wayland::OrgKdeKwinBlurManager::NAME
          @kde_blur = bind(name, Wayland::OrgKdeKwinBlurManager, version)
        end
      end
      @compositor = compositor || raise Error.new("The compositor has no wl_compositor")
      raise Error.new("The compositor's wl_compositor is older than version 4") if @compositor.version < 4
      @shm = shm || raise Error.new("The compositor has no wl_shm")
      @wm_base = wm_base || raise Error.new("The compositor has no xdg_wm_base (xdg-shell)")
      @wm_base.on_event do |opcode, args|
        @wm_base.pong(args[0].u) if opcode == Wayland::XdgWmBase::ON_PING
      end
      @background_effects.try do |manager|
        manager.on_event do |opcode, args|
          if opcode == Wayland::ExtBackgroundEffectManagerV1::ON_CAPABILITIES
            @background_blur = args[0].u & Wayland::ExtBackgroundEffectManagerV1::Capability::BLUR != 0
          end
        end
      end
      @wake_fd = LibC.eventfd(0, LibSys::EFD_CLOEXEC | LibSys::EFD_NONBLOCK)
      raise Error.new("Cannot create an eventfd: #{Errno.value.message}") if @wake_fd < 0
      outputs.each { |name, version| add_output(name, version) }
      @ready = true
      setup_seat
      roundtrip
    end

    private def add_output(name : UInt32, version : UInt32) : Nil
      @outputs << Output.new(name, bind(name, Wayland::WlOutput, version), @xdg_outputs)
    end

    private def remove_output(name : UInt32) : Nil
      return unless output = @outputs.find { |o| o.id == name }
      @outputs.delete(output)
      @windows.each_value &.output_removed(output)
      output.disconnect
    end

    # Returns the output whose `wl_output` is *proxy*.
    def output(proxy : Void*) : Output?
      @outputs.find { |o| o.proxy == proxy }
    end

    # The background effect manager when the compositor blurs with it.
    def background_blur : Wayland::ExtBackgroundEffectManagerV1?
      @background_effects if @background_blur
    end

    private def bind(name : UInt32, type : T.class, version : UInt32) : T forall T
      @registry.bind(name, type, Math.min(version, T::VERSION))
    end

    private def setup_seat : Nil
      return unless seat = @seat
      seat.on_event do |opcode, args|
        capabilities(args[0].u) if opcode == Wayland::WlSeat::ON_CAPABILITIES
      end
      if manager = @data_manager
        @data_device = DataDevice.new(self, manager, seat)
      end
      if manager = @primary_manager
        @primary = PrimarySelection.new(self, manager, seat)
      end
      if manager = @text_manager
        @text_input = TextInput.new(self, manager.get_text_input(seat))
      end
    end

    private def capabilities(caps : UInt32) : Nil
      return unless seat = @seat
      has_pointer = caps & Wayland::WlSeat::Capability::POINTER != 0
      has_keyboard = caps & Wayland::WlSeat::Capability::KEYBOARD != 0
      pointer_input.capabilities(seat, has_pointer, @windows.each_value)
      keyboard_input.capabilities(seat, has_keyboard)
    end

    protected def add(window : Surface) : Nil
      @windows[window.surface.to_unsafe.address] = window
    end

    protected def remove(window : Surface) : Nil
      @windows.delete(window.surface.to_unsafe.address)
      pointer_input.forget(window)
      keyboard_input.forget(window)
      @text_input.try &.forget(window)
      @data_device.try &.forget(window)
    end

    protected def window(surface : Void*) : Surface?
      surface.null? ? nil : @windows[surface.address]?
    end

    # Reads and dispatches events, waiting up to *timeout_ms* milliseconds
    # (-1: no limit) for the first; returns early on `#wake`.
    def pump(timeout_ms : Int32) : Nil
      while Wayland::LibWayland.wl_display_prepare_read(@display) != 0
        Wayland::LibWayland.wl_display_dispatch_pending(@display)
        Wayland.raise_pending
      end
      Wayland::LibWayland.wl_display_flush(@display)
      if wait = keyboard_input.repeat_wait
        timeout_ms = timeout_ms < 0 ? wait : Math.min(timeout_ms, wait)
      end
      fds = [LibSys::PollFd.new(fd: Wayland::LibWayland.wl_display_get_fd(@display), events: LibSys::POLLIN),
             LibSys::PollFd.new(fd: @wake_fd, events: LibSys::POLLIN)]
      polled = @fd_watches.poll_fds(fds)
      ready = LibSys.poll(fds.to_unsafe, fds.size, timeout_ms)
      if ready > 0 && fds[0].revents & LibSys::POLLIN != 0
        Wayland::LibWayland.wl_display_read_events(@display)
      else
        Wayland::LibWayland.wl_display_cancel_read(@display)
      end
      Wayland::LibWayland.wl_display_dispatch_pending(@display)
      Wayland.raise_pending
      check_error
      if ready > 0 && fds[1].revents != 0
        value = 0_u64
        LibC.read(@wake_fd, pointerof(value).as(Void*), 8)
        @woken = true
      end
      @woken = true if ready > 0 && @fd_watches.dispatch(fds, polled)
      keyboard_input.repeat
      Wayland::LibWayland.wl_display_flush(@display)
    end

    # Dispatches events already read and sends pending requests.
    def roundtrip : Nil
      Wayland::LibWayland.wl_display_roundtrip(@display)
      Wayland.raise_pending
      check_error
    end

    def flush : Nil
      Wayland::LibWayland.wl_display_flush(@display)
    end

    private def check_error : Nil
      code = Wayland::LibWayland.wl_display_get_error(@display)
      raise Error.new("The Wayland connection failed: #{Errno.new(code).message}") if code != 0
    end

    # Makes a blocked `#pump` return; callable from any thread.
    def wake : Nil
      value = 1_u64
      LibC.write(@wake_fd, pointerof(value).as(Void*), 8)
    end

    # Returns whether `#wake` was called since the last call.
    def woken? : Bool
      woken = @woken
      @woken = false
      woken
    end

    # Returns the modifiers held now.
    def mods : Mods
      keyboard_input.keys.mods
    end

    # Shows *window*'s cursor when the pointer is over it.
    protected def apply_cursor(window : Surface) : Nil
      pointer_input.apply_cursor(window)
    end

    # Locks or confines the pointer to *window* as it asks.
    protected def constrain(window : Surface) : Nil
      pointer_input.constrain(window)
    end

    # Enables or disables the input method for *window* after it changed
    # what it wants.
    protected def update_text_input(window : Surface) : Nil
      @text_input.try &.update(window)
    end

    # Clipboard and drag and drop.

    # Returns the clipboard's text, nil when it holds none.
    def clipboard : String?
      roundtrip
      @data_device.try &.clipboard
    end

    # Offers *text* as the clipboard's content.
    def clipboard=(text : String) : Nil
      set_clipboard(Connection.text_data(text))
    end

    # Returns the types the clipboard holds.
    def clipboard_mimes : Array(String)
      roundtrip
      @data_device.try(&.clipboard_mimes) || [] of String
    end

    # Returns the clipboard's data as *mime*, nil when it has none.
    def clipboard(mime : String) : Bytes?
      roundtrip
      @data_device.try &.clipboard(mime)
    end

    # Offers *data*, by MIME type, as the clipboard's content.
    def set_clipboard(data : Hash(String, Bytes)) : Nil
      @data_device.try &.set_clipboard(data, @serial)
    end

    # Whether the compositor has a primary selection.
    def primary_selection? : Bool
      !@primary.nil?
    end

    # Returns the primary selection's text, nil when it holds none or the
    # compositor has no primary selection.
    def primary_selection : String?
      roundtrip
      @primary.try &.text
    end

    # Offers *text* as the primary selection; does nothing when the
    # compositor has none.
    def primary_selection=(text : String) : Nil
      set_primary_selection(Connection.text_data(text))
    end

    # Returns the types the primary selection holds.
    def primary_selection_mimes : Array(String)
      roundtrip
      @primary.try(&.mimes) || [] of String
    end

    # Returns the primary selection's data as *mime*, nil when it has none.
    def primary_selection(mime : String) : Bytes?
      roundtrip
      @primary.try &.read(mime)
    end

    # Offers *data*, by MIME type, as the primary selection; does nothing
    # when the compositor has none.
    def set_primary_selection(data : Hash(String, Bytes)) : Nil
      @primary.try &.offer(data)
    end

    # Returns *text* under the types text is offered as.
    protected def self.text_data(text : String) : Hash(String, Bytes)
      TEXT_OFFERS.to_h { |mime| {mime, text.to_slice} }
    end

    # Returns the first of *mimes* that is text, by preference.
    protected def self.text_mime(mimes : Array(String)) : String?
      TEXT_READS.find { |m| mimes.includes?(m) }
    end

    # Writes *data* to *fd*, a pipe a reader holds, without blocking;
    # closes it after.
    protected def send(fd : Int32, data : Bytes) : Nil
      LibC.fcntl(fd, LibSys::F_SETFL, LibC.fcntl(fd, LibSys::F_GETFL, 0) | LibSys::O_NONBLOCK)
      queue_write(fd, data)
    end

    # Reads what a source writes into the pipe *request* is given (the
    # write end, closed after); nil when it sends nothing within two
    # seconds.
    protected def receive(& : Int32 ->) : Bytes?
      fds = uninitialized Int32[2]
      return if LibC.pipe2(fds, LibSys::O_CLOEXEC) != 0
      yield fds[1]
      LibC.close(fds[1])
      flush
      io = IO::Memory.new
      buffer = uninitialized UInt8[65536]
      deadline = Fenestra.now_ms + 2000.0
      begin
        loop do
          left = (deadline - Fenestra.now_ms).to_i
          return if left <= 0
          poll = LibSys::PollFd.new(fd: fds[0], events: LibSys::POLLIN)
          next if LibSys.poll(pointerof(poll), 1, left) <= 0
          n = LibC.read(fds[0], buffer.to_unsafe.as(Void*), buffer.size)
          break if n == 0
          return if n < 0 && Errno.value != Errno::EINTR
          io.write(buffer.to_slice[0, n]) if n > 0
        end
      ensure
        LibC.close(fds[0])
      end
      io.to_slice
    end

    # Starts dragging *text* and the files *paths* out of *window*, which
    # must hold the pointer with a button down; returns false when it
    # cannot start.
    def start_drag(window : Surface, text : String?, paths : Array(String)) : Bool
      return false unless (data = @data_device) && (serial = drag_serial(window))
      data.start_drag(window, text, paths, serial)
    end

    # Starts dragging data of the types *mimes* out of *window*, reporting
    # to it with `DragSourceEvent`s.
    def offer_drag(window : Surface, mimes : Array(String), actions : DragAction) : Bool
      return false unless (data = @data_device) && (serial = drag_serial(window))
      data.offer_drag(window, mimes, actions, serial)
    end

    # Returns the serial of the button press a drag out of *window* starts
    # from, nil when no button is held in it.
    private def drag_serial(window : Surface) : UInt32?
      pointer = pointer_input
      pointer.button_serial if pointer.focus.same?(window) && !pointer.buttons.none?
    end

    def accept_drag(window : Surface, mime : String?, actions : DragAction, preferred : DragAction) : Nil
      @data_device.try &.accept_drag(window, mime, actions, preferred)
    end

    def read_drop(window : Surface, mime : String, block : Bytes? ->) : Bool
      @data_device.try(&.read_drop(window, mime, block)) || false
    end

    def finish_drop(window : Surface, action : DragAction) : Nil
      @data_device.try &.finish_drop(window, action)
    end

    def take_drop(window : Surface) : Nil
      @data_device.try &.take_drop(window)
    end

    # Queues *bytes* for writing to the non-blocking *fd*, closed after.
    protected def queue_write(fd : Int32, bytes : Bytes) : Nil
      @fd_watches.queue_write(fd, bytes)
    end

    # Watches *fd* for *ready*, calling *block* with what is ready.
    def watch(fd : Int32, ready : Ready, block : Ready ->) : Nil
      @fd_watches.watch(fd, ready, block)
    end

    def unwatch(fd : Int32) : Nil
      @fd_watches.unwatch(fd)
    end

    # Returns the `file://` URI of the absolute *path*.
    def self.file_uri(path : String) : String
      "file://" + URI.encode_path(path)
    end

    # Splits a `text/uri-list` into local file paths and the other URIs.
    def self.uri_list(text : String) : {Array(String), Array(String)}
      paths = [] of String
      others = [] of String
      text.each_line do |line|
        line = line.strip
        next if line.empty? || line.starts_with?('#')
        if line.starts_with?("file://")
          rest = line[7..]
          # Skip a host name: file://host/path.
          slash = rest.index('/') || next
          paths << URI.decode(rest[slash..])
        else
          others << line
        end
      end
      {paths, others}
    end
  end
end
