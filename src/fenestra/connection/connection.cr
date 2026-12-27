require "uri"
require "windowutil"
require "./event_clock"
require "./scroll_frame"
require "./pointer_input"
require "./keyboard_input"
require "./text_input"
require "./selection"
require "./drags"

module Fenestra
  # The program's connection to the compositor, shared by all windows. Runs
  # wayland's window loop and hands its input events to the surfaces.
  class Connection
    private TEXT_OFFERS = {"text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "TEXT", "STRING"}
    private TEXT_READS  = {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"}

    # Receives the events of the globals only fenestra uses; none need handling.
    private class Extras
    end

    def self.instance : Connection
      @@instance ||= new
    end

    # :nodoc:
    getter app : WindowUtil::Window::App
    # :nodoc:
    getter dmabuf : Wayland::Protocol::ZwpLinuxDmabufV1?
    # :nodoc:
    getter exporter : Wayland::Protocol::ZxdgExporterV2?
    # :nodoc:
    getter importer : Wayland::Protocol::ZxdgImporterV2?
    # :nodoc:
    getter toplevel_tag : Wayland::Protocol::XdgToplevelTagManagerV1?
    getter outputs = [] of Output
    # :nodoc:
    getter egl : Egl { Egl.new(display) }

    @surfaces = [] of Surface
    @globals : Wayland::GlobalList
    @extras : Wayland::EventQueue(Extras)
    @watches = {} of Int32 => Proc(Ready, Nil)
    @fired = [] of {Int32, Ready, Proc(Ready, Nil)}
    @woken = false

    private def initialize
      @app = Connection.open_app
      @wake_fd = LibC.eventfd(0, LibSys::EFD_CLOEXEC | LibSys::EFD_NONBLOCK)
      raise Error.new("Cannot create an eventfd: #{Errno.value.message}") if @wake_fd < 0

      @globals, @extras = Wayland.registry_queue_init(Extras, @app.connection)
      @extras_state = Extras.new
      @dmabuf = optional(Wayland::Protocol::ZwpLinuxDmabufV1, 2..3)
      @exporter = optional(Wayland::Protocol::ZxdgExporterV2, 1..1)
      @importer = optional(Wayland::Protocol::ZxdgImporterV2, 1..1)
      @toplevel_tag = optional(Wayland::Protocol::XdgToplevelTagManagerV1, 1..1)

      @pointer = uninitialized PointerInput
      @text_input = uninitialized TextInput
      @clipboard = uninitialized Selection
      @primary = uninitialized Selection
      @keyboard = KeyboardInput.new
      @drags = Drags.new
      @pointer = PointerInput.new(self)
      @text_input = TextInput.new(self)
      @clipboard = Selection.new(self, -> { @app.seats.first?.try(&.clipboard).as(WindowUtil::Window::Clipboard?) })
      @primary = Selection.new(self, -> { @app.seats.first?.try(&.primary_selection).as(WindowUtil::Window::Clipboard?) })

      @app.watch(@wake_fd) { drain_wakes }
      roundtrip
    end

    protected def self.open_app : WindowUtil::Window::App
      WindowUtil::Window::App.new(tablets: false)
    rescue Wayland::ConnectError
      raise Error.new("Cannot connect to a Wayland compositor (is WAYLAND_DISPLAY set?)")
    rescue error : WindowUtil::Window::MissingProtocol
      raise Error.new(missing(error))
    end

    private def self.missing(error : WindowUtil::Window::MissingProtocol) : String
      case error.interface_name
      when "wl_compositor"
        if error.message.try(&.includes?(": "))
          "The compositor's wl_compositor is older than version 4"
        else
          "The compositor has no wl_compositor"
        end
      when "xdg_wm_base" then "The compositor has no xdg_wm_base (xdg-shell)"
      else                    "The compositor has no #{error.interface_name}"
      end
    end

    # :nodoc:
    def display : Void*
      @app.display_ptr
    end

    # The modifiers held on the keyboard.
    def mods : Mods
      @keyboard.mods
    end

    # The serial of the latest key or button press, or else of the keyboard focus.
    def serial : UInt32
      if latest = @app.latest_serial
        return latest[1]
      end
      @app.seats.each do |seat|
        if serial = seat.selection_serial
          return serial
        end
      end
      0_u32
    end

    # Waits up to *timeout_ms* for events and handles them; -1 waits without a
    # limit. Returns early on `#wake`.
    def pump(timeout_ms : Int32) : Nil
      step(timeout_ms < 0 ? nil : timeout_ms.milliseconds)
    end

    # Handles events until the block returns true or *limit* has passed, and
    # returns whether it did.
    protected def wait_until(limit : Time::Span, & : -> Bool) : Bool
      deadline = Time.instant + limit
      until yield
        left = deadline - Time.instant
        return false if left <= Time::Span.zero
        step(left)
      end
      true
    end

    # Waits until the compositor has handled everything sent so far.
    def roundtrip : Nil
      checked { @extras.roundtrip(@extras_state) }
      step(Time::Span.zero)
    end

    def flush : Nil
      checked { @app.connection.flush }
    end

    # Ends a waiting `#pump`. Safe to call from any thread.
    def wake : Nil
      value = 1_u64
      LibC.write(@wake_fd, pointerof(value).as(Void*), 8)
    end

    # Returns whether `#wake` or a watched descriptor ended a wait since the last call.
    def woken? : Bool
      woken = @woken
      @woken = false
      woken
    end

    # Calls *block* from `#pump` whenever *fd* is ready.
    def watch(fd : Int32, ready : Ready, block : Ready ->) : Nil
      @watches[fd] = block
      @app.watch(fd, WindowUtil::Window::Ready.new(ready.value)) do |state|
        @fired << {fd, Ready.new(state.value), block}
      end
    end

    def unwatch(fd : Int32) : Nil
      @app.unwatch(fd) if @watches.delete(fd)
    end

    protected def add(window : Surface) : Nil
      @surfaces << window
    end

    protected def remove(window : Surface) : Nil
      @surfaces.reject!(&.same?(window))
      @pointer.forget(window)
      @keyboard.forget(window)
      @drags.forget(window)
    end

    # Passes an input event of *window* on to the part that translates it.
    protected def input(window : Surface, event : WindowUtil::Window::Event::Any) : Nil
      case event
      when WindowUtil::Window::Event::PointerModeChanged, WindowUtil::Window::Event::TextDeleted
      when WindowUtil::Window::Event::Pointer  then @pointer.event(window, event)
      when WindowUtil::Window::Event::Keyboard then @keyboard.event(window, event)
      when WindowUtil::Window::Event::Text     then @text_input.event(window, event)
      when WindowUtil::Window::Event::Drag     then @drags.event(window, event)
      end
    end

    protected def update_text_input(window : Surface) : Nil
      @text_input.update(window)
    end

    # Returns the shared `Output` of wayland's *native* one.
    protected def output(native : WindowUtil::Window::Output) : Output?
      @outputs.find(&.native.same?(native))
    end

    def clipboard : String?
      roundtrip
      @clipboard.text
    end

    def clipboard=(text : String) : Nil
      set_clipboard(Connection.text_data(text))
    end

    def clipboard_mimes : Array(String)
      roundtrip
      @clipboard.mimes
    end

    def clipboard(mime : String) : Bytes?
      roundtrip
      @clipboard.read(mime)
    end

    def set_clipboard(data : Hash(String, Bytes)) : Nil
      @clipboard.offer(data)
    end

    def primary_selection? : Bool
      @primary.supported?
    end

    def primary_selection : String?
      roundtrip
      @primary.text
    end

    def primary_selection=(text : String) : Nil
      set_primary_selection(Connection.text_data(text))
    end

    def primary_selection_mimes : Array(String)
      roundtrip
      @primary.mimes
    end

    def primary_selection(mime : String) : Bytes?
      roundtrip
      @primary.read(mime)
    end

    def set_primary_selection(data : Hash(String, Bytes)) : Nil
      @primary.offer(data)
    end

    protected def self.text_data(text : String) : Hash(String, Bytes)
      TEXT_OFFERS.to_h { |mime| {mime, text.to_slice} }
    end

    protected def self.text_mime(mimes : Array(String)) : String?
      TEXT_READS.find { |mime| mimes.includes?(mime) }
    end

    protected def start_drag(window : Surface, text : String?, paths : Array(String)) : Bool
      @drags.start_drag(window, text, paths)
    end

    protected def offer_drag(window : Surface, mimes : Array(String), actions : DragAction) : Bool
      @drags.offer_drag(window, mimes, actions)
    end

    protected def accept_drag(window : Surface, mime : String?, actions : DragAction, preferred : DragAction) : Nil
      @drags.accept_drag(window, mime, actions, preferred)
    end

    protected def read_drop(window : Surface, mime : String, block : Bytes? ->) : Bool
      @drags.read_drop(window, mime, block)
    end

    protected def finish_drop(window : Surface, action : DragAction) : Nil
      @drags.finish_drop(window, action)
    end

    protected def take_drop(window : Surface) : Nil
      @drags.take_drop(window)
    end

    # Yields the handle other programs know *surface* by, once it is there;
    # returns nil when the compositor has no such handles.
    protected def export(surface : Wayland::Protocol::WlSurface, &block : String ->) : Wayland::Protocol::ZxdgExportedV2?
      @exporter.try &.export_toplevel(surface, @extras.handle) do |_, _, event|
        block.call(event.handle) if event.is_a?(Wayland::Protocol::ZxdgExportedV2::Event::Handle)
      end
    end

    # Yields when the window behind *handle* is gone.
    protected def import(handle : String, &block : ->) : Wayland::Protocol::ZxdgImportedV2?
      @importer.try &.import_toplevel(handle, @extras.handle) do |_, _, event|
        block.call if event.is_a?(Wayland::Protocol::ZxdgImportedV2::Event::Destroyed)
      end
    end

    private def optional(type : T.class, versions : Range(Int32, Int32)) : T? forall T
      @globals.bind(type, versions, Wayland::NoopData.new)
    rescue Wayland::BindError
      nil
    end

    # Runs one turn of wayland's loop. Watch blocks run after it, so they may
    # wait for events themselves.
    private def step(timeout : Time::Span?) : Nil
      checked do
        @app.step(timeout, idle: true)
        @extras.dispatch_pending(@extras_state)
      end
      update_outputs
      run_watches
      flush
    end

    private def run_watches : Nil
      return if @fired.empty?
      fired = @fired
      @fired = [] of {Int32, Ready, Proc(Ready, Nil)}
      @woken = true
      fired.each do |fd, ready, block|
        block.call(ready) if @watches[fd]? == block
      end
    end

    private def drain_wakes : Nil
      value = 0_u64
      @woken = true if LibC.read(@wake_fd, pointerof(value).as(Void*), 8) == 8
    end

    private def update_outputs : Nil
      current = @app.outputs
      return if current.size == @outputs.size && @outputs.all? { |output| current.includes?(output.native) }
      gone = @outputs.reject { |output| current.includes?(output.native) }
      @outputs = current.map { |native| output(native) || Output.new(native) }
      gone.each { |output| @surfaces.dup.each(&.output_removed(output)) }
    end

    private def checked(&)
      yield
    rescue error : Wayland::IOError
      raise Error.new("The Wayland connection failed: #{error.errno.message}")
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
