require "./surface"

module Fenestra
  # A surface on a layer of the desktop, such as a panel, a dock, a
  # wallpaper, a notification or an on-screen display, placed against the
  # edges of a screen instead of being moved by the user.
  #
  # Needs a compositor with layer shell (KDE Plasma, sway, Hyprland,
  # niri, and others; not GNOME): check `.supported?` first.
  #
  # ```
  # bar = Fenestra::LayerSurface.new(0, 32, anchor: :top | :left | :right, exclusive_zone: 32)
  # ```
  #
  # A size of 0 along an axis anchored to both of its edges stretches the
  # surface between them; the `ResizeEvent` after creation tells the size
  # it got. When the compositor closes it, such as when its screen goes
  # away, `#should_close?` turns true and a `CloseEvent` comes.
  class LayerSurface < Surface
    # The layers, from bottom to top; normal windows sit between `Bottom`
    # and `Top`.
    enum Layer : UInt32
      Background
      Bottom
      Top
      Overlay
    end

    # Whether a layer surface takes keyboard focus.
    enum Keyboard : UInt32
      # Never takes the keyboard.
      None
      # Takes the keyboard while shown on the `Top` or `Overlay` layer,
      # keeping it from other surfaces, as a lock screen or launcher does.
      Exclusive
      # Takes the keyboard when clicked, like a window.
      OnDemand
    end

    # Returns true when the compositor supports layer surfaces.
    def self.supported? : Bool
      !Connection.instance.layer_shell.nil?
    end

    getter layer : Layer
    getter anchor : Edges
    getter exclusive_zone : Int32
    # The margins, `{top, right, bottom, left}` in logical pixels, from the
    # anchored edges.
    getter margin : {Int32, Int32, Int32, Int32}
    getter keyboard : Keyboard
    # The screen the surface is on; nil when the compositor picked one.
    getter output : Output?

    protected getter role : Wayland::ZwlrLayerSurfaceV1

    # Opens a layer surface *width* x *height* logical pixels.
    #
    # *anchor* names the screen edges the surface sticks to; an empty
    # *anchor* centers it. *exclusive_zone* keeps that many logical pixels
    # along the anchored edge free of windows, 0 lets windows cover it and
    # -1 ignores the zones of other surfaces. *namespace* names the kind of
    # surface (`"panel"`, `"wallpaper"`) for compositor rules. Shows it on
    # *output*, or the screen the compositor picks when nil. Raises `Error`
    # when the compositor does not support layer surfaces.
    def initialize(width : Int32, height : Int32, *, @layer : Layer = Layer::Top, @anchor : Edges = Edges::None,
                   @exclusive_zone : Int32 = 0, @margin : {Int32, Int32, Int32, Int32} = {0, 0, 0, 0},
                   @keyboard : Keyboard = Keyboard::None, @output : Output? = nil, namespace : String = "")
      super(width, height)
      shell = @connection.layer_shell || raise Error.new("The compositor does not support layer surfaces")
      if width == 0 && !(@anchor.left? && @anchor.right?)
        raise ArgumentError.new("A width of 0 needs the surface anchored left and right")
      end
      if height == 0 && !(@anchor.top? && @anchor.bottom?)
        raise ArgumentError.new("A height of 0 needs the surface anchored top and bottom")
      end
      @asked = {width, height}
      @role = shell.get_layer_surface(@surface, @output.try &.proxy, @layer.value, namespace)
      @role.on_event { |opcode, args| role_event(opcode, args) }
      send_state
      map
    end

    # Returns true while `#hide` keeps the surface off the screen.
    def hidden? : Bool
      @unmapped
    end

    # Takes the surface off the screen until `#show`, keeping its size,
    # layer and anchors; `#blit`, `#present` and `#swap_buffers` show nothing meanwhile.
    # A hidden surface takes no keyboard focus and keeps no exclusive zone.
    def hide : Nil
      return if @unmapped || closed?
      @unmapped = true
      @surface.attach(nil, 0, 0)
      commit_state
    end

    # Puts a surface `#hide` took off the screen back, waiting for the
    # compositor to configure it again; a `ResizeEvent` follows, after
    # which the next frame shows.
    def show : Nil
      return unless @unmapped && !closed?
      @unmapped = false
      @frame_callback.try &.destroy
      @frame_callback = nil
      @configured = false
      # Unmapping returns the role to its state right after
      # get_layer_surface; KWin forgets what was set and sends no
      # configure until it is set again.
      send_state
      @surface.commit
      until @configured || closed?
        @connection.roundtrip
      end
    end

    # Asks for a new size in logical pixels; 0 stretches between anchored
    # edges. A `ResizeEvent` follows when the size changes.
    def resize(width : Int32, height : Int32) : Nil
      raise ArgumentError.new("Layer surface size must not be negative, got #{width}x#{height}") if width < 0 || height < 0
      @role.set_size(width.to_u32, height.to_u32)
      @asked = {width, height}
      commit_state
    end

    # Moves the surface to *layer*. Raises `Error` when the compositor
    # cannot move layer surfaces between layers.
    def layer=(layer : Layer) : Layer
      raise Error.new("The compositor cannot change the layer of a layer surface") if @role.version < 2
      @role.set_layer(layer.value)
      commit_state
      @layer = layer
    end

    # Sets the screen edges the surface sticks to.
    def anchor=(anchor : Edges) : Edges
      @role.set_anchor(anchor.value)
      commit_state
      @anchor = anchor
    end

    # Sets how many logical pixels along the anchored edge stay free of
    # windows (see `.new`).
    def exclusive_zone=(zone : Int32) : Int32
      @role.set_exclusive_zone(zone)
      commit_state
      @exclusive_zone = zone
    end

    # Sets the margins, `{top, right, bottom, left}` in logical pixels.
    def margin=(margin : {Int32, Int32, Int32, Int32}) : {Int32, Int32, Int32, Int32}
      @role.set_margin(*margin)
      commit_state
      @margin = margin
    end

    # Sets whether the surface takes keyboard focus.
    def keyboard=(keyboard : Keyboard) : Keyboard
      @role.set_keyboard_interactivity(keyboard.value)
      commit_state
      @keyboard = keyboard
    end

    private def send_state : Nil
      @role.set_layer(@layer.value) if @role.version >= 2
      @role.set_size(@asked[0].to_u32, @asked[1].to_u32)
      @role.set_anchor(@anchor.value)
      @role.set_exclusive_zone(@exclusive_zone)
      @role.set_margin(*@margin)
      @role.set_keyboard_interactivity(@keyboard.value)
    end

    private def commit_state : Nil
      @surface.commit
      @connection.flush
    end

    protected def output_removed(output : Output) : Nil
      @output = nil if @output.same?(output)
      super
    end

    protected def destroy_role : Nil
      @role.destroy
    end

    private def role_event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Wayland::ZwlrLayerSurfaceV1::ON_CONFIGURE
        @role.ack_configure(args[0].u)
        resized_now if configure_size(args[1].u.to_i, args[2].u.to_i)
      when Wayland::ZwlrLayerSurfaceV1::ON_CLOSED
        close_requested
      end
    end
  end
end
