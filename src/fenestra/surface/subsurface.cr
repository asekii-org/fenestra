require "./surface"

module Fenestra
  # A surface placed inside another surface, its parent, and moved with
  # it: a video or OpenGL view inside a window drawn with `#blit`, or a
  # layer drawn at its own pace.
  #
  # The subsurface sits at `#x`, `#y` relative to its parent, above it,
  # and may extend past the parent's edges. Keyboard events go to the
  # window that has the focus; pointer events over the subsurface come to
  # the subsurface.
  #
  # ```
  # video = Fenestra::Subsurface.new(window, 320, 180, x: 16, y: 40)
  # video.blit(frame, video.pixel_width, video.pixel_height)
  # ```
  #
  # Closing the parent closes its subsurfaces first.
  class Subsurface < Surface
    getter parent : Surface
    # The x position, in logical pixels, relative to the parent.
    getter x : Int32
    # The y position, in logical pixels, relative to the parent.
    getter y : Int32
    # Whether the subsurface's drawing waits for the parent's next frame.
    getter? sync : Bool

    # Places a subsurface *width* x *height* logical pixels at *x*, *y* on
    # *parent*. A *sync* subsurface shows what it draws only when the
    # parent next draws, so both change in the same frame. Raises `Error`
    # when *parent* is closed or the compositor has no subsurfaces.
    def initialize(@parent : Surface, width : Int32, height : Int32, *, @x : Int32 = 0, @y : Int32 = 0,
                   @sync : Bool = false)
      raise ArgumentError.new("Subsurface size must be positive, got #{width}x#{height}") if width <= 0 || height <= 0
      super(width, height, @parent)
      raise Error.new("The compositor has no subsurfaces") unless @connection.app.subcompositor
      open(WindowUtil::Window::Role::Subsurface.new(@parent.native, @x, @y, sync: @sync))
    end

    # Moves the subsurface to *x*, *y* in logical pixels relative to its
    # parent; the move shows with the parent's next frame.
    def position(x : Int32, y : Int32) : Nil
      @x = x
      @y = y
      native.move(x, y)
      @connection.flush
    end

    # Changes the size in logical pixels; a `ResizeEvent` follows.
    def resize(width : Int32, height : Int32) : Nil
      raise ArgumentError.new("Subsurface size must be positive, got #{width}x#{height}") if width <= 0 || height <= 0
      native.resize(width, height)
      resized_now if configure_size(width, height)
    end

    # Stacks the subsurface just above *sibling*, another subsurface of the
    # same parent or the parent itself; shows with the parent's next frame.
    def place_above(sibling : Surface) : Nil
      check_sibling(sibling)
      native.place_above(sibling.native)
      @connection.flush
    end

    # Stacks the subsurface just below *sibling*, another subsurface of the
    # same parent or the parent itself; shows with the parent's next frame.
    def place_below(sibling : Surface) : Nil
      check_sibling(sibling)
      native.place_below(sibling.native)
      @connection.flush
    end

    # Sets whether the subsurface's drawing waits for the parent's next
    # frame (see `.new`).
    def sync=(sync : Bool) : Bool
      native.sync = sync
      @connection.flush
      @sync = sync
    end

    private def check_sibling(sibling : Surface) : Nil
      return if sibling.same?(@parent)
      sibling_subsurface = sibling.is_a?(Subsurface) && sibling.parent.same?(@parent) && !sibling.same?(self)
      raise ArgumentError.new("A subsurface stacks only against its parent or the parent's other subsurfaces") unless sibling_subsurface
      raise Error.new("The sibling subsurface is closed") if sibling.closed?
    end

    protected def destroy_role : Nil
    end
  end
end
