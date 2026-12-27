module Fenestra
  class Connection
    # Turns wayland's keyboard events into fenestra's, and releases held keys
    # when the focus leaves.
    private class KeyboardInput
      getter focus : Surface?
      getter mods = Mods::None

      @held = [] of UInt32

      def initialize
      end

      def forget(window : Surface) : Nil
        return unless @focus.same?(window)
        @focus = nil
        @held.clear
      end

      def event(window : Surface, event : WindowUtil::Window::Event::FocusGained) : Nil
        @focus = window
        @held.clear
        window.push(FocusEvent.new(true))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::FocusLost) : Nil
        @focus = nil
        held = @held
        @held = [] of UInt32
        held.each do |code|
          key = Keyboard.physical(code)
          window.key(KeyEvent.new(key, key, KeyAction::Release, @mods, code))
        end
        window.push(FocusEvent.new(false))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::ModifiersChanged) : Nil
        @mods = mods(event.modifiers)
      end

      def event(window : Surface, event : WindowUtil::Window::Event::KeyPressed) : Nil
        @held << event.code unless @held.includes?(event.code)
        action = event.repeated ? KeyAction::Repeat : KeyAction::Press
        send(window, event, action, printable(event.text))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::KeyReleased) : Nil
        @held.delete(event.code)
        send(window, event, KeyAction::Release, nil)
      end

      private def send(window : Surface, event, action : KeyAction, text : String?) : Nil
        @mods = mods(event.modifiers)
        physical = Keyboard.physical(event.code)
        window.key(KeyEvent.new(key(event.base_keysym) || physical, physical, action, @mods, event.code, event.keysym, text))
      end

      private def key(base : UInt32) : Key?
        return if base == 0
        Keyboard.keysym_key(base) || Keyboard.keysym_key(LibXkb.xkb_keysym_to_lower(base))
      end

      private def printable(text : String?) : String?
        return if text.nil? || text.empty?
        text unless text.each_char.any? { |char| char.ord < 0x20 || char.ord == 0x7f }
      end

      private def mods(from : WindowUtil::Window::Modifiers) : Mods
        mods = Mods::None
        mods |= Mods::Shift if from.shift?
        mods |= Mods::Control if from.ctrl?
        mods |= Mods::Alt if from.alt?
        mods |= Mods::Super if from.super?
        mods |= Mods::Hyper if from.hyper?
        mods |= Mods::Meta if from.meta?
        mods |= Mods::CapsLock if from.caps_lock?
        mods |= Mods::NumLock if from.num_lock?
        mods
      end
    end
  end
end
