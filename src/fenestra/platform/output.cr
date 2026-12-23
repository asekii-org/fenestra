module Fenestra
  # A monitor the compositor shows surfaces on.
  #
  # `Fenestra.outputs` lists the connected ones and `Surface#outputs`
  # the ones a surface is on. An output's details update as the compositor
  # reports changes; `#connected?` turns false when it is unplugged.
  class Output
    # The connector name, such as `"DP-1"`; empty when the compositor
    # does not report one.
    getter name = ""
    # A human-readable description, such as the monitor's make and model.
    getter description = ""
    getter make = ""
    getter model = ""
    # The left edge in the compositor's logical coordinates.
    getter x = 0
    # The top edge in the compositor's logical coordinates.
    getter y = 0
    # The width in logical pixels.
    getter width = 0
    # The height in logical pixels.
    getter height = 0
    # The width of the current mode in device pixels.
    getter pixel_width = 0
    # The height of the current mode in device pixels.
    getter pixel_height = 0
    # The refresh rate of the current mode in hertz; 0.0 when unknown.
    getter refresh_rate = 0.0
    # The integer scale the compositor suggests for buffers on this output.
    getter scale = 1
    getter? connected = true

    protected getter proxy : Wayland::WlOutput
    protected getter id : UInt32

    @xdg : Wayland::ZxdgOutputV1?
    @logical = false

    protected def initialize(@id : UInt32, @proxy : Wayland::WlOutput, manager : Wayland::ZxdgOutputManagerV1?)
      @proxy.on_event { |opcode, args| output_event(opcode, args) }
      if manager
        xdg = manager.get_xdg_output(@proxy)
        xdg.on_event { |opcode, args| xdg_event(opcode, args) }
        @xdg = xdg
      end
    end

    def inspect(io : IO) : Nil
      io << "#<Fenestra::Output " << @name << ' ' << @width << 'x' << @height << '+' << @x << '+' << @y << '>'
    end

    protected def disconnect : Nil
      @connected = false
      @xdg.try &.destroy
      @proxy.version >= 3 ? @proxy.release : @proxy.destroy
    end

    # ameba:disable Metrics/CyclomaticComplexity
    private def output_event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Wayland::WlOutput::ON_GEOMETRY
        unless @logical
          @x = args[0].i
          @y = args[1].i
        end
        @make = Wayland.string(args, 5) || ""
        @model = Wayland.string(args, 6) || ""
      when Wayland::WlOutput::ON_MODE
        if args[0].u & Wayland::WlOutput::Mode::CURRENT != 0
          @pixel_width = args[1].i
          @pixel_height = args[2].i
          @refresh_rate = args[3].i / 1000.0
        end
      when Wayland::WlOutput::ON_SCALE
        @scale = args[0].i
      when Wayland::WlOutput::ON_NAME
        @name = Wayland.string(args, 0) || ""
      when Wayland::WlOutput::ON_DESCRIPTION
        @description = Wayland.string(args, 0) || ""
      when Wayland::WlOutput::ON_DONE
        unless @logical
          @width = @pixel_width // Math.max(@scale, 1)
          @height = @pixel_height // Math.max(@scale, 1)
        end
      end
    end

    private def xdg_event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Wayland::ZxdgOutputV1::ON_LOGICAL_POSITION
        @logical = true
        @x = args[0].i
        @y = args[1].i
      when Wayland::ZxdgOutputV1::ON_LOGICAL_SIZE
        @logical = true
        @width = args[0].i
        @height = args[1].i
      when Wayland::ZxdgOutputV1::ON_NAME
        @name = Wayland.string(args, 0) || "" if @name.empty?
      when Wayland::ZxdgOutputV1::ON_DESCRIPTION
        @description = Wayland.string(args, 0) || "" if @description.empty?
      end
    end
  end

  # Returns the monitors connected to the compositor.
  def self.outputs : Array(Output)
    Connection.instance.outputs.dup
  end
end
