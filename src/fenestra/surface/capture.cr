require "../capture/png"
require "../capture/recorder"

module Fenestra
  abstract class Surface
    # Screenshots, recordings and the close timer of one surface.
    private class Capture
      property dir : String = "."
      property screenshot_key : Combo? = Combo.new(Key::F12)
      property record_key : Combo? = Combo.new(Key::F12, Mods::Shift)
      @shots = [] of String
      @recorder : Recorder?
      @last_source : ShmBuffer | Dmabuf?
      @last_frame : {Int32, Int32, Bytes}?
      @final_shot : String?
      @close_after : Float64?
      @close_at : Float64?
      @swallowed : UInt32?

      def initialize(@connection : Connection)
      end

      # Saves the frame shown last at *path*, or the next one when there
      # is none to read back.
      def screenshot(path : String) : Nil
        if source = @last_source
          frame = read_source(source)
          return save_png(path, *frame) if frame
        end
        @shots << path
      end

      def record(path : String, width : Int32, height : Int32) : Nil
        stop
        @recorder = Recorder.new(path, width, height)
        STDERR.puts "fenestra: recording #{path}"
      end

      def stop : Nil
        return unless recorder = @recorder
        @recorder = nil
        recorder.finish(now_ms)
        STDERR.puts "fenestra: saved #{recorder.path} (#{recorder.frames} frames)"
      rescue ex
        STDERR.puts "fenestra: cannot write #{recorder.try &.path}: #{ex.message}"
      end

      def recording? : Bool
        !@recorder.nil?
      end

      # Reads FENESTRA_SCREENSHOT, FENESTRA_RECORD and FENESTRA_CLOSE.
      def setup(width : Int32, height : Int32) : Nil
        @final_shot = ENV["FENESTRA_SCREENSHOT"]?.presence
        if seconds = ENV["FENESTRA_CLOSE"]?.presence
          value = seconds.to_f? || raise ArgumentError.new("FENESTRA_CLOSE must be seconds, got #{seconds.inspect}")
          @close_after = value * 1000.0
        end
        if path = ENV["FENESTRA_RECORD"]?.presence
          record(path, width, height)
        end
      end

      # Hands the frame just shown, from *source* (nil for OpenGL), to
      # pending screenshots and the recording; *read* reads its pixels.
      def shown(source : ShmBuffer | Dmabuf?, width : Int32, height : Int32, &read : -> Bytes?) : Nil
        @last_source = source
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

      # Returns how long a wait may last, at most *left* (-1 for no
      # limit), so the close timer fires.
      def timeout(left : Int32) : Int32
        return left unless close_at = @close_at
        until_close = (close_at - now_ms).ceil.clamp(0.0, Int32::MAX.to_f).to_i
        left < 0 ? until_close : Math.min(left, until_close)
      end

      # Returns true once when the close timer has fired.
      def close_due? : Bool
        return false unless (close_at = @close_at) && now_ms >= close_at
        @close_at = nil
        @close_after = nil
        true
      end

      # Runs the capture keys; returns true when *event* is one, which the
      # window then keeps from the program.
      def key(event : KeyEvent, width : Int32, height : Int32) : Bool
        if event.action.release?
          return false unless @swallowed == event.code
          @swallowed = nil
          return true
        end
        if @screenshot_key.try &.matches?(event)
          screenshot(path("png")) unless event.action.repeat?
        elsif @record_key.try &.matches?(event)
          (recording? ? stop : record(path("gif"), width, height)) unless event.action.repeat?
        else
          return false
        end
        @swallowed = event.code
        true
      end

      def finish : Nil
        if path = @final_shot
          @final_shot = nil
          if frame = @last_frame || @last_source.try { |source| read_source(source) }
            save_png(path, *frame)
          else
            @shots << path
          end
        end
        @shots.each { |shot| STDERR.puts "fenestra: no frame for #{shot}" }
        @shots.clear
        @last_frame = nil
        stop
      end

      # Returns a new timestamped path in `#dir`.
      def path(extension : String) : String
        File.join(@dir, Time.local.to_s("fenestra-%Y%m%d-%H%M%S-%L.#{extension}"))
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

      private def now_ms : Float64
        Fenestra.now_ms
      end
    end
  end
end
