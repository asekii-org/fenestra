module Fenestra
  # A monitor the compositor shows surfaces on.
  #
  # `Fenestra.outputs` lists the connected ones and `Surface#outputs`
  # the ones a surface is on. An output's details update as the compositor
  # reports changes; `#connected?` turns false when it is unplugged.
  class Output
    protected getter native : WindowUtil::Window::Output

    protected def initialize(@native : WindowUtil::Window::Output)
    end

    # The connector name, such as `"DP-1"`; empty when the compositor
    # does not report one.
    def name : String
      @native.name || ""
    end

    # A human-readable description, such as the monitor's make and model.
    def description : String
      @native.description || ""
    end

    def make : String
      @native.make || ""
    end

    def model : String
      @native.model || ""
    end

    # The left edge in the compositor's logical coordinates.
    def x : Int32
      @native.x
    end

    # The top edge in the compositor's logical coordinates.
    def y : Int32
      @native.y
    end

    # The width in logical pixels.
    def width : Int32
      @native.logical_size[0]
    end

    # The height in logical pixels.
    def height : Int32
      @native.logical_size[1]
    end

    # The width of the current mode in device pixels.
    def pixel_width : Int32
      @native.width
    end

    # The height of the current mode in device pixels.
    def pixel_height : Int32
      @native.height
    end

    # The refresh rate of the current mode in hertz; 0.0 when unknown.
    def refresh_rate : Float64
      @native.refresh_rate
    end

    # The integer scale the compositor suggests for buffers on this output.
    def scale : Int32
      @native.scale
    end

    def connected? : Bool
      @native.connected?
    end

    def inspect(io : IO) : Nil
      io << "#<Fenestra::Output " << name << ' ' << width << 'x' << height << '+' << x << '+' << y << '>'
    end
  end

  # Returns the monitors connected to the compositor.
  def self.outputs : Array(Output)
    Connection.instance.outputs.dup
  end
end
