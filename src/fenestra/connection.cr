require "uri"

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

    # Presses within this many milliseconds of the previous one continue
    # its click count ...
    private CLICK_MS = 400
    # ... when within this many logical pixels of it.
    private CLICK_DISTANCE = 4.0

    # Linux button codes from BTN_LEFT on, as kitty numbers them.
    private BUTTONS = {
      0x110 => MouseButton::Left, 0x111 => MouseButton::Right, 0x112 => MouseButton::Middle,
      0x113 => MouseButton::Back, 0x114 => MouseButton::Forward, 0x115 => MouseButton::Button6,
      0x116 => MouseButton::Button7, 0x117 => MouseButton::Button8,
    }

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
    getter egl : Egl { Egl.new(@display) }

    @registry : Wayland::WlRegistry
    @constraints : Wayland::ZwpPointerConstraintsV1?
    @relative_manager : Wayland::ZwpRelativePointerManagerV1?
    @relative : Wayland::ZwpRelativePointerV1?
    @cursor_shapes : Wayland::WpCursorShapeManagerV1?
    @cursor_device : Wayland::WpCursorShapeDeviceV1?
    @data_manager : Wayland::WlDataDeviceManager?
    @data_device : Wayland::WlDataDevice?
    @text_manager : Wayland::ZwpTextInputManagerV3?
    @text_input : Wayland::ZwpTextInputV3?
    @background_effects : Wayland::ExtBackgroundEffectManagerV1?
    @background_blur = false
    @pointer : Wayland::WlPointer?
    @keyboard : Wayland::WlKeyboard?
    @keys = Keyboard.new
    @windows = {} of UInt64 => Surface
    @wake_fd : Int32
    @woken = false

    # Pointer state.
    @pointer_focus : Surface?
    @enter_serial = 0_u32
    @pointer_x = 0.0
    @pointer_y = 0.0
    # Buttons whose presses were reported, and the counts of those presses.
    @buttons = MouseButtons::None
    @counts = StaticArray(Int32, 8).new(0)
    # The previous press: button, time in ms, x, y.
    @last_press = {MouseButton::Left, Int64::MIN // 2, 0.0, 0.0}
    @mouse_serial = 0_u32
    # Event times: the system's 32-bit milliseconds extended to 64 bits,
    # the latest time reported, and the offset of `Fenestra.now_ms`
    # from the system clock, for events without a time.
    @os_ms : Int64? = nil
    @os_raw = 0_u32
    @time_ms = 0_i64
    @clock = 0.0
    # Scroll axes gathered over one pointer frame.
    @scroll_px = {0.0, 0.0}
    @scroll_120 = {0.0, 0.0}
    @scroll_discrete = false
    @scroll_source : ScrollSource?
    @scroll_stop = false
    @scroll_inverted = false
    @scrolled = false
    @gesture = false

    # Keyboard state.
    @keyboard_focus : Surface?
    @held = [] of UInt32
    @repeat_rate = 25
    @repeat_delay = 600
    @repeat_code : UInt32?
    @repeat_at = 0.0

    # Cursor theme fallback.
    @theme = Pointer(Void).null
    @theme_scale = 0
    @cursor_surface : Wayland::WlSurface?

    # Text input state.
    @text_window : Surface?
    @text_commits = 0_u32
    @preedit = ""
    @pending_preedit : {String, Int32, Int32}?
    @pending_commit : String?

    # Clipboard and drag and drop.
    @offers = {} of UInt64 => Offer
    @selection : Offer?
    @drag : Offer?
    @drag_window : Surface?
    @drag_x = 0.0
    @drag_y = 0.0
    @dropped = false
    @source : Wayland::WlDataSource?
    @drag_source : Wayland::WlDataSource?
    @drag_serial = 0_u32
    # The drop a window holds (`Surface#hold_drops?`).
    @held_drop : Offer?
    @held_window : Surface?
    # Offers being read, by the read end of their pipe.
    @reads = {} of Int32 => Offer
    @read_buffer = Bytes.new(65536)
    @button_serial = 0_u32
    @own_text : String?
    @writes = [] of Write
    @watches = {} of Int32 => {Ready, Proc(Ready, Nil)}

    # A pending write of clipboard text to a reader's pipe.
    private class Write
      getter fd : Int32
      getter bytes : Bytes
      property offset = 0

      def initialize(@fd : Int32, @bytes : Bytes)
      end
    end

    # Data another client offers: the clipboard or a drag.
    private class Offer
      getter proxy : Wayland::WlDataOffer
      getter mimes = [] of String
      property actions = 0_u32
      property accepted : String?

      def initialize(@proxy : Wayland::WlDataOffer)
      end
    end

    private def initialize
      @display = LibWayland.wl_display_connect(nil)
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
        device = manager.get_data_device(seat)
        device.on_event { |opcode, args| data_event(opcode, args) }
        @data_device = device
      end
      if manager = @text_manager
        input = manager.get_text_input(seat)
        input.on_event { |opcode, args| text_event(opcode, args) }
        @text_input = input
      end
    end

    private def capabilities(caps : UInt32) : Nil
      seat = @seat.not_nil!
      has_pointer = caps & Wayland::WlSeat::Capability::POINTER != 0
      has_keyboard = caps & Wayland::WlSeat::Capability::KEYBOARD != 0
      if has_pointer && @pointer.nil?
        pointer = seat.get_pointer
        pointer.on_event { |opcode, args| pointer_event(opcode, args) }
        @pointer = pointer
        @cursor_device = @cursor_shapes.try &.get_pointer(pointer)
        @windows.each_value { |window| constrain(window) }
      elsif !has_pointer && (pointer = @pointer)
        @relative.try &.destroy
        @relative = nil
        @cursor_device.try &.destroy
        @cursor_device = nil
        pointer.version >= 3 ? pointer.release : pointer.destroy
        @pointer = nil
        @pointer_focus = nil
      end
      if has_keyboard && @keyboard.nil?
        keyboard = seat.get_keyboard
        keyboard.on_event { |opcode, args| keyboard_event(opcode, args) }
        @keyboard = keyboard
      elsif !has_keyboard && (keyboard = @keyboard)
        keyboard.version >= 3 ? keyboard.release : keyboard.destroy
        @keyboard = nil
        @keyboard_focus = nil
        @repeat_code = nil
      end
    end

    protected def add(window : Surface) : Nil
      @windows[window.surface.to_unsafe.address] = window
    end

    protected def remove(window : Surface) : Nil
      @windows.delete(window.surface.to_unsafe.address)
      @pointer_focus = nil if @pointer_focus.same?(window)
      if @keyboard_focus.same?(window)
        @keyboard_focus = nil
        @repeat_code = nil
      end
      @text_window = nil if @text_window.same?(window)
      @drag_window = nil if @drag_window.same?(window)
    end

    private def window(surface : Void*) : Surface?
      surface.null? ? nil : @windows[surface.address]?
    end

    # Reads and dispatches events, waiting up to *timeout_ms* milliseconds
    # (-1: no limit) for the first; returns early on `#wake`.
    def pump(timeout_ms : Int32) : Nil
      while LibWayland.wl_display_prepare_read(@display) != 0
        LibWayland.wl_display_dispatch_pending(@display)
        Wayland.raise_pending
      end
      LibWayland.wl_display_flush(@display)
      if code = @repeat_code
        wait = Math.max(0, (@repeat_at - Fenestra.now_ms).ceil.to_i)
        timeout_ms = timeout_ms < 0 ? wait : Math.min(timeout_ms, wait)
      end
      writes = @writes.size
      watched = @watches.keys
      fds = Array(LibSys::PollFd).new(2 + writes + watched.size)
      fds << LibSys::PollFd.new(fd: LibWayland.wl_display_get_fd(@display), events: LibSys::POLLIN)
      fds << LibSys::PollFd.new(fd: @wake_fd, events: LibSys::POLLIN)
      @writes.each { |w| fds << LibSys::PollFd.new(fd: w.fd, events: LibSys::POLLOUT) }
      watched.each { |fd| fds << LibSys::PollFd.new(fd: fd, events: poll_events(@watches[fd][0])) }
      ready = LibSys.poll(fds.to_unsafe, fds.size, timeout_ms)
      if ready > 0 && fds[0].revents & LibSys::POLLIN != 0
        LibWayland.wl_display_read_events(@display)
      else
        LibWayland.wl_display_cancel_read(@display)
      end
      LibWayland.wl_display_dispatch_pending(@display)
      Wayland.raise_pending
      check_error
      if ready > 0 && fds[1].revents != 0
        value = 0_u64
        LibC.read(@wake_fd, pointerof(value).as(Void*), 8)
        @woken = true
      end
      write_pending(fds, writes) if ready > 0
      notify_watches(fds, 2 + writes, watched) if ready > 0
      repeat
      LibWayland.wl_display_flush(@display)
    end

    # Dispatches events already read and sends pending requests.
    def roundtrip : Nil
      LibWayland.wl_display_roundtrip(@display)
      Wayland.raise_pending
      check_error
    end

    def flush : Nil
      LibWayland.wl_display_flush(@display)
    end

    private def check_error : Nil
      code = LibWayland.wl_display_get_error(@display)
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

    # Pointer events.

    private def pointer_event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Wayland::WlPointer::ON_ENTER
        @enter_serial = args[0].u
        @pointer_focus = focus = window(args[1].o)
        @pointer_x = Wayland.fixed(args[2].i)
        @pointer_y = Wayland.fixed(args[3].i)
        @buttons = MouseButtons::None
        if focus
          focus.push(MouseEnterEvent.new(next_serial, @pointer_x, @pointer_y, @buttons, @keys.mods, now_time))
          apply_cursor(focus)
        end
      when Wayland::WlPointer::ON_LEAVE
        flush_scroll
        if focus = @pointer_focus
          if @gesture
            @gesture = false
            push_scroll(focus, 0.0, 0.0, ScrollUnit::Pixels, ScrollSource::Finger, ScrollPhase::Cancelled, now_time)
          end
          # The pointer was taken away with buttons held: release them.
          8.times do |i|
            button = MouseButton.new(i + 1)
            next unless @buttons.includes?(button)
            @buttons &= ~button.flag
            focus.push(MouseReleaseEvent.new(next_serial, @pointer_x, @pointer_y, @buttons, @keys.mods, now_time,
              button, @counts[i]))
          end
          focus.push(MouseLeaveEvent.new(next_serial, @pointer_x, @pointer_y, @buttons, @keys.mods, now_time))
        end
        @buttons = MouseButtons::None
        @pointer_focus = nil
      when Wayland::WlPointer::ON_MOTION
        time = os_time(args[0].u)
        x = Wayland.fixed(args[1].i)
        y = Wayland.fixed(args[2].i)
        return if x == @pointer_x && y == @pointer_y
        @pointer_x = x
        @pointer_y = y
        @pointer_focus.try &.push(MouseMotionEvent.new(next_serial, x, y, @buttons, @keys.mods, time))
      when Wayland::WlPointer::ON_BUTTON
        @serial = args[0].u
        time = os_time(args[1].u)
        return unless (focus = @pointer_focus) && (button = BUTTONS[args[2].u.to_i]?)
        index = button.value - 1
        if args[3].u == Wayland::WlPointer::ButtonState::PRESSED
          return if @buttons.includes?(button)
          @button_serial = args[0].u
          @buttons |= button.flag
          @counts[index] = count(button)
          focus.push(MousePressEvent.new(next_serial, @pointer_x, @pointer_y, @buttons, @keys.mods, time,
            button, @counts[index]))
        else
          return unless @buttons.includes?(button)
          @buttons &= ~button.flag
          focus.push(MouseReleaseEvent.new(next_serial, @pointer_x, @pointer_y, @buttons, @keys.mods, time,
            button, @counts[index]))
        end
      when Wayland::WlPointer::ON_AXIS
        @scroll_time = os_time(args[0].u)
        value = Wayland.fixed(args[2].i)
        @scroll_px = add_axis(@scroll_px, args[1].u, value)
        @scrolled = true
        flush_scroll if @pointer.try(&.version.< 5)
      when Wayland::WlPointer::ON_AXIS_SOURCE
        @scroll_source = case args[0].u
                         when Wayland::WlPointer::AxisSource::WHEEL      then ScrollSource::Wheel
                         when Wayland::WlPointer::AxisSource::FINGER     then ScrollSource::Finger
                         when Wayland::WlPointer::AxisSource::CONTINUOUS then ScrollSource::Continuous
                         when Wayland::WlPointer::AxisSource::WHEEL_TILT then ScrollSource::WheelTilt
                         else                                                 ScrollSource::Unknown
                         end
      when Wayland::WlPointer::ON_AXIS_STOP
        @scroll_time = os_time(args[0].u)
        @scroll_stop = true
        @scrolled = true
      when Wayland::WlPointer::ON_AXIS_DISCRETE
        # Superseded by value120 from version 8 on.
        if @pointer.try(&.version.< 8)
          @scroll_120 = add_axis(@scroll_120, args[0].u, args[1].i * 120.0)
          @scroll_discrete = true
        end
      when Wayland::WlPointer::ON_AXIS_VALUE120
        @scroll_120 = add_axis(@scroll_120, args[0].u, args[1].i.to_f)
        @scroll_discrete = true
      when Wayland::WlPointer::ON_AXIS_RELATIVE_DIRECTION
        @scroll_inverted = true if args[1].u == Wayland::WlPointer::AxisRelativeDirection::INVERTED
      when Wayland::WlPointer::ON_FRAME
        flush_scroll
      end
    end

    @scroll_time : Time::Span?

    private def add_axis(sums : {Float64, Float64}, axis : UInt32, value : Float64) : {Float64, Float64}
      if axis == Wayland::WlPointer::Axis::VERTICAL_SCROLL
        {sums[0], sums[1] + value}
      else
        {sums[0] + value, sums[1]}
      end
    end

    # Reports the scrolling of one pointer frame: wheels in 120ths of a
    # click, other devices in pixels as gestures between `axis_stop`s.
    private def flush_scroll : Nil
      if @scrolled && (focus = @pointer_focus)
        time = @scroll_time || now_time
        wheel = @scroll_discrete || @scroll_source.try { |s| s.wheel? || s.wheel_tilt? }
        source = @scroll_source || (@scroll_discrete ? ScrollSource::Wheel : ScrollSource::Unknown)
        if wheel && @scroll_discrete
          dx, dy = @scroll_120
          push_scroll(focus, dx, dy, ScrollUnit::Wheel, source, ScrollPhase::None, time) unless dx == 0 && dy == 0
        else
          dx, dy = @scroll_px
          if wheel || @pointer.try(&.version.< 5)
            push_scroll(focus, dx, dy, ScrollUnit::Pixels, source, ScrollPhase::None, time) unless dx == 0 && dy == 0
          else
            unless dx == 0 && dy == 0
              phase = @gesture ? ScrollPhase::Continued : ScrollPhase::Began
              @gesture = true
              push_scroll(focus, dx, dy, ScrollUnit::Pixels, source, phase, time)
            end
            if @scroll_stop && @gesture
              @gesture = false
              push_scroll(focus, 0.0, 0.0, ScrollUnit::Pixels, source, ScrollPhase::Ended, time)
            end
          end
        end
      end
      @scrolled = false
      @scroll_px = {0.0, 0.0}
      @scroll_120 = {0.0, 0.0}
      @scroll_discrete = false
      @scroll_source = nil
      @scroll_stop = false
      @scroll_inverted = false
      @scroll_time = nil
    end

    private def push_scroll(focus : Surface, dx : Float64, dy : Float64, unit : ScrollUnit, source : ScrollSource,
                            phase : ScrollPhase, time : Time::Span) : Nil
      focus.push(ScrollEvent.new(next_serial, @pointer_x, @pointer_y, @buttons, @keys.mods, time, dx, dy, unit,
        source, phase, false, @scroll_inverted))
    end

    # Returns the click count of a press of *button* now, continuing the
    # previous press's count when close to it in time and place.
    private def count(button : MouseButton) : Int32
      last, at, x, y = @last_press
      near = Math.hypot(@pointer_x - x, @pointer_y - y) <= CLICK_DISTANCE
      previous = @counts[last.value - 1]
      @last_press = {button, @time_ms, @pointer_x, @pointer_y}
      last == button && @time_ms - at <= CLICK_MS && near ? previous + 1 : 1
    end

    # Returns the next mouse event serial: never 0, wrapping from
    # 2147483647 to 1.
    private def next_serial : UInt32
      @mouse_serial = @mouse_serial >= Int32::MAX ? 1_u32 : @mouse_serial + 1
    end

    # Returns the time of a system event at *ms*, on a clock that never
    # goes back.
    private def os_time(ms : UInt32) : Time::Span
      if os = @os_ms
        os += (ms &- @os_raw).to_i32!
      else
        os = ms.to_i64
      end
      @os_ms = os
      @os_raw = ms
      @clock = Fenestra.now_ms - os
      advance(os)
    end

    # Returns the time of an event the system gave no time for.
    private def now_time : Time::Span
      advance((Fenestra.now_ms - @clock).to_i64)
    end

    private def advance(ms : Int64) : Time::Span
      @time_ms = ms if ms > @time_ms
      @time_ms.milliseconds
    end

    # Keyboard events.

    private def keyboard_event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Wayland::WlKeyboard::ON_KEYMAP
        fd = args[1].h
        size = args[2].u
        begin
          if args[0].u == Wayland::WlKeyboard::KeymapFormat::XKB_V1
            data = LibC.mmap(Pointer(Void).null, size, LibSys::PROT_READ, LibSys::MAP_PRIVATE, fd, 0)
            unless data.address == UInt64::MAX
              @keys.keymap = String.new(data.as(UInt8*))
              LibC.munmap(data, size)
            end
          end
        ensure
          LibC.close(fd)
        end
      when Wayland::WlKeyboard::ON_ENTER
        @serial = args[0].u
        @keyboard_focus = focus = window(args[1].o)
        focus.try &.push(FocusEvent.new(true))
      when Wayland::WlKeyboard::ON_LEAVE
        if focus = @keyboard_focus
          @held.each { |code| focus.key(@keys.event(code, KeyAction::Release)) }
          focus.push(FocusEvent.new(false))
        end
        @held.clear
        @repeat_code = nil
        @keyboard_focus = nil
      when Wayland::WlKeyboard::ON_KEY
        @serial = args[0].u
        code = args[2].u
        case args[3].u
        when Wayland::WlKeyboard::KeyState::PRESSED
          @held << code unless @held.includes?(code)
          @keyboard_focus.try &.key(@keys.event(code, KeyAction::Press))
          if @repeat_rate > 0 && @keys.repeats?(code)
            @repeat_code = code
            @repeat_at = Fenestra.now_ms + @repeat_delay
          end
        when Wayland::WlKeyboard::KeyState::RELEASED
          @held.delete(code)
          @repeat_code = nil if @repeat_code == code
          @keyboard_focus.try &.key(@keys.event(code, KeyAction::Release))
        else
          # Version 10 compositors may repeat keys themselves.
          @keyboard_focus.try &.key(@keys.event(code, KeyAction::Repeat))
        end
      when Wayland::WlKeyboard::ON_MODIFIERS
        @keys.modifiers(args[1].u, args[2].u, args[3].u, args[4].u)
      when Wayland::WlKeyboard::ON_REPEAT_INFO
        @repeat_rate = args[0].i
        @repeat_delay = args[1].i
        @repeat_code = nil if @repeat_rate <= 0
      end
    end

    private def repeat : Nil
      return unless (code = @repeat_code) && (focus = @keyboard_focus)
      now = Fenestra.now_ms
      return if now < @repeat_at
      focus.key(@keys.event(code, KeyAction::Repeat))
      interval = 1000.0 / @repeat_rate
      @repeat_at += interval
      # Behind after a stall: resume the rhythm from now instead of bursting.
      @repeat_at = now + interval if @repeat_at < now
    end

    # Returns the modifiers held now.
    def mods : Mods
      @keys.mods
    end

    # Cursors, pointer lock and relative motion.

    # Shows *window*'s cursor when the pointer is over it.
    protected def apply_cursor(window : Surface) : Nil
      return unless @pointer_focus.same?(window) && (pointer = @pointer)
      if !window.cursor_visible?
        pointer.set_cursor(@enter_serial, nil, 0, 0)
      elsif image = window.cursor_image
        buffer, hot_x, hot_y = image
        surface = cursor_surface
        surface.set_buffer_scale(1)
        surface.attach(buffer.buffer, 0, 0)
        surface.damage_buffer(0, 0, buffer.width, buffer.height)
        surface.commit
        pointer.set_cursor(@enter_serial, surface, hot_x, hot_y)
      elsif device = @cursor_device
        device.set_shape(@enter_serial, window.cursor.value.to_u32 + 1)
      else
        themed_cursor(pointer, window)
      end
    end

    private def cursor_surface : Wayland::WlSurface
      @cursor_surface ||= @compositor.create_surface
    end

    private def themed_cursor(pointer : Wayland::WlPointer, window : Surface) : Nil
      scale = Math.max(1, window.scale.ceil.to_i)
      if @theme.null? || @theme_scale != scale
        LibWaylandCursor.wl_cursor_theme_destroy(@theme) unless @theme.null?
        size = ENV["XCURSOR_SIZE"]?.try(&.to_i?) || 24
        @theme = LibWaylandCursor.wl_cursor_theme_load(ENV["XCURSOR_THEME"]?.try(&.to_unsafe) || Pointer(UInt8).null, size * scale, @shm.to_unsafe)
        @theme_scale = scale
        return if @theme.null?
      end
      name = window.cursor.to_s.underscore.tr("_", "-")
      cursor = LibWaylandCursor.wl_cursor_theme_get_cursor(@theme, name)
      cursor = LibWaylandCursor.wl_cursor_theme_get_cursor(@theme, "left_ptr") if cursor.null?
      return if cursor.null? || cursor.value.image_count == 0
      image = cursor.value.images[0]
      buffer = Wayland::WlBuffer.new(LibWaylandCursor.wl_cursor_image_get_buffer(image))
      surface = cursor_surface
      surface.set_buffer_scale(scale)
      surface.attach(buffer, 0, 0)
      surface.damage_buffer(0, 0, image.value.width.to_i, image.value.height.to_i)
      surface.commit
      pointer.set_cursor(@enter_serial, surface, image.value.hotspot_x.to_i // scale,
        image.value.hotspot_y.to_i // scale)
    end

    # Locks or confines the pointer to *window* as it asks, and starts
    # relative motion when it wants it.
    protected def constrain(window : Surface) : Nil
      return unless pointer = @pointer
      if window.relative_motion? || window.pointer_lock?
        if @relative.nil? && (manager = @relative_manager)
          relative = manager.get_relative_pointer(pointer)
          relative.on_event do |opcode, args|
            if opcode == Wayland::ZwpRelativePointerV1::ON_RELATIVE_MOTION && (focus = @pointer_focus) &&
               (focus.relative_motion? || focus.pointer_lock?)
              focus.push(RelativeMotionEvent.new(Wayland.fixed(args[2].i), Wayland.fixed(args[3].i),
                Wayland.fixed(args[4].i), Wayland.fixed(args[5].i)))
            end
          end
          @relative = relative
        end
      end
      return unless constraints = @constraints
      window.release_constraint
      if window.pointer_lock?
        locked = constraints.lock_pointer(window.surface, pointer, nil, Wayland::ZwpPointerConstraintsV1::Lifetime::PERSISTENT)
        locked.on_event do |opcode, _|
          case opcode
          when Wayland::ZwpLockedPointerV1::ON_LOCKED   then window.push(PointerLockEvent.new(true))
          when Wayland::ZwpLockedPointerV1::ON_UNLOCKED then window.push(PointerLockEvent.new(false))
          end
        end
        window.constraint = locked
      elsif window.pointer_confine?
        confined = constraints.confine_pointer(window.surface, pointer, nil, Wayland::ZwpPointerConstraintsV1::Lifetime::PERSISTENT)
        confined.on_event { }
        window.constraint = confined
      end
    end

    # Text input.

    # Enables or disables the input method for *window* after it changed
    # what it wants.
    protected def update_text_input(window : Surface) : Nil
      return unless (input = @text_input) && @text_window.same?(window)
      if window.text_input?
        input.enable
        input.set_content_type(Wayland::ZwpTextInputV3::ContentHint::NONE, Wayland::ZwpTextInputV3::ContentPurpose::NORMAL)
        x, y, w, h = window.text_cursor
        input.set_cursor_rectangle(x, y, w, h)
      else
        input.disable
      end
      input.commit
      @text_commits &+= 1
    end

    private def text_event(opcode : UInt32, args : Wayland::Args) : Nil
      input = @text_input.not_nil!
      case opcode
      when Wayland::ZwpTextInputV3::ON_ENTER
        @text_window = window(args[0].o)
        @text_window.try { |w| update_text_input(w) if w.text_input? }
      when Wayland::ZwpTextInputV3::ON_LEAVE
        input.disable
        input.commit
        @text_commits &+= 1
        if (w = @text_window) && !@preedit.empty?
          w.push(PreeditEvent.new("", 0, 0))
        end
        @preedit = ""
        @text_window = nil
      when Wayland::ZwpTextInputV3::ON_PREEDIT_STRING
        @pending_preedit = {Wayland.string(args, 0) || "", args[1].i, args[2].i}
      when Wayland::ZwpTextInputV3::ON_COMMIT_STRING
        @pending_commit = Wayland.string(args, 0)
      when Wayland::ZwpTextInputV3::ON_DONE
        preedit = @pending_preedit || {"", 0, 0}
        commit = @pending_commit
        @pending_preedit = nil
        @pending_commit = nil
        return unless w = @text_window
        if preedit[0] != @preedit || !preedit[0].empty?
          w.push(PreeditEvent.new(*preedit))
          @preedit = preedit[0]
        end
        w.push(TextEvent.new(commit)) if commit && !commit.empty?
      end
    end

    # Clipboard.

    # Returns the clipboard's text, nil when it holds none.
    def clipboard : String?
      return @own_text if @source
      return unless offer = @selection
      mime = text_mime(offer) || return
      receive(offer, mime).try { |bytes| String.new(bytes) }
    end

    # Offers *text* as the clipboard's content.
    def clipboard=(text : String) : Nil
      return unless (manager = @data_manager) && (device = @data_device)
      @source.try &.destroy
      source = manager.create_data_source
      {"text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "TEXT", "STRING"}.each { |m| source.offer(m) }
      source.on_event do |opcode, args|
        case opcode
        when Wayland::WlDataSource::ON_SEND
          fd = args[1].h
          if own = @own_text
            LibC.fcntl(fd, LibSys::F_SETFL, LibC.fcntl(fd, LibSys::F_GETFL, 0) | LibSys::O_NONBLOCK)
            @writes << Write.new(fd, own.to_slice)
          else
            LibC.close(fd)
          end
        when Wayland::WlDataSource::ON_CANCELLED
          source.destroy
          if @source.same?(source)
            @source = nil
            @own_text = nil
          end
        end
      end
      @source = source
      @own_text = text
      device.set_selection(source, @serial)
      flush
    end

    # Starts dragging *text* and the files *paths* out of *window*, which
    # must hold the pointer with a button down; returns false when it
    # cannot start.
    def start_drag(window : Surface, text : String?, paths : Array(String)) : Bool
      return false if text.nil? && paths.empty?
      payload = {} of String => Bytes
      unless paths.empty?
        payload["text/uri-list"] = paths.join { |path| Connection.file_uri(path) + "\r\n" }.to_slice
      end
      plain = (text || paths.join('\n')).to_slice
      {"text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "TEXT", "STRING"}.each { |m| payload[m] = plain }
      begin_drag(window, payload.keys, DragAction::Copy) do |event|
        if request = event.request
          payload[request.mime]?.try { |bytes| request.reply(bytes) } || request.fail
        end
      end
    end

    # Starts dragging data of the types *mimes* out of *window*, reporting
    # to it with `DragSourceEvent`s.
    def offer_drag(window : Surface, mimes : Array(String), actions : DragAction) : Bool
      return false if mimes.empty?
      begin_drag(window, mimes, actions) { |event| window.push(event) }
    end

    private def begin_drag(window : Surface, mimes : Array(String), actions : DragAction,
                           &handler : DragSourceEvent ->) : Bool
      return false unless (manager = @data_manager) && (device = @data_device)
      return false unless @pointer_focus.same?(window) && !@buttons.none?
      @drag_source.try &.destroy
      source = manager.create_data_source
      mimes.each { |m| source.offer(m) }
      source.set_actions(actions.value.to_u32) if source.version >= 3
      source.on_event do |opcode, args|
        case opcode
        when Wayland::WlDataSource::ON_TARGET
          handler.call(DragSourceEvent.new(DragStatus::Target, Wayland.string(args, 0)))
        when Wayland::WlDataSource::ON_SEND
          fd = args[1].h
          LibC.fcntl(fd, LibSys::F_SETFL, LibC.fcntl(fd, LibSys::F_GETFL, 0) | LibSys::O_NONBLOCK)
          request = DragRequest.new(Wayland.string(args, 0) || "", fd, self)
          handler.call(DragSourceEvent.new(DragStatus::Request, request.mime, request: request))
        when Wayland::WlDataSource::ON_ACTION
          handler.call(DragSourceEvent.new(DragStatus::Action, action: DragAction.new(args[0].u.to_i32)))
        when Wayland::WlDataSource::ON_DND_DROP_PERFORMED
          handler.call(DragSourceEvent.new(DragStatus::Dropped))
        when Wayland::WlDataSource::ON_CANCELLED, Wayland::WlDataSource::ON_DND_FINISHED
          source.destroy
          @drag_source = nil if @drag_source.same?(source)
          done = opcode == Wayland::WlDataSource::ON_CANCELLED ? DragStatus::Cancelled : DragStatus::Finished
          handler.call(DragSourceEvent.new(done))
        end
      end
      @drag_source = source
      device.start_drag(source, window.surface, nil, @button_serial)
      flush
      true
    end

    # Queues *bytes* for writing to the non-blocking *fd*, closed after.
    protected def queue_write(fd : Int32, bytes : Bytes) : Nil
      @writes << Write.new(fd, bytes)
    end

    # Returns the `file://` URI of the absolute *path*.
    def self.file_uri(path : String) : String
      "file://" + URI.encode_path(path)
    end

    # Watches *fd* for *ready*, calling *block* with what is ready.
    def watch(fd : Int32, ready : Ready, block : Ready ->) : Nil
      @watches[fd] = {ready, block}
    end

    def unwatch(fd : Int32) : Nil
      @watches.delete(fd)
    end

    private def poll_events(ready : Ready) : Int16
      events = 0_i16
      events |= LibSys::POLLIN if ready.read?
      events |= LibSys::POLLOUT if ready.write?
      events
    end

    private def notify_watches(fds : Array(LibSys::PollFd), first : Int32, watched : Array(Int32)) : Nil
      watched.each_with_index do |fd, i|
        revents = fds[first + i].revents
        next if revents == 0
        next unless entry = @watches[fd]?
        got = Ready::None
        got |= Ready::Read if revents & LibSys::POLLIN != 0
        got |= Ready::Write if revents & LibSys::POLLOUT != 0
        got |= Ready::Hangup if revents & (LibSys::POLLHUP | LibSys::POLLERR) != 0
        @woken = true
        entry[1].call(got)
      end
    end

    private def write_pending(fds : Array(LibSys::PollFd), writes : Int32) : Nil
      finished = [] of Write
      # Writes queued while dispatching have no poll entry yet.
      @writes.first(writes).each_with_index do |w, i|
        next if fds[i + 2].revents == 0
        n = LibC.write(w.fd, (w.bytes + w.offset).to_unsafe.as(Void*), w.bytes.size - w.offset)
        w.offset += n if n > 0
        finished << w if n < 0 && Errno.value != Errno::EAGAIN || w.offset >= w.bytes.size
      end
      finished.each do |w|
        LibC.close(w.fd)
        @writes.delete(w)
      end
    end

    private def text_mime(offer : Offer) : String?
      {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"}.find { |m| offer.mimes.includes?(m) }
    end

    # Reads what *offer* holds as *mime*; nil when it sends nothing
    # within two seconds.
    private def receive(offer : Offer, mime : String) : Bytes?
      fds = uninitialized Int32[2]
      return if LibC.pipe2(fds, LibSys::O_CLOEXEC) != 0
      offer.proxy.receive(mime, fds[1])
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

    # Drag and drop.

    private def data_event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Wayland::WlDataDevice::ON_DATA_OFFER
        offer = Offer.new(Wayland::WlDataOffer.new(args[0].o))
        offer.proxy.on_event do |op, a|
          case op
          when Wayland::WlDataOffer::ON_OFFER          then offer.mimes << (Wayland.string(a, 0) || "")
          when Wayland::WlDataOffer::ON_SOURCE_ACTIONS then offer.actions = a[0].u
          end
        end
        @offers[offer.proxy.to_unsafe.address] = offer
      when Wayland::WlDataDevice::ON_ENTER
        drag = offer(args[4].o)
        @drag = drag
        @dropped = false
        @drag_window = window(args[1].o)
        @drag_x = Wayland.fixed(args[2].i)
        @drag_y = Wayland.fixed(args[3].i)
        @drag_serial = args[0].u
        return unless drag
        mime = drop_mime(drag)
        accept(drag, mime, DragAction::Copy | DragAction::Move, DragAction::Copy)
        @drag_window.try &.push(drag_event(DragPhase::Enter, drag))
      when Wayland::WlDataDevice::ON_MOTION
        @drag_x = Wayland.fixed(args[1].i)
        @drag_y = Wayland.fixed(args[2].i)
        if (w = @drag_window) && (drag = @drag)
          w.push(drag_event(DragPhase::Move, drag))
        end
      when Wayland::WlDataDevice::ON_LEAVE
        unless @dropped
          if (w = @drag_window) && (drag = @drag)
            w.push(drag_event(DragPhase::Leave, drag))
          end
          @drag.try { |d| discard(d) }
        end
        @drag = nil
        @drag_window = nil
        @dropped = false
      when Wayland::WlDataDevice::ON_DROP
        drop
      when Wayland::WlDataDevice::ON_SELECTION
        selection = offer(args[0].o)
        @selection.try { |s| discard(s) unless s.same?(selection) || s.same?(@drag) }
        @selection = selection
        # Offers that became neither selection nor drag are spent, unless
        # held or being read.
        @offers.values.each do |o|
          discard(o) unless o.same?(@selection) || o.same?(@drag) || o.same?(@held_drop) || @reads.values.any?(&.same?(o))
        end
      end
    end

    private def offer(pointer : Void*) : Offer?
      pointer.null? ? nil : @offers[pointer.address]?
    end

    private def discard(offer : Offer) : Nil
      @reads.select { |_, o| o.same?(offer) }.each_key { |fd| stop_read(fd) }
      @offers.delete(offer.proxy.to_unsafe.address)
      offer.proxy.destroy unless offer.proxy.destroyed?
    end

    private def drop_mime(offer : Offer) : String?
      offer.mimes.includes?("text/uri-list") ? "text/uri-list" : text_mime(offer)
    end

    private def drag_event(phase : DragPhase, drag : Offer) : DragEvent
      DragEvent.new(phase, @drag_x, @drag_y, drag.mimes.includes?("text/uri-list"), drag.mimes,
        DragAction.new((drag.actions & 7).to_i32))
    end

    private def accept(drag : Offer, mime : String?, actions : DragAction, preferred : DragAction) : Nil
      drag.accepted = mime
      drag.proxy.accept(@drag_serial, mime)
      if drag.proxy.version >= 3
        drag.proxy.set_actions(mime ? actions.value.to_u32 : 0_u32, mime ? preferred.value.to_u32 : 0_u32)
      end
      flush
    end

    def accept_drag(window : Surface, mime : String?, actions : DragAction, preferred : DragAction) : Nil
      return unless (drag = @drag) && @drag_window.same?(window)
      accept(drag, mime, actions, preferred)
    end

    private def drop : Nil
      @dropped = true
      return unless drag = @drag
      @drag = nil
      return discard(drag) unless window = @drag_window
      if window.hold_drops?
        @held_drop.try { |h| discard(h) }
        @held_drop = drag
        @held_window = window
        window.push(DropEvent.new(@drag_x, @drag_y, [] of String, nil, drag.mimes.dup, true))
      else
        take(drag, window, @drag_x, @drag_y)
      end
    end

    # Reads *drag* as files or text and queues the `DropEvent` on *window*.
    private def take(drag : Offer, window : Surface, x : Float64, y : Float64) : Nil
      unless mime = drop_mime(drag)
        discard(drag)
        return
      end
      read(drag, mime) do |bytes|
        drag.proxy.finish if drag.proxy.version >= 3 && drag.accepted
        discard(drag)
        next unless bytes
        text = String.new(bytes)
        if mime == "text/uri-list"
          paths, others = Connection.uri_list(text)
          window.push(DropEvent.new(x, y, paths, others.empty? ? nil : others.join('\n')))
        else
          window.push(DropEvent.new(x, y, [] of String, text))
        end
      end
    end

    private def held(window : Surface) : Offer?
      @held_drop if @held_window.same?(window)
    end

    def read_drop(window : Surface, mime : String, block : Bytes? ->) : Bool
      return false unless drag = held(window)
      read(drag, mime) { |bytes| block.call(bytes) }
      true
    end

    def finish_drop(window : Surface, action : DragAction) : Nil
      return unless drag = held(window)
      @held_drop = nil
      @held_window = nil
      drag.proxy.finish if drag.proxy.version >= 3 && drag.accepted && !action.none?
      discard(drag)
    end

    def take_drop(window : Surface) : Nil
      return unless drag = held(window)
      @held_drop = nil
      @held_window = nil
      take(drag, window, @drag_x, @drag_y)
    end

    # Reads what *offer* holds as *mime* without waiting, calling *block*
    # with it once the source closes its end; nil on failure.
    private def read(offer : Offer, mime : String, &block : Bytes? ->) : Nil
      fds = uninitialized Int32[2]
      if LibC.pipe2(fds, LibSys::O_CLOEXEC | LibSys::O_NONBLOCK) != 0
        block.call(nil)
        return
      end
      offer.proxy.receive(mime, fds[1])
      LibC.close(fds[1])
      flush
      fd = fds[0]
      io = IO::Memory.new
      @reads[fd] = offer
      watch(fd, Ready::Read, ->(_ready : Ready) do
        loop do
          n = LibC.read(fd, @read_buffer.to_unsafe.as(Void*), @read_buffer.size)
          if n > 0
            io.write(@read_buffer[0, n])
          elsif n == 0
            stop_read(fd)
            block.call(io.to_slice)
            break
          else
            break if Errno.value.in?(Errno::EAGAIN, Errno::EINTR)
            stop_read(fd)
            block.call(nil)
            break
          end
        end
        nil
      end)
    end

    private def stop_read(fd : Int32) : Nil
      return unless @reads.delete(fd)
      unwatch(fd)
      LibC.close(fd)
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
