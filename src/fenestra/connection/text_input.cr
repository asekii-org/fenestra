module Fenestra
  class Connection
    # The input method: its preedit and the text it commits.
    private class TextInput
      def initialize(@connection : Connection)
      end

      # Enables or disables the input method for *window* after it changed
      # what it wants.
      def update(window : Surface) : Nil
        return unless @connection.app.text_inputs
        window.native.text_input = window.text_input? ? WindowUtil::Window::TextInput.new(*window.text_cursor) : nil
      end

      def event(window : Surface, event : WindowUtil::Window::Event::PreeditChanged) : Nil
        if event.text.empty?
          window.push(PreeditEvent.new("", 0, 0))
        elsif selection = event.selection
          window.push(PreeditEvent.new(event.text, selection.begin, selection.end))
        else
          window.push(PreeditEvent.new(event.text, -1, -1))
        end
      end

      def event(window : Surface, event : WindowUtil::Window::Event::TextCommitted) : Nil
        window.push(TextEvent.new(event.text))
      end
    end
  end
end
