require "./gif"

module Fenestra
  # :nodoc:
  # Writes frames to a GIF file on its own thread, so encoding does not
  # hold up drawing.
  class Recorder
    getter path : String

    # Returns the frames written; final once `#finish` returned.
    def frames : Int32
      @gif.frames
    end

    @queue = Channel({Bytes, Float64}).new(8)

    # Starts *path*, a GIF of *width* x *height* pixels.
    def initialize(@path : String, @width : Int32, @height : Int32)
      @file = File.new(@path, "w")
      @gif = Gif.new(@file, @width, @height)
      @encoder = Fiber::ExecutionContext::Isolated.new("fenestra gif") { encode }
    end

    # Adds the RGBA frame *rgba* of *width* x *height* pixels shown from
    # *ms*, cut or padded to the GIF's size.
    def add(rgba : Bytes, width : Int32, height : Int32, ms : Float64) : Nil
      rgba = fit(rgba, width, height) unless width == @width && height == @height
      @queue.send({rgba, ms})
    end

    # Ends the GIF at *ms* and closes the file.
    def finish(ms : Float64) : Nil
      @queue.send({Bytes.empty, ms})
      @encoder.wait
    end

    private def encode : Nil
      loop do
        rgba, ms = @queue.receive
        if rgba.empty?
          @gif.finish(ms)
          break
        end
        @gif.add(rgba, ms)
      end
    ensure
      @file.close
    end

    private def fit(rgba : Bytes, width : Int32, height : Int32) : Bytes
      result = Bytes.new(@width * @height * 4)
      w = Math.min(width, @width) * 4
      Math.min(height, @height).times do |y|
        result[y * @width * 4, w].copy_from(rgba[y * width * 4, w])
      end
      result
    end
  end
end
