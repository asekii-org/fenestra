module Fenestra
  class Connection
    # Turns wayland's scroll events into phases and units.
    private class ScrollFrame
      # Units of one wheel notch.
      NOTCH = 120.0

      @gesture = false

      # Yields what *event* scrolls: the distances, unit, source, phase, time
      # and whether the direction is inverted.
      def event(event : WindowUtil::Window::Event::Scrolled, time : Time::Span, &) : Nil
        source = source(event.source)
        if event.steps_x != 0 || event.steps_y != 0
          source = ScrollSource::Wheel if source.unknown?
          yield event.steps_x * NOTCH, event.steps_y * NOTCH, ScrollUnit::Wheel, source, ScrollPhase::None, time, event.inverted
          return
        end

        moved = event.dx != 0 || event.dy != 0
        if source.wheel? || source.wheel_tilt?
          yield event.dx, event.dy, ScrollUnit::Pixels, source, ScrollPhase::None, time, event.inverted if moved
          return
        end

        if moved
          phase = @gesture ? ScrollPhase::Continued : ScrollPhase::Began
          @gesture = true
          yield event.dx, event.dy, ScrollUnit::Pixels, source, phase, time, event.inverted
        end
        if event.stopped && @gesture
          @gesture = false
          yield 0.0, 0.0, ScrollUnit::Pixels, source, ScrollPhase::Ended, time, event.inverted
        end
      end

      # Yields the end of a gesture that was cut off, if one runs.
      def cancel(time : Time::Span, &) : Nil
        return unless @gesture
        @gesture = false
        yield 0.0, 0.0, ScrollUnit::Pixels, ScrollSource::Finger, ScrollPhase::Cancelled, time, false
      end

      private def source(source : WindowUtil::Window::ScrollSource) : ScrollSource
        case source
        in .wheel?      then ScrollSource::Wheel
        in .finger?     then ScrollSource::Finger
        in .continuous? then ScrollSource::Continuous
        in .wheel_tilt? then ScrollSource::WheelTilt
        in .unknown?    then ScrollSource::Unknown
        end
      end
    end
  end
end
