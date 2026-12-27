module Fenestra
  class Connection
    # What the user copied, or last selected: text and other data that
    # programs exchange.
    private class Selection
      # How long another program may take to hand over its data.
      private READ_LIMIT = 2.seconds

      # What the program itself offered, by MIME type.
      @own = {} of String => Bytes

      # *clipboard* returns wayland's side of the selection, nil without a seat.
      def initialize(@connection : Connection, @clipboard : -> WindowUtil::Window::Clipboard?)
      end

      def supported? : Bool
        !clipboard.nil?
      end

      # Returns the text, nil when there is none.
      def text : String?
        mime = Connection.text_mime(mimes) || return
        read(mime).try { |bytes| String.new(bytes) }
      end

      def mimes : Array(String)
        clipboard = self.clipboard || return [] of String
        clipboard.copied ? @own.keys : clipboard.mime_types.dup
      end

      # Returns the data as *mime*, nil when it is not offered or does not
      # arrive in time.
      def read(mime : String) : Bytes?
        clipboard = self.clipboard || return
        # The program can't answer its own request while it waits here.
        return @own[mime]? if clipboard.copied

        result = nil
        done = false
        return unless clipboard.read(mime) { |bytes| result = bytes; done = true }
        @connection.wait_until(READ_LIMIT) { done }
        result
      end

      def offer(data : Hash(String, Bytes)) : Nil
        clipboard = self.clipboard || return
        payload = WindowUtil::Window::Payload.new
        data.each { |mime, bytes| payload.add(mime, bytes) }
        return unless clipboard.copy(payload)
        @own = data.dup
        @connection.flush
      end

      private def clipboard : WindowUtil::Window::Clipboard?
        @clipboard.call.try { |clipboard| clipboard if clipboard.supported? }
      end
    end
  end
end
