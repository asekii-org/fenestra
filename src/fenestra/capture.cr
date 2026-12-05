require "./png"
require "./recorder"

module Fenestra
  abstract class Surface
    # The directory screenshots and recordings go to when no path is given.
    property captures : String = "."
    # The key that saves a screenshot; nil turns it off.
    property screenshot_key : Combo? = Combo.new(Key::F12)
    # The key that starts and stops a recording; nil turns it off.
    property record_key : Combo? = Combo.new(Key::F12, Mods::Shift)

    @shots = [] of String
    @recorder : Recorder?
    @last_source : ShmBuffer | Dmabuf | Nil
    @final_shot : String?
    @close_after : Float64?
    @close_at : Float64?
    @swallowed : UInt32?

    # Saves the window's picture as a PNG at *path*: the frame shown last,
    # or for an OpenGL window, the next one swapped.
    def screenshot(path : String = capture_path("png")) : Nil
      if source = @last_source
        frame = read_source(source)
        return save_png(path, *frame) if frame
      end
      @shots << path
    end

    # Starts recording the frames shown into an animated GIF at *path*,
    # ending a recording in progress first.
    def record(path : String = capture_path("gif")) : Nil
      stop
      @recorder = Recorder.new(path, pixel_width, pixel_height)
      STDERR.puts "fenestra: recording #{path}"
    end

    # Ends the recording in progress and writes the GIF out.
    def stop : Nil
      return unless recorder = @recorder
      @recorder = nil
      recorder.finish(now_ms)
      STDERR.puts "fenestra: saved #{recorder.path} (#{recorder.frames} frames)"
    rescue ex
      STDERR.puts "fenestra: cannot write #{recorder.try &.path}: #{ex.message}"
    end

    # Returns whether a recording is in progress.
    def recording? : Bool
      !@recorder.nil?
    end

    # Reads FENESTRA_SCREENSHOT, FENESTRA_RECORD and
    # FENESTRA_CLOSE.
    private def setup_capture : Nil
      @final_shot = ENV["FENESTRA_SCREENSHOT"]?.presence
      if seconds = ENV["FENESTRA_CLOSE"]?.presence
        value = seconds.to_f? || raise ArgumentError.new("FENESTRA_CLOSE must be seconds, got #{seconds.inspect}")
        @close_after = value * 1000.0
      end
      if path = ENV["FENESTRA_RECORD"]?.presence
        record(path)
      end
    end

    # Hands the frame just shown to pending screenshots and the recording.
    private def captured(width : Int32, height : Int32, &read : -> Bytes?) : Nil
      if @close_at.nil? && (after = @close_after)
        @close_at = now_ms + after
      end
      return if @shots.empty? && @recorder.nil? && @final_shot.nil?
      return unless rgba = read.call
      @shots.each { |path| save_png(path, width, height, rgba) }
      @shots.clear
      @last_frame = {width, height, rgba} if @final_shot
      @recorder.try &.add(rgba, width, height, now_ms)
    end

    @last_frame : {Int32, Int32, Bytes}?

    # Returns how long `#wait_events` may wait, at most *left* (-1 for no
    # limit), so the close timer fires.
    private def capture_timeout(left : Int32) : Int32
      return left unless close_at = @close_at
      until_close = (close_at - now_ms).ceil.clamp(0.0, Int32::MAX.to_f).to_i
      left < 0 ? until_close : Math.min(left, until_close)
    end

    private def check_timers : Nil
      if (close_at = @close_at) && now_ms >= close_at
        @close_at = nil
        @close_after = nil
        close_requested
      end
    end

    # Runs the capture keys; returns true when *event* is one, which the
    # window then keeps from the program.
    private def capture_key(event : KeyEvent) : Bool
      if event.action.release?
        return false unless @swallowed == event.code
        @swallowed = nil
        return true
      end
      if @screenshot_key.try &.matches?(event)
        screenshot unless event.action.repeat?
      elsif @record_key.try &.matches?(event)
        (recording? ? stop : record) unless event.action.repeat?
      else
        return false
      end
      @swallowed = event.code
      true
    end

    private def finish_captures : Nil
      if path = @final_shot
        @final_shot = nil
        if frame = @last_frame || @last_source.try { |source| read_source(source) }
          save_png(path, *frame)
        else
          @shots << path
        end
      end
      @shots.each { |path| STDERR.puts "fenestra: no frame for #{path}" }
      @shots.clear
      @last_frame = nil
      stop
    end

    private def read_source(source : ShmBuffer | Dmabuf) : {Int32, Int32, Bytes}?
      case source
      in ShmBuffer
        {source.width, source.height, source.read}
      in Dmabuf
        @connection.egl.read(source).try { |rgba| {source.width, source.height, rgba} }
      end
    end

    private def save_png(path : String, width : Int32, height : Int32, rgba : Bytes) : Nil
      File.write(path, PNG.encode(rgba, width, height))
      STDERR.puts "fenestra: saved #{path}"
    rescue ex
      STDERR.puts "fenestra: cannot write #{path}: #{ex.message}"
    end

    private def capture_path(extension : String) : String
      File.join(@captures, Time.local.to_s("fenestra-%Y%m%d-%H%M%S-%L.#{extension}"))
    end

    private def now_ms : Float64
      Fenestra.now_ms
    end
  end
end
