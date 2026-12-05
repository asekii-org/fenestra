module Fenestra
  abstract class Surface
    # Keys, buttons, pointer and modifiers as of the events taken last, for
    # the state lookups.
    private class InputState
      getter? focused = false
      getter buttons = MouseButtons::None
      getter mouse = {0.0, 0.0}
      getter? mouse_inside = false
      getter mods = Mods::None
      @keys_down = Set(Key).new
      @keys_pressed = Set(Key).new
      @keys_released = Set(Key).new
      @buttons_pressed = MouseButtons::None
      @buttons_released = MouseButtons::None

      def take(event : Event) : Nil
        case event
        when KeyEvent
          @mods = event.mods
          case event.action
          when .press?
            @keys_down << event.key
            @keys_pressed << event.key
          when .release?
            @keys_down.delete(event.key)
            @keys_released << event.key
          end
        when MouseEvent
          @mods = event.mods
          @mouse = {event.x, event.y}
          @buttons = event.buttons
          case event
          when MousePressEvent   then @buttons_pressed |= event.button.flag
          when MouseReleaseEvent then @buttons_released |= event.button.flag
          when MouseEnterEvent   then @mouse_inside = true
          when MouseLeaveEvent   then @mouse_inside = false
          end
        when FocusEvent
          @focused = event.focused?
          @mods = Mods::None unless @focused
        end
      end

      # Forgets the presses and releases of the events taken before.
      def clear_edges : Nil
        @keys_pressed.clear
        @keys_released.clear
        @buttons_pressed = MouseButtons::None
        @buttons_released = MouseButtons::None
      end

      def key_down?(key : Key) : Bool
        @keys_down.includes?(key)
      end

      def key_pressed?(key : Key) : Bool
        @keys_pressed.includes?(key)
      end

      def key_released?(key : Key) : Bool
        @keys_released.includes?(key)
      end

      def mouse_down?(button : MouseButton) : Bool
        @buttons.includes?(button)
      end

      def mouse_pressed?(button : MouseButton) : Bool
        @buttons_pressed.includes?(button)
      end

      def mouse_released?(button : MouseButton) : Bool
        @buttons_released.includes?(button)
      end
    end
  end
end
