module Fenestra
  # What a watched file descriptor is ready for (`Surface#watch`).
  @[Flags]
  enum Ready
    Read
    Write
    # The other side closed or the descriptor failed.
    Hangup
  end

  # A mouse button, numbered as in kitty's mouse protocol: 1 left,
  # 2 middle, 3 right, 4 back, 5 forward, then further buttons.
  enum MouseButton
    Left    = 1
    Middle  = 2
    Right   = 3
    Back    = 4
    Forward = 5
    Button6 = 6
    Button7 = 7
    Button8 = 8

    # Returns this button's bit in `MouseButtons`.
    def flag : MouseButtons
      MouseButtons.new(1 << (value - 1))
    end
  end

  # A set of mouse buttons; button *n* is the bit 2ⁿ⁻¹.
  @[Flags]
  enum MouseButtons
    Left
    Middle
    Right
    Back
    Forward
    Button6
    Button7
    Button8

    # Returns whether *button* is in the set.
    def includes?(button : MouseButton) : Bool
      includes?(button.flag)
    end
  end

  # The unit of a `ScrollEvent`'s deltas: fractions of a wheel click,
  # 120 to a click, or logical pixels.
  enum ScrollUnit
    Wheel  = 1
    Pixels = 2
  end

  # The kind of device a scroll comes from.
  enum ScrollSource
    Unknown    = 0
    Wheel      = 1
    Finger     = 2
    Continuous = 3
    WheelTilt  = 4
  end

  # Where a `ScrollEvent` is in a scroll gesture; `None` for devices
  # without gestures, such as wheels.
  enum ScrollPhase
    None      = 0
    Began     = 1
    Continued = 2
    Ended     = 3
    Cancelled = 4
    MayBegin  = 5
  end

  # A pointer shape from the system's cursor theme.
  enum Cursor
    Default
    ContextMenu
    Help
    Pointer
    Progress
    Wait
    Cell
    Crosshair
    Text
    VerticalText
    Alias
    Copy
    Move
    NoDrop
    NotAllowed
    Grab
    Grabbing
    EResize
    NResize
    NeResize
    NwResize
    SResize
    SeResize
    SwResize
    WResize
    EwResize
    NsResize
    NeswResize
    NwseResize
    ColResize
    RowResize
    AllScroll
    ZoomIn
    ZoomOut
  end

  # Where a drag over the window is.
  enum DragPhase
    Enter
    Move
    Leave
  end

  # What a drag does with its data.
  @[Flags]
  enum DragAction
    Copy = 1
    Move = 2
    Ask  = 4
  end

  # What happened to a drag the window started with `Surface#offer_drag`.
  enum DragStatus
    # The target accepted a type, `DragSourceEvent#mime`, or none (nil).
    Target
    # The target chose `DragSourceEvent#action`.
    Action
    # The user dropped on the target, which reads the data next.
    Dropped
    # The target is done with the data.
    Finished
    # The drag ended without a drop, or the target refused it.
    Cancelled
    # The target reads the data as `DragSourceEvent#request`'s type.
    Request
  end

  # A key pressed, repeated or released.
  #
  # *key* is the key the keyboard layout makes of it, *physical* the key
  # at that place on a US layout, *code* the Linux key code and *keysym*
  # the XKB keysym the layout produces with the modifiers held. *text* is
  # what the key types, nil for keys that type nothing and for releases;
  # insert text from `TextEvent`, which also carries input method commits.
  struct KeyEvent
    getter key : Key
    getter physical : Key
    getter action : KeyAction
    getter mods : Mods
    getter code : UInt32
    getter keysym : UInt32
    getter text : String?

    def initialize(@key : Key, @physical : Key, @action : KeyAction, @mods : Mods, @code : UInt32 = 0_u32,
                   @keysym : UInt32 = 0_u32, @text : String? = nil)
    end
  end

  # Text typed or committed by an input method or a compose sequence.
  record TextEvent, text : String

  # The text an input method is composing, empty when it ended; the
  # cursor spans the byte offsets *cursor_begin* to *cursor_end*, both
  # -1 when hidden.
  record PreeditEvent, text : String, cursor_begin : Int32, cursor_end : Int32

  # The fields every mouse event has, as in kitty's mouse protocol.
  #
  # *serial* identifies the event: never 0, different from the serials of
  # recent events, opaque. *x*, *y* is the pointer's position in logical
  # pixels from the window's top left corner, negative left of or above
  # it while a held button keeps the pointer grabbed. *buttons* is the set
  # held after the event, *mods* the modifiers held. *time* is when the
  # system saw the input; only differences between times mean something,
  # and they never decrease.
  #
  # Events alternate entering and leaving, starting with entering. Every
  # reported press gets its release, even after the pointer left the
  # window; when the pointer is taken away, by drag and drop for instance,
  # the releases come right before leaving.
  module MouseEvent
    abstract def serial : UInt32
    abstract def x : Float64
    abstract def y : Float64
    abstract def buttons : MouseButtons
    abstract def mods : Mods
    abstract def time : Time::Span
  end

  # A mouse button pressed. *count* counts successive presses of the same
  # button close in time and place: 1 for a click, 2 for a double click,
  # and on without limit.
  record MousePressEvent, serial : UInt32, x : Float64, y : Float64, buttons : MouseButtons, mods : Mods, time : Time::Span, button : MouseButton, count : Int32 do
    include MouseEvent
  end

  # A mouse button released; *count* is that of the press it ends.
  record MouseReleaseEvent, serial : UInt32, x : Float64, y : Float64, buttons : MouseButtons, mods : Mods, time : Time::Span, button : MouseButton, count : Int32 do
    include MouseEvent
  end

  # The pointer moved; a drag when *buttons* is not empty.
  record MouseMotionEvent, serial : UInt32, x : Float64, y : Float64, buttons : MouseButtons, mods : Mods, time : Time::Span do
    include MouseEvent
  end

  # The pointer entered the window.
  record MouseEnterEvent, serial : UInt32, x : Float64, y : Float64, buttons : MouseButtons, mods : Mods, time : Time::Span do
    include MouseEvent
  end

  # The pointer left the window, at the position of the previous event.
  record MouseLeaveEvent, serial : UInt32, x : Float64, y : Float64, buttons : MouseButtons, mods : Mods, time : Time::Span do
    include MouseEvent
  end

  # The mouse moved by *dx*, *dy*, unbounded by the window or screen
  # edges, with acceleration; *raw_dx*, *raw_dy* without. It comes while
  # the pointer is locked or `Surface#relative_motion?` is on.
  record RelativeMotionEvent, dx : Float64, dy : Float64, raw_dx : Float64, raw_dy : Float64

  # Scrolling by *dx*, *dy* in *unit*s: positive *dy* towards the end of
  # the content (wheel down), positive *dx* to the right, with natural
  # scrolling already applied. Events that only change *phase* have both
  # deltas 0.
  struct ScrollEvent
    include MouseEvent

    getter serial : UInt32
    getter x : Float64
    getter y : Float64
    getter buttons : MouseButtons
    getter mods : Mods
    getter time : Time::Span
    getter dx : Float64
    getter dy : Float64
    getter unit : ScrollUnit
    getter source : ScrollSource
    getter phase : ScrollPhase
    # Kinetic scrolling after the fingers left; programs with their own
    # momentum ignore these.
    getter? momentum : Bool
    # The deltas run against the device's physical movement, as with
    # natural scrolling.
    getter? inverted : Bool

    def initialize(@serial : UInt32, @x : Float64, @y : Float64, @buttons : MouseButtons, @mods : Mods,
                   @time : Time::Span, @dx : Float64, @dy : Float64, @unit : ScrollUnit,
                   @source : ScrollSource = ScrollSource::Unknown, @phase : ScrollPhase = ScrollPhase::None,
                   @momentum : Bool = false, @inverted : Bool = false)
    end
  end

  # The window gained or lost the keyboard focus.
  struct FocusEvent
    getter? focused : Bool

    def initialize(@focused : Bool)
    end
  end

  # The window's size changed: *width*, *height* in logical pixels,
  # *pixel_width*, *pixel_height* in device pixels at *scale* device
  # pixels per logical pixel.
  record ResizeEvent, width : Int32, height : Int32, pixel_width : Int32, pixel_height : Int32, scale : Float64

  # Edges of a surface or a screen: the edges a window is tiled against,
  # the edges `Window#start_resize` drags and the edges a `LayerSurface`
  # anchors to.
  @[Flags]
  enum Edges : UInt32
    Top    = 1
    Bottom = 2
    Left   = 4
    Right  = 8
  end

  # :nodoc:
  # The on/off states of a toplevel, packed for `StateEvent` and `Window`.
  @[Flags]
  enum WindowStates : UInt8
    Maximized
    Fullscreen
    Activated
    Suspended
    Decorated
  end

  # The window was maximized, made fullscreen, activated, tiled,
  # suspended or (un)decorated, or stopped being so.
  struct StateEvent
    # The edges the window is tiled against: the compositor placed it next
    # to other windows or a screen edge on these sides, and it should not
    # draw shadows or rounded corners there.
    getter tiled : Edges

    # :nodoc:
    def initialize(@states : WindowStates, @tiled : Edges = Edges::None)
    end

    def maximized? : Bool
      @states.maximized?
    end

    def fullscreen? : Bool
      @states.fullscreen?
    end

    def activated? : Bool
      @states.activated?
    end

    # Whether the window is hidden from the user, such as on another
    # workspace or covered; it may stop drawing.
    def suspended? : Bool
      @states.suspended?
    end

    # Whether the compositor draws the window's title bar and border.
    def decorated? : Bool
      @states.decorated?
    end
  end

  # The pointer lock took effect or ended.
  struct PointerLockEvent
    getter? locked : Bool

    def initialize(@locked : Bool)
    end
  end

  # A drag entered, moved over or left the window at *x*, *y*; *files*
  # tells whether it carries files rather than text. *mimes* are the
  # types it offers and *actions* what its source allows.
  struct DragEvent
    getter phase : DragPhase
    getter x : Float64
    getter y : Float64
    getter? files : Bool
    getter mimes : Array(String)
    getter actions : DragAction

    def initialize(@phase : DragPhase, @x : Float64, @y : Float64, @files : Bool,
                   @mimes : Array(String) = [] of String, @actions : DragAction = DragAction::Copy)
    end
  end

  # Files or text dropped on the window at *x*, *y*.
  #
  # When the window holds drops (`Surface#hold_drops?`), the drop comes
  # first with *held* set, empty *paths*, no *text* and the types it
  # offers in *mimes*: read them with `Surface#read_drop` and end it with
  # `Surface#finish_drop`, or hand it back with `Surface#take_drop` for an
  # ordinary `DropEvent`.
  record DropEvent, x : Float64, y : Float64, paths : Array(String), text : String?,
    mimes : Array(String) = [] of String, held : Bool = false

  # A drop target's request for the data of a drag the window offers
  # (`Surface#offer_drag`), as *mime*. Answer it once, with `#reply` or
  # `#fail`.
  class DragRequest
    getter mime : String
    @done = false

    protected def initialize(@request : WindowUtil::Window::ContentRequest)
      @mime = @request.mime_type
    end

    # Sends *bytes* to the target.
    def reply(bytes : Bytes) : Nil
      return if @done
      @done = true
      @request.reply(bytes)
    end

    # Sends the target nothing.
    def fail : Nil
      return if @done
      @done = true
      @request.fail
    end
  end

  # What happened to a drag the window offers (`Surface#offer_drag`): with
  # *mime* for `DragStatus::Target`, *action* for `DragStatus::Action` and
  # *request* for `DragStatus::Request`.
  record DragSourceEvent, status : DragStatus, mime : String? = nil, action : DragAction = DragAction::None,
    request : DragRequest? = nil

  # The compositor is ready for the next frame; *time* in milliseconds.
  record FrameEvent, time : UInt32

  # The user asked to close the window.
  record CloseEvent

  # Every event a window queues.
  alias Event = KeyEvent | TextEvent | PreeditEvent | MousePressEvent | MouseReleaseEvent | MouseMotionEvent |
                ScrollEvent | MouseEnterEvent | MouseLeaveEvent | RelativeMotionEvent | FocusEvent | ResizeEvent | StateEvent |
                PointerLockEvent | DragEvent | DropEvent | DragSourceEvent | FrameEvent | CloseEvent
end
