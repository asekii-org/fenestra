module Fenestra
  class Connection
    # The pointer: focus, position, buttons, click counts and scrolling.
    private class PointerInput
      # Presses within this many milliseconds of the previous one continue
      # its click count ...
      private CLICK_MS = 400
      # ... when within this many logical pixels of it.
      private CLICK_DISTANCE = 4.0

      getter focus : Surface?
      # Buttons whose presses were reported.
      getter buttons = MouseButtons::None
      @x = 0.0
      @y = 0.0
      # The click counts of the presses of `#buttons`.
      @counts = StaticArray(Int32, 8).new(0)
      # The previous press: button, time in ms, x, y.
      @last_press : {MouseButton, Int64, Float64, Float64} = {MouseButton::Left, Int64::MIN // 2, 0.0, 0.0}
      @clock = EventClock.new
      @scroll = ScrollFrame.new

      def initialize(@connection : Connection)
      end

      def forget(window : Surface) : Nil
        @focus = nil if @focus.same?(window)
      end

      def event(window : Surface, event : WindowUtil::Window::Event::PointerEntered) : Nil
        @focus = window
        @x = event.x
        @y = event.y
        @buttons = MouseButtons::None
        window.push(MouseEnterEvent.new(@clock.next_serial, @x, @y, @buttons, mods, @clock.now))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::PointerLeft) : Nil
        return unless @focus.same?(window)
        @scroll.cancel(@clock.now) { |*scroll| push_scroll(window, *scroll) }
        # The pointer was taken away with buttons held: release them.
        8.times do |i|
          button = MouseButton.new(i + 1)
          next unless @buttons.includes?(button)
          @buttons &= ~button.flag
          window.push(MouseReleaseEvent.new(@clock.next_serial, @x, @y, @buttons, mods, @clock.now, button, @counts[i]))
        end
        window.push(MouseLeaveEvent.new(@clock.next_serial, @x, @y, @buttons, mods, @clock.now))
        @focus = nil
      end

      def event(window : Surface, event : WindowUtil::Window::Event::PointerMoved) : Nil
        time = @clock.at(event.time)
        return if !@focus.same?(window) || (event.x == @x && event.y == @y)
        @x = event.x
        @y = event.y
        window.push(MouseMotionEvent.new(@clock.next_serial, @x, @y, @buttons, mods, time))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::ButtonPressed) : Nil
        time = @clock.at(event.time)
        return unless @focus.same?(window) && (button = button(event.button))
        return if @buttons.includes?(button)
        index = button.value - 1
        @buttons |= button.flag
        @counts[index] = count(button)
        window.push(MousePressEvent.new(@clock.next_serial, @x, @y, @buttons, mods, time, button, @counts[index]))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::ButtonReleased) : Nil
        time = @clock.at(event.time)
        return unless @focus.same?(window) && (button = button(event.button))
        return unless @buttons.includes?(button)
        @buttons &= ~button.flag
        window.push(MouseReleaseEvent.new(@clock.next_serial, @x, @y, @buttons, mods, time, button, @counts[button.value - 1]))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::Scrolled) : Nil
        time = @clock.at(event.time)
        return unless @focus.same?(window)
        @scroll.event(event, time) { |*scroll| push_scroll(window, *scroll) }
      end

      def event(window : Surface, event : WindowUtil::Window::Event::RelativeMotion) : Nil
        return unless window.relative_motion? || window.pointer_lock?
        window.push(RelativeMotionEvent.new(event.dx, event.dy, event.raw_dx, event.raw_dy))
      end

      private def push_scroll(window : Surface, dx : Float64, dy : Float64, unit : ScrollUnit, source : ScrollSource,
                              phase : ScrollPhase, time : Time::Span, inverted : Bool) : Nil
        window.push(ScrollEvent.new(@clock.next_serial, @x, @y, @buttons, mods, time, dx, dy, unit,
          source, phase, false, inverted))
      end

      private def mods : Mods
        @connection.mods
      end

      # Returns the button of a Linux button code from BTN_LEFT on, as kitty
      # numbers them.
      private def button(code : WindowUtil::Window::MouseButton) : MouseButton?
        case code.value
        when 0x110 then MouseButton::Left
        when 0x111 then MouseButton::Right
        when 0x112 then MouseButton::Middle
        when 0x113 then MouseButton::Back
        when 0x114 then MouseButton::Forward
        when 0x115 then MouseButton::Button6
        when 0x116 then MouseButton::Button7
        when 0x117 then MouseButton::Button8
        end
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
