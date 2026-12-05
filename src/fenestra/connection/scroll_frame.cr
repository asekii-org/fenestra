module Fenestra
  class Connection
    # Scroll axes gathered over one pointer frame, and the gesture they
    # continue.
    private class ScrollFrame
      private SOURCES = {
        Wayland::WlPointer::AxisSource::WHEEL      => ScrollSource::Wheel,
        Wayland::WlPointer::AxisSource::FINGER     => ScrollSource::Finger,
        Wayland::WlPointer::AxisSource::CONTINUOUS => ScrollSource::Continuous,
        Wayland::WlPointer::AxisSource::WHEEL_TILT => ScrollSource::WheelTilt,
      }

      @px = {0.0, 0.0}
      @wheel = {0.0, 0.0}
      @discrete = false
      @source : ScrollSource?
      @stop = false
      @inverted = false
      @time : Time::Span?
      @scrolled = false
      @gesture = false

      def axis(time : Time::Span, axis : UInt32, value : Float64) : Nil
        @time = time
        @px = add(@px, axis, value)
        @scrolled = true
      end

      # Adds a wheel step of *value120* 120ths of a click.
      def discrete(axis : UInt32, value120 : Float64) : Nil
        @wheel = add(@wheel, axis, value120)
        @discrete = true
      end

      def source=(code : UInt32)
        @source = SOURCES[code]? || ScrollSource::Unknown
      end

      def stop(time : Time::Span) : Nil
        @time = time
        @stop = true
        @scrolled = true
      end

      def invert : Nil
        @inverted = true
      end

      # Ends a gesture in progress, yielding its cancellation.
      def cancel(time : Time::Span, & : Float64, Float64, ScrollUnit, ScrollSource, ScrollPhase, Time::Span, Bool ->) : Nil
        return unless @gesture
        @gesture = false
        yield 0.0, 0.0, ScrollUnit::Pixels, ScrollSource::Finger, ScrollPhase::Cancelled, time, false
      end

      # Yields the scrolling of the frame, then starts a new one: wheels in
      # 120ths of a click, other devices in pixels as gestures between
      # `axis_stop`s. *legacy* pointers (before version 5) send no frames
      # or gestures.
      # ameba:disable Metrics/CyclomaticComplexity
      def flush(clock : EventClock, legacy : Bool, & : Float64, Float64, ScrollUnit, ScrollSource, ScrollPhase, Time::Span, Bool ->) : Nil
        if @scrolled
          time = @time || clock.now
          wheel = @discrete || @source.try { |s| s.wheel? || s.wheel_tilt? }
          source = @source || (@discrete ? ScrollSource::Wheel : ScrollSource::Unknown)
          if wheel && @discrete
            dx, dy = @wheel
            yield dx, dy, ScrollUnit::Wheel, source, ScrollPhase::None, time, @inverted unless dx == 0 && dy == 0
          else
            dx, dy = @px
            if wheel || legacy
              yield dx, dy, ScrollUnit::Pixels, source, ScrollPhase::None, time, @inverted unless dx == 0 && dy == 0
            else
              unless dx == 0 && dy == 0
                phase = @gesture ? ScrollPhase::Continued : ScrollPhase::Began
                @gesture = true
                yield dx, dy, ScrollUnit::Pixels, source, phase, time, @inverted
              end
              if @stop && @gesture
                @gesture = false
                yield 0.0, 0.0, ScrollUnit::Pixels, source, ScrollPhase::Ended, time, @inverted
              end
            end
          end
        end
        clear
      end

      # Drops the frame unreported.
      def clear : Nil
        @scrolled = false
        @px = {0.0, 0.0}
        @wheel = {0.0, 0.0}
        @discrete = false
        @source = nil
        @stop = false
        @inverted = false
        @time = nil
      end

      private def add(sums : {Float64, Float64}, axis : UInt32, value : Float64) : {Float64, Float64}
        if axis == Wayland::WlPointer::Axis::VERTICAL_SCROLL
          {sums[0], sums[1] + value}
        else
          {sums[0] + value, sums[1]}
        end
      end
    end
  end
end
