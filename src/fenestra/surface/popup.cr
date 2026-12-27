require "./surface"

module Fenestra
  # A popup surface, such as a menu, a tooltip or a completion list, placed
  # next to a rectangle of its parent: a `Window`, another `Popup` or a
  # `LayerSurface`.
  #
  # The compositor keeps the popup on screen: it slides or flips the popup
  # as *adjust* allows when the requested place would leave the screen.
  # `#x` and `#y` tell where it went. When the compositor dismisses it,
  # such as on a click outside a grabbing popup, `#should_close?` turns
  # true and a `CloseEvent` comes; the program then calls `#close`.
  #
  # ```
  # menu = Fenestra::Popup.menu(window, 160, 200, at: {x, y, 1, 1})
  # tip = Fenestra::Popup.tooltip(window, 120, 24, at: {x, y, width, height})
  # ```
  #
  # `.new` takes every option.
  #
  # Closing the parent closes its popups first.
  class Popup < Surface
    # A point or edge of a rectangle: where a popup anchors on its anchor
    # rectangle, and the direction it grows from there (its gravity).
    enum Anchor : UInt32
      Center
      Top
      Bottom
      Left
      Right
      TopLeft
      BottomLeft
      TopRight
      BottomRight
    end

    # How the compositor may move or shrink a popup that would leave the
    # screen.
    @[Flags]
    enum Adjust : UInt32
      SlideX  =  1
      SlideY  =  2
      FlipX   =  4
      FlipY   =  8
      ResizeX = 16
      ResizeY = 32
    end

    # The x position, in logical pixels, relative to the parent.
    def x : Int32
      native.position[0]
    end

    # The y position, in logical pixels, relative to the parent.
    def y : Int32
      native.position[1]
    end

    getter parent : Window | Popup | LayerSurface

    # Where a popup goes on its parent; builds the positioner for it.
    private struct Placement
      getter anchor_rect : {Int32, Int32, Int32, Int32}
      getter anchor : Anchor
      getter gravity : Anchor
      getter adjust : Adjust
      getter offset : {Int32, Int32}

      def initialize(@anchor_rect, @anchor, @gravity, @adjust, @offset)
      end

      def native : WindowUtil::Window::Placement
        WindowUtil::Window::Placement.new(@anchor_rect, anchor: WindowUtil::Window::Side.new(@anchor.value),
          gravity: WindowUtil::Window::Side.new(@gravity.value), offset: @offset,
          adjust: WindowUtil::Window::Adjustment.new(@adjust.value))
      end
    end

    @placement : Placement

    # The rectangle of the parent, `{x, y, width, height}` in logical
    # pixels, the popup is placed against.
    def anchor_rect : {Int32, Int32, Int32, Int32}
      @placement.anchor_rect
    end

    def anchor : Anchor
      @placement.anchor
    end

    def gravity : Anchor
      @placement.gravity
    end

    def adjust : Adjust
      @placement.adjust
    end

    # The offset, in logical pixels, from the anchor point.
    def offset : {Int32, Int32}
      @placement.offset
    end

    # Opens a menu *width* x *height* logical pixels on *parent*, below the
    # rectangle *at* (`{x, y, width, height}` on the parent).
    #
    # A click elsewhere, *parent* included, dismisses it; open it from the
    # key or mouse press that asks for it. Some compositors keep sending
    # keys to *parent*, so handle them on both. *anchor*, *gravity* and
    # *offset* place it as in `.new`; a submenu opens beside its entry with
    # `anchor: :top_right`. Raises `Error` when *parent* is closed.
    def self.menu(parent : Window | Popup | LayerSurface, width : Int32, height : Int32, *,
                  at : {Int32, Int32, Int32, Int32}, anchor : Anchor = Anchor::BottomLeft,
                  gravity : Anchor = Anchor::BottomRight, offset : {Int32, Int32} = {0, 0}) : self
      new(parent, width, height, anchor_rect: at, anchor: anchor, gravity: gravity, offset: offset, grab: true)
    end

    # Opens a tooltip *width* x *height* logical pixels on *parent*, below
    # the rectangle *at* (`{x, y, width, height}` on the parent).
    #
    # It leaves the keyboard where it is, and a click on *parent* does not
    # dismiss it. *anchor*, *gravity* and *offset* place it as in `.new`.
    # Raises `Error` when *parent* is closed.
    def self.tooltip(parent : Window | Popup | LayerSurface, width : Int32, height : Int32, *,
                     at : {Int32, Int32, Int32, Int32}, anchor : Anchor = Anchor::BottomLeft,
                     gravity : Anchor = Anchor::BottomRight, offset : {Int32, Int32} = {0, 0}) : self
      new(parent, width, height, anchor_rect: at, anchor: anchor, gravity: gravity, offset: offset)
    end

    # Opens a popup *width* x *height* logical pixels on *parent*.
    #
    # The popup's *anchor* point of *anchor_rect* (`{x, y, width, height}`
    # on the parent) plus *offset* is where it starts, growing toward
    # *gravity*. A *grab* popup is dismissed by a click elsewhere, *parent*
    # included; open it from the key or mouse press that asks for it. Some
    # compositors keep sending keys to *parent* meanwhile. Raises `Error`
    # when *parent* is closed.
    def initialize(@parent : Window | Popup | LayerSurface, width : Int32, height : Int32, *,
                   anchor_rect : {Int32, Int32, Int32, Int32} = {0, 0, 1, 1}, anchor : Anchor = Anchor::BottomLeft,
                   gravity : Anchor = Anchor::BottomRight, adjust : Adjust = Adjust::SlideX | Adjust::SlideY | Adjust::FlipY,
                   offset : {Int32, Int32} = {0, 0}, grab : Bool = false)
      raise ArgumentError.new("Popup size must be positive, got #{width}x#{height}") if width <= 0 || height <= 0
      super(width, height, @parent)
      @placement = Placement.new(anchor_rect, anchor, gravity, adjust, offset)
      open(WindowUtil::Window::Role::Popup.new(@parent.native, @placement.native, grab: grab))
    end

    # Moves the popup to a new place on its parent, keeping what is not
    # given; *width* and *height* resize it. A `ResizeEvent` follows when
    # the size changes. Raises `Error` when the compositor cannot move a
    # popup, which then needs closing and opening again.
    def reposition(anchor_rect : {Int32, Int32, Int32, Int32} = self.anchor_rect, *, width : Int32 = @width,
                   height : Int32 = @height, anchor : Anchor = self.anchor, gravity : Anchor = self.gravity,
                   adjust : Adjust = self.adjust, offset : {Int32, Int32} = self.offset) : Nil
      raise Error.new("The compositor cannot move popups") if @connection.app.wm_base.version < 3
      raise ArgumentError.new("Popup size must be positive, got #{width}x#{height}") if width <= 0 || height <= 0
      @placement = Placement.new(anchor_rect, anchor, gravity, adjust, offset)
      native.placement = @placement.native
      native.resize(width, height)
      @connection.flush
    end

    protected def destroy_role : Nil
    end
  end
end
