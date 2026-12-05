module Fenestra
  class Connection
    # The seat's input method: which window takes text, its preedit, and
    # the text it commits.
    private class TextInput
      @focus : Surface?
      @commits = 0_u32
      @preedit = ""
      @pending_preedit : {String, Int32, Int32}?
      @pending_commit : String?

      def initialize(@connection : Connection, @proxy : Wayland::ZwpTextInputV3)
        @proxy.on_event { |opcode, args| event(opcode, args) }
      end

      def forget(window : Surface) : Nil
        @focus = nil if @focus.same?(window)
      end

      # Enables or disables the input method for *window* after it changed
      # what it wants.
      def update(window : Surface) : Nil
        return unless @focus.same?(window)
        if window.text_input?
          @proxy.enable
          @proxy.set_content_type(Wayland::ZwpTextInputV3::ContentHint::NONE, Wayland::ZwpTextInputV3::ContentPurpose::NORMAL)
          x, y, w, h = window.text_cursor
          @proxy.set_cursor_rectangle(x, y, w, h)
        else
          @proxy.disable
        end
        commit
      end

      private def commit : Nil
        @proxy.commit
        @commits &+= 1
      end

      # ameba:disable Metrics/CyclomaticComplexity
      private def event(opcode : UInt32, args : Wayland::Args) : Nil
        case opcode
        when Wayland::ZwpTextInputV3::ON_ENTER
          @focus = @connection.window(args[0].o)
          @focus.try { |w| update(w) if w.text_input? }
        when Wayland::ZwpTextInputV3::ON_LEAVE
          @proxy.disable
          commit
          if (w = @focus) && !@preedit.empty?
            w.push(PreeditEvent.new("", 0, 0))
          end
          @preedit = ""
          @focus = nil
        when Wayland::ZwpTextInputV3::ON_PREEDIT_STRING
          @pending_preedit = {Wayland.string(args, 0) || "", args[1].i, args[2].i}
        when Wayland::ZwpTextInputV3::ON_COMMIT_STRING
          @pending_commit = Wayland.string(args, 0)
        when Wayland::ZwpTextInputV3::ON_DONE
          preedit = @pending_preedit || {"", 0, 0}
          text = @pending_commit
          @pending_preedit = nil
          @pending_commit = nil
          return unless w = @focus
          if preedit[0] != @preedit || !preedit[0].empty?
            w.push(PreeditEvent.new(*preedit))
            @preedit = preedit[0]
          end
          w.push(TextEvent.new(text)) if text && !text.empty?
        end
      end
    end
  end
end
