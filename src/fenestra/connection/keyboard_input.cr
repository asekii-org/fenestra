module Fenestra
  class Connection
    # The seat's keyboard: keymap, focus, held keys and key repeat.
    private class KeyboardInput
      getter keys = Keyboard.new
      @proxy : Wayland::WlKeyboard?
      @focus : Surface?
      @held = [] of UInt32
      @repeat_rate = 25
      @repeat_delay = 600
      @repeat_code : UInt32?
      @repeat_at = 0.0

      def initialize(@connection : Connection)
      end

      # Binds or drops the keyboard of *seat* as the seat gains or loses one.
      def capabilities(seat : Wayland::WlSeat, present : Bool) : Nil
        if present && @proxy.nil?
          keyboard = seat.get_keyboard
          keyboard.on_event { |opcode, args| event(opcode, args) }
          @proxy = keyboard
        elsif !present && (keyboard = @proxy)
          keyboard.version >= 3 ? keyboard.release : keyboard.destroy
          @proxy = nil
          @focus = nil
          @repeat_code = nil
        end
      end

      def forget(window : Surface) : Nil
        return unless @focus.same?(window)
        @focus = nil
        @repeat_code = nil
      end

      # Milliseconds until the next key repeat is due; nil when no key repeats.
      def repeat_wait : Int32?
        Math.max(0, (@repeat_at - Fenestra.now_ms).ceil.to_i) if @repeat_code
      end

      def repeat : Nil
        return unless (code = @repeat_code) && (focus = @focus)
        now = Fenestra.now_ms
        return if now < @repeat_at
        focus.key(@keys.event(code, KeyAction::Repeat))
        interval = 1000.0 / @repeat_rate
        @repeat_at += interval
        # Behind after a stall: resume the rhythm from now instead of bursting.
        @repeat_at = now + interval if @repeat_at < now
      end

      private def event(opcode : UInt32, args : Wayland::Args) : Nil
        case opcode
        when Wayland::WlKeyboard::ON_KEYMAP
          keymap(args[0].u, args[1].h, args[2].u)
        when Wayland::WlKeyboard::ON_ENTER
          @connection.serial = args[0].u
          @focus = focus = @connection.window(args[1].o)
          focus.try &.push(FocusEvent.new(true))
        when Wayland::WlKeyboard::ON_LEAVE
          if focus = @focus
            @held.each { |code| focus.key(@keys.event(code, KeyAction::Release)) }
            focus.push(FocusEvent.new(false))
          end
          @held.clear
          @repeat_code = nil
          @focus = nil
        when Wayland::WlKeyboard::ON_KEY
          @connection.serial = args[0].u
          key(args[2].u, args[3].u)
        when Wayland::WlKeyboard::ON_MODIFIERS
          @keys.modifiers(args[1].u, args[2].u, args[3].u, args[4].u)
        when Wayland::WlKeyboard::ON_REPEAT_INFO
          @repeat_rate = args[0].i
          @repeat_delay = args[1].i
          @repeat_code = nil if @repeat_rate <= 0
        end
      end

      private def keymap(format : UInt32, fd : Int32, size : UInt32) : Nil
        if format == Wayland::WlKeyboard::KeymapFormat::XKB_V1
          data = LibC.mmap(Pointer(Void).null, size, LibSys::PROT_READ, LibSys::MAP_PRIVATE, fd, 0)
          unless data.address == UInt64::MAX
            @keys.keymap = String.new(data.as(UInt8*))
            LibC.munmap(data, size)
          end
        end
      ensure
        LibC.close(fd)
      end

      private def key(code : UInt32, state : UInt32) : Nil
        case state
        when Wayland::WlKeyboard::KeyState::PRESSED
          @held << code unless @held.includes?(code)
          @focus.try &.key(@keys.event(code, KeyAction::Press))
          if @repeat_rate > 0 && @keys.repeats?(code)
            @repeat_code = code
            @repeat_at = Fenestra.now_ms + @repeat_delay
          end
        when Wayland::WlKeyboard::KeyState::RELEASED
          @held.delete(code)
          @repeat_code = nil if @repeat_code == code
          @focus.try &.key(@keys.event(code, KeyAction::Release))
        else
          # Version 10 compositors may repeat keys themselves.
          @focus.try &.key(@keys.event(code, KeyAction::Repeat))
        end
      end
    end
  end
end
