module Fenestra
  class Connection
    # Times and serials of mouse events: the system's 32-bit milliseconds
    # extended to a clock that never goes back.
    private class EventClock
      @os_ms : Int64? = nil
      @os_raw = 0_u32
      # The latest time reported.
      getter ms = 0_i64
      # The offset of `Fenestra.now_ms` from the system clock, for events
      # without a time.
      @offset = 0.0
      @serial = 0_u32

      # Returns the time of a system event at *ms*.
      def at(ms : UInt32) : Time::Span
        if os = @os_ms
          os += (ms &- @os_raw).to_i32!
        else
          # Events without a time may have come first, on a clock ahead of the
          # system's: go on from there, or time would stand still.
          os = Math.max(ms.to_i64, @ms)
        end
        @os_ms = os
        @os_raw = ms
        @offset = Fenestra.now_ms - os
        advance(os)
      end

      # Returns the time of an event the system gave no time for.
      def now : Time::Span
        advance((Fenestra.now_ms - @offset).to_i64)
      end

      # Returns the next mouse event serial: never 0, wrapping from
      # 2147483647 to 1.
      def next_serial : UInt32
        @serial = @serial >= Int32::MAX ? 1_u32 : @serial + 1
      end

      private def advance(ms : Int64) : Time::Span
        @ms = ms if ms > @ms
        @ms.milliseconds
      end
    end
  end
end
