module Fenestra
  class Connection
    # The seat's pointer: focus, position, buttons and click counts,
    # scrolling, the cursor, pointer lock and relative motion.
    private class PointerInput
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

      getter focus : Surface?
      # Buttons whose presses were reported.
      getter buttons = MouseButtons::None
      # The serial of the latest button press.
      getter button_serial = 0_u32
      @proxy : Wayland::WlPointer?
      @enter_serial = 0_u32
      @x = 0.0
      @y = 0.0
      # The click counts of the presses of `#buttons`.
      @counts = StaticArray(Int32, 8).new(0)
      # The previous press: button, time in ms, x, y.
      @last_press : {MouseButton, Int64, Float64, Float64} = {MouseButton::Left, Int64::MIN // 2, 0.0, 0.0}
      @clock = EventClock.new
      @scroll = ScrollFrame.new
      @cursor : CursorTheme
      @relative : Wayland::ZwpRelativePointerV1?

      def initialize(@connection : Connection, compositor : Wayland::WlCompositor, shm : Wayland::WlShm,
                     shapes : Wayland::WpCursorShapeManagerV1?,
                     @relative_manager : Wayland::ZwpRelativePointerManagerV1?,
                     @constraints : Wayland::ZwpPointerConstraintsV1?)
        @cursor = CursorTheme.new(compositor, shm, shapes)
      end

      # Binds or drops the pointer of *seat* as the seat gains or loses
      # one; a new pointer applies the constraints of *windows*.
      def capabilities(seat : Wayland::WlSeat, present : Bool, windows : Enumerable(Surface)) : Nil
        if present && @proxy.nil?
          pointer = seat.get_pointer
          pointer.on_event { |opcode, args| event(opcode, args) }
          @proxy = pointer
          @cursor.attach(pointer)
          windows.each { |window| constrain(window) }
        elsif !present && (pointer = @proxy)
          @relative.try &.destroy
          @relative = nil
          @cursor.detach
          pointer.version >= 3 ? pointer.release : pointer.destroy
          @proxy = nil
          @focus = nil
        end
      end

      def forget(window : Surface) : Nil
        @focus = nil if @focus.same?(window)
      end

      # Shows *window*'s cursor when the pointer is over it.
      def apply_cursor(window : Surface) : Nil
        return unless @focus.same?(window) && (pointer = @proxy)
        @cursor.show(pointer, @enter_serial, window)
      end

      # Locks or confines the pointer to *window* as it asks, and starts
      # relative motion when it wants it.
      def constrain(window : Surface) : Nil
        return unless pointer = @proxy
        relative_motion(pointer) if window.relative_motion? || window.pointer_lock?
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

      private def relative_motion(pointer : Wayland::WlPointer) : Nil
        return unless @relative.nil? && (manager = @relative_manager)
        relative = manager.get_relative_pointer(pointer)
        relative.on_event do |opcode, args|
          if opcode == Wayland::ZwpRelativePointerV1::ON_RELATIVE_MOTION && (focus = @focus) &&
             (focus.relative_motion? || focus.pointer_lock?)
            focus.push(RelativeMotionEvent.new(Wayland.fixed(args[2].i), Wayland.fixed(args[3].i),
              Wayland.fixed(args[4].i), Wayland.fixed(args[5].i)))
          end
        end
        @relative = relative
      end

      # ameba:disable Metrics/CyclomaticComplexity
      private def event(opcode : UInt32, args : Wayland::Args) : Nil
        case opcode
        when Wayland::WlPointer::ON_ENTER
          enter(args[0].u, args[1].o, Wayland.fixed(args[2].i), Wayland.fixed(args[3].i))
        when Wayland::WlPointer::ON_LEAVE
          leave
        when Wayland::WlPointer::ON_MOTION
          motion(@clock.at(args[0].u), Wayland.fixed(args[1].i), Wayland.fixed(args[2].i))
        when Wayland::WlPointer::ON_BUTTON
          @connection.serial = args[0].u
          button(args[0].u, @clock.at(args[1].u), args[2].u, args[3].u == Wayland::WlPointer::ButtonState::PRESSED)
        when Wayland::WlPointer::ON_AXIS
          @scroll.axis(@clock.at(args[0].u), args[1].u, Wayland.fixed(args[2].i))
          flush_scroll if legacy?
        when Wayland::WlPointer::ON_AXIS_SOURCE
          @scroll.source = args[0].u
        when Wayland::WlPointer::ON_AXIS_STOP
          @scroll.stop(@clock.at(args[0].u))
        when Wayland::WlPointer::ON_AXIS_DISCRETE
          # Superseded by value120 from version 8 on.
          @scroll.discrete(args[0].u, args[1].i * 120.0) if @proxy.try(&.version.< 8)
        when Wayland::WlPointer::ON_AXIS_VALUE120
          @scroll.discrete(args[0].u, args[1].i.to_f)
        when Wayland::WlPointer::ON_AXIS_RELATIVE_DIRECTION
          @scroll.invert if args[1].u == Wayland::WlPointer::AxisRelativeDirection::INVERTED
        when Wayland::WlPointer::ON_FRAME
          flush_scroll
        end
      end

      private def enter(serial : UInt32, surface : Void*, x : Float64, y : Float64) : Nil
        @enter_serial = serial
        @focus = focus = @connection.window(surface)
        @x = x
        @y = y
        @buttons = MouseButtons::None
        return unless focus
        focus.push(MouseEnterEvent.new(@clock.next_serial, @x, @y, @buttons, mods, @clock.now))
        apply_cursor(focus)
      end

      private def leave : Nil
        flush_scroll
        if focus = @focus
          @scroll.cancel(@clock.now) { |*scroll| push_scroll(focus, *scroll) }
          # The pointer was taken away with buttons held: release them.
          8.times do |i|
            button = MouseButton.new(i + 1)
            next unless @buttons.includes?(button)
            @buttons &= ~button.flag
            focus.push(MouseReleaseEvent.new(@clock.next_serial, @x, @y, @buttons, mods, @clock.now, button, @counts[i]))
          end
          focus.push(MouseLeaveEvent.new(@clock.next_serial, @x, @y, @buttons, mods, @clock.now))
        end
        @buttons = MouseButtons::None
        @focus = nil
      end

      private def motion(time : Time::Span, x : Float64, y : Float64) : Nil
        return if x == @x && y == @y
        @x = x
        @y = y
        @focus.try &.push(MouseMotionEvent.new(@clock.next_serial, x, y, @buttons, mods, time))
      end

      private def button(serial : UInt32, time : Time::Span, code : UInt32, pressed : Bool) : Nil
        return unless (focus = @focus) && (button = BUTTONS[code.to_i]?)
        index = button.value - 1
        if pressed
          return if @buttons.includes?(button)
          @button_serial = serial
          @buttons |= button.flag
          @counts[index] = count(button)
          focus.push(MousePressEvent.new(@clock.next_serial, @x, @y, @buttons, mods, time, button, @counts[index]))
        else
          return unless @buttons.includes?(button)
          @buttons &= ~button.flag
          focus.push(MouseReleaseEvent.new(@clock.next_serial, @x, @y, @buttons, mods, time, button, @counts[index]))
        end
      end

      private def flush_scroll : Nil
        if focus = @focus
          @scroll.flush(@clock, legacy?) { |*scroll| push_scroll(focus, *scroll) }
        else
          @scroll.clear
        end
      end

      private def push_scroll(focus : Surface, dx : Float64, dy : Float64, unit : ScrollUnit, source : ScrollSource,
                              phase : ScrollPhase, time : Time::Span, inverted : Bool) : Nil
        focus.push(ScrollEvent.new(@clock.next_serial, @x, @y, @buttons, mods, time, dx, dy, unit,
          source, phase, false, inverted))
      end

      # Pointers before version 5 send no frames: each axis event is a scroll.
      private def legacy? : Bool
        @proxy.try(&.version.< 5) || false
      end

      private def mods : Mods
        @connection.mods
      end

      # Returns the click count of a press of *button* now, continuing the
      # previous press's count when close to it in time and place.
      private def count(button : MouseButton) : Int32
        last, at, x, y = @last_press
        near = Math.hypot(@x - x, @y - y) <= CLICK_DISTANCE
        previous = @counts[last.value - 1]
        now = @clock.ms
        @last_press = {button, now, @x, @y}
        last == button && now - at <= CLICK_MS && near ? previous + 1 : 1
      end
    end
  end
end
