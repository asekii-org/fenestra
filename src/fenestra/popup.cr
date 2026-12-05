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
  # menu = Fenestra::Popup.new(window, 160, 200, anchor_rect: {x, y, 1, 1}, grab: true)
  # ```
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
    getter x = 0
    # The y position, in logical pixels, relative to the parent.
    getter y = 0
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

      def positioner(wm_base : Wayland::XdgWmBase, parent : Surface, width : Int32, height : Int32) : Wayland::XdgPositioner
        positioner = wm_base.create_positioner
        positioner.set_size(width, height)
        positioner.set_anchor_rect(*@anchor_rect)
        positioner.set_anchor(@anchor.value)
        positioner.set_gravity(@gravity.value)
        positioner.set_constraint_adjustment(@adjust.value)
        positioner.set_offset(*@offset)
        if positioner.version >= 3
          positioner.set_reactive
          positioner.set_parent_size(parent.width, parent.height)
        end
        positioner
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

    protected getter xdg : Wayland::XdgSurface

    @popup : Wayland::XdgPopup
    @pending = {0, 0, 0, 0}
    @reposition_token = 0_u32

    # Opens a popup *width* x *height* logical pixels on *parent*.
    #
    # The popup's *anchor* point of *anchor_rect* (`{x, y, width, height}`
    # on the parent) plus *offset* is where it starts, growing toward
    # *gravity*. A *grab* popup takes the keyboard and is dismissed by a
    # click elsewhere; open it from the key or mouse press that asks for it.
    # Raises `Error` when *parent* is closed.
    def initialize(@parent : Window | Popup | LayerSurface, width : Int32, height : Int32, *,
                   anchor_rect : {Int32, Int32, Int32, Int32} = {0, 0, 1, 1}, anchor : Anchor = Anchor::BottomLeft,
                   gravity : Anchor = Anchor::BottomRight, adjust : Adjust = Adjust::SlideX | Adjust::SlideY | Adjust::FlipY,
                   offset : {Int32, Int32} = {0, 0}, grab : Bool = false)
      raise ArgumentError.new("Popup size must be positive, got #{width}x#{height}") if width <= 0 || height <= 0
      super(width, height, @parent)
      @placement = Placement.new(anchor_rect, anchor, gravity, adjust, offset)
      @xdg = @connection.wm_base.get_xdg_surface(@surface)
      @xdg.on_event { |opcode, args| configure(args[0].u) if opcode == Wayland::XdgSurface::ON_CONFIGURE }
      positioner = @placement.positioner(@connection.wm_base, @parent, width, height)
      parent = @parent
      xdg_parent = case parent
                   when Window then parent.xdg
                   when Popup  then parent.xdg
                   end
      @popup = popup = @xdg.get_popup(xdg_parent, positioner)
      parent.role.get_popup(popup) if parent.is_a?(LayerSurface)
      positioner.destroy
      @popup.on_event { |opcode, args| popup_event(opcode, args) }
      if grab && (seat = @connection.seat)
        @popup.grab(seat, @connection.serial)
      end
      map
    end

    # Moves the popup to a new place on its parent, keeping what is not
    # given; *width* and *height* resize it. A `ResizeEvent` follows when
    # the size changes. Raises `Error` when the compositor cannot move a
    # popup, which then needs closing and opening again.
    def reposition(anchor_rect : {Int32, Int32, Int32, Int32} = self.anchor_rect, *, width : Int32 = @width,
                   height : Int32 = @height, anchor : Anchor = self.anchor, gravity : Anchor = self.gravity,
                   adjust : Adjust = self.adjust, offset : {Int32, Int32} = self.offset) : Nil
      raise Error.new("The compositor cannot move popups") if @popup.version < 3
      raise ArgumentError.new("Popup size must be positive, got #{width}x#{height}") if width <= 0 || height <= 0
      @placement = Placement.new(anchor_rect, anchor, gravity, adjust, offset)
      positioner = @placement.positioner(@connection.wm_base, @parent, width, height)
      @reposition_token &+= 1
      @popup.reposition(positioner, @reposition_token)
      positioner.destroy
      @connection.flush
    end

    protected def destroy_role : Nil
      @popup.destroy
      @xdg.destroy
    end

    private def popup_event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Wayland::XdgPopup::ON_CONFIGURE
        @pending = {args[0].i, args[1].i, args[2].i, args[3].i}
      when Wayland::XdgPopup::ON_POPUP_DONE
        close_requested
      end
    end

    private def configure(serial : UInt32) : Nil
      @xdg.ack_configure(serial)
      x, y, width, height = @pending
      @x = x
      @y = y
      resized_now if configure_size(width, height)
    end
  end
end
