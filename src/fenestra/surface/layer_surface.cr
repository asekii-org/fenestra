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
  # bar = Fenestra::LayerSurface.panel(:top, 32)
  # ```
  #
  # `.panel`, `.wallpaper` and `.overlay` open the common kinds; `.new` takes
  # every option.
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
      !Connection.instance.app.layer_shell.nil?
    end

    # Opens a panel along one *edge* of the screen, as long as that edge and
    # *thickness* logical pixels deep.
    #
    # A *reserve* panel keeps its space free of windows; otherwise windows
    # can lie under it. Raises `ArgumentError` unless *edge* is a single edge
    # and *thickness* is positive, and `Error` when the compositor does not
    # support layer surfaces.
    #
    # ```
    # bar = Fenestra::LayerSurface.panel(:top, 32)
    # dock = Fenestra::LayerSurface.panel(:left, 64, reserve: false, keyboard: :on_demand)
    # ```
    def self.panel(edge : Edges, thickness : Int32, *, reserve : Bool = true, layer : Layer = Layer::Top,
                   margin : {Int32, Int32, Int32, Int32} = {0, 0, 0, 0}, keyboard : Keyboard = Keyboard::None,
                   output : Output? = nil, namespace : String = "panel") : self
      raise ArgumentError.new("Panel thickness must be positive, got #{thickness}") unless thickness > 0
      width, height, across = case edge
                              when Edges::Top, Edges::Bottom then {0, thickness, Edges::Left | Edges::Right}
                              when Edges::Left, Edges::Right then {thickness, 0, Edges::Top | Edges::Bottom}
                              else                                raise ArgumentError.new("A panel needs a single edge, got #{edge}")
                              end
      new(width, height, layer: layer, anchor: edge | across, exclusive_zone: reserve ? thickness : 0,
        margin: margin, keyboard: keyboard, output: output, namespace: namespace)
    end

    # Opens a wallpaper: a surface behind all windows that covers the whole
    # of *output*, or of the screen the compositor picks when nil. Raises
    # `Error` when the compositor does not support layer surfaces.
    def self.wallpaper(output : Output? = nil, *, namespace : String = "wallpaper") : self
      new(0, 0, layer: Layer::Background, anchor: Edges::All, exclusive_zone: -1, output: output, namespace: namespace)
    end

    # Opens a surface *width* x *height* logical pixels above all windows,
    # such as a launcher, a notification or an on-screen display.
    #
    # It is centered, or stuck to the edges *anchor* names. Raises `Error`
    # when the compositor does not support layer surfaces.
    def self.overlay(width : Int32, height : Int32, *, anchor : Edges = Edges::None,
                     margin : {Int32, Int32, Int32, Int32} = {0, 0, 0, 0}, keyboard : Keyboard = Keyboard::None,
                     output : Output? = nil, namespace : String = "overlay") : self
      new(width, height, layer: Layer::Overlay, anchor: anchor, margin: margin, keyboard: keyboard,
        output: output, namespace: namespace)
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
      raise Error.new("The compositor does not support layer surfaces") unless @connection.app.layer_shell
      check_size(width, height)
      if width == 0 && !(@anchor.left? && @anchor.right?)
        raise ArgumentError.new("A width of 0 needs the surface anchored left and right")
      end
      if height == 0 && !(@anchor.top? && @anchor.bottom?)
        raise ArgumentError.new("A height of 0 needs the surface anchored top and bottom")
      end
      @asked = {width, height}
      open(WindowUtil::Window::Role::Layer.new(level(@layer), anchors: sides(@anchor), margins: margins(@margin),
        exclusive: @exclusive_zone, keyboard: interactivity(@keyboard), namespace: namespace,
        output: @output.try(&.native)))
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
      @drawn = false
      @shown_size = nil
      native.hide
      @connection.flush
    end

    # Puts a surface `#hide` took off the screen back, waiting for the
    # compositor to configure it again; a `ResizeEvent` follows, after
    # which the next frame shows.
    def show : Nil
      return if !@unmapped || closed?
      @unmapped = false
      @configured = false
      native.show
      until native.configured? || closed?
        @connection.roundtrip
      end
      resized_now if !closed? && !@configured && configure_size(native.width, native.height)
    end

    # Asks for a new size in logical pixels; 0 stretches between anchored
    # edges. A `ResizeEvent` follows when the size changes.
    def resize(width : Int32, height : Int32) : Nil
      check_size(width, height)
      @asked = {width, height}
      native.resize({width, 1}.max, {height, 1}.max)
    end

    # Moves the surface to *layer*. Raises `Error` when the compositor
    # cannot move layer surfaces between layers.
    def layer=(layer : Layer) : Layer
      unless native.adjust_layer(level: level(layer))
        raise Error.new("The compositor cannot change the layer of a layer surface")
      end
      @layer = layer
    end

    # Sets the screen edges the surface sticks to.
    def anchor=(anchor : Edges) : Edges
      native.adjust_layer(anchors: sides(anchor))
      @anchor = anchor
    end

    # Sets how many logical pixels along the anchored edge stay free of
    # windows (see `.new`).
    def exclusive_zone=(zone : Int32) : Int32
      native.adjust_layer(exclusive: zone)
      @exclusive_zone = zone
    end

    # Sets the margins, `{top, right, bottom, left}` in logical pixels.
    def margin=(margin : {Int32, Int32, Int32, Int32}) : {Int32, Int32, Int32, Int32}
      native.adjust_layer(margins: margins(margin))
      @margin = margin
    end

    # Sets whether the surface takes keyboard focus.
    def keyboard=(keyboard : Keyboard) : Keyboard
      native.adjust_layer(keyboard: interactivity(keyboard))
      @keyboard = keyboard
    end

    protected def output_removed(output : Output) : Nil
      @output = nil if @output.same?(output)
      super
    end

    protected def destroy_role : Nil
    end

    private def check_size(width : Int32, height : Int32) : Nil
      return if width >= 0 && height >= 0
      raise ArgumentError.new("Layer surface size must not be negative, got #{width}x#{height}")
    end

    private def level(layer : Layer) : WindowUtil::Window::Role::Layer::Level
      WindowUtil::Window::Role::Layer::Level.new(layer.value.to_u32)
    end

    private def interactivity(keyboard : Keyboard) : WindowUtil::Window::Role::Layer::Keyboard
      WindowUtil::Window::Role::Layer::Keyboard.new(keyboard.value.to_u32)
    end

    private def sides(edges : Edges) : WindowUtil::Window::Sides
      sides = WindowUtil::Window::Sides::None
      sides |= WindowUtil::Window::Sides::Left if edges.left?
      sides |= WindowUtil::Window::Sides::Right if edges.right?
      sides |= WindowUtil::Window::Sides::Top if edges.top?
      sides |= WindowUtil::Window::Sides::Bottom if edges.bottom?
      sides
    end

    # Wayland's order is left, right, top, bottom; ours is top, right, bottom, left.
    private def margins(margin : {Int32, Int32, Int32, Int32}) : {Int32, Int32, Int32, Int32}
      top, right, bottom, left = margin
      {left, right, top, bottom}
    end
  end
end
