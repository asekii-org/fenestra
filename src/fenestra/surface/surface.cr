require "../capture/capture"
require "./capture"
require "./gl_context"
require "./input_state"

module Fenestra
  # A surface on screen: pixels or OpenGL to show, and the keyboard, mouse
  # and surface events aimed at it. `Window`, `Popup`, `LayerSurface`,
  # `Subsurface` and `LockSurface` are the kinds of surface.
  #
  # Events wait in a queue until the program takes them with
  # `#each_event`, `#poll_event` or `#drain_events`. Taking one updates
  # the state lookups (`#key_down?`, `#mouse_position` and friends) and
  # runs the callbacks registered with `#on` for it. Every surface has its
  # own queue: a program with a window and a popup takes the events of
  # both.
  #
  # A surface belongs to the thread that created it; only `#wake` may be
  # called from other threads.
  abstract class Surface
    # The width in logical pixels.
    getter width : Int32
    # The height in logical pixels.
    getter height : Int32
    # The number of device pixels per logical pixel.
    getter scale : Float64 = 1.0
    getter? should_close = false
    getter? closed = false
    getter cursor = Cursor::Default
    getter? cursor_visible = true
    getter? pointer_lock = false
    getter? pointer_confine = false
    getter? relative_motion = false
    getter? text_input = false
    # The rectangle of the text cursor in logical pixels, where input
    # method popups go.
    getter text_cursor = {0, 0, 1, 1}

    protected getter surface : Wayland::WlSurface
    protected getter cursor_image : {ShmBuffer, Int32, Int32}?

    @connection : Connection
    @viewport : Wayland::WpViewport?
    @fractional_scale : Wayland::WpFractionalScaleV1?
    @frame_callback : Wayland::WlCallback?
    @blur_effect : Wayland::ExtBackgroundEffectSurfaceV1?
    @kde_blur : Wayland::OrgKdeKwinBlur?
    @constraint : Wayland::ZwpLockedPointerV1 | Wayland::ZwpConfinedPointerV1?
    @buffer_scale = 1
    @configured = false
    # Whether a role took the surface off the screen (`LayerSurface#hide`);
    # frames are dropped then.
    @unmapped = false
    @shm_buffers = [] of ShmBuffer
    @events = Deque(Event).new
    @callbacks = [] of Event -> Nil
    @outputs = [] of Output
    @children = [] of Surface
    @owner : Surface?

    @input = InputState.new
    @drained = true

    @gl : GLContext?

    # Creates the `wl_surface` of a surface *width* x *height* logical
    # pixels, owned by *owner* when given; subclasses give it a role.
    private def initialize(@width : Int32, @height : Int32, @owner : Surface? = nil)
      raise ArgumentError.new("Surface size must be positive, got #{@width}x#{@height}") if @width < 0 || @height < 0
      @connection = Connection.instance
      if owner = @owner
        raise Error.new("The parent surface is closed") if owner.closed?
      end
      @surface = @connection.compositor.create_surface
      @surface.on_event { |opcode, args| surface_event(opcode, args) }
      @viewport = @connection.viewporter.try &.get_viewport(@surface)
      if @viewport && (scaler = @connection.fractional)
        fractional = scaler.get_fractional_scale(@surface)
        fractional.on_event do |opcode, args|
          rescale(args[0].u / 120.0) if opcode == Wayland::WpFractionalScaleV1::ON_PREFERRED_SCALE
        end
        @fractional_scale = fractional
      end
    end

    # Registers the surface, commits its role unless *commit* is false (a
    # role the compositor configures on creation) and waits for the first
    # configure.
    private def map(commit : Bool = true) : Nil
      @owner.try &.adopt(self)
      @connection.add(self)
      @surface.commit if commit
      until @configured || @closed
        @connection.roundtrip
      end
    end

    # Returns the width in device pixels, the size buffers for `#blit` and
    # `#present` should have.
    def pixel_width : Int32
      (@width * @scale).round.to_i
    end

    # Returns the height in device pixels.
    def pixel_height : Int32
      (@height * @scale).round.to_i
    end

    # Returns the outputs the surface shows on, most recently entered last.
    def outputs : Array(Output)
      @outputs.dup
    end

    # Asks the compositor to blur what shows through the surface's
    # translucent pixels, or to stop. The compositor picks the blur's
    # strength; one without blur support ignores the request (see `#blur?`).
    def blur=(blur : Bool) : Bool
      if blur
        return blur if @blur_effect || @kde_blur
        if manager = @connection.background_blur
          effect = manager.get_background_effect(@surface)
          @blur_effect = effect
          blur_region(effect)
        elsif manager = @connection.kde_blur
          kde = manager.create(@surface)
          kde.set_region(nil)
          kde.commit
          @kde_blur = kde
        else
          return blur
        end
      else
        return blur unless @blur_effect || @kde_blur
        @blur_effect.try &.destroy
        @blur_effect = nil
        if kde = @kde_blur
          @connection.kde_blur.try &.unset(@surface)
          kde.release
          @kde_blur = nil
        end
      end
      @surface.commit
      @connection.flush
      blur
    end

    # Returns whether the compositor blurs behind the surface.
    def blur? : Bool
      !(@blur_effect || @kde_blur).nil?
    end

    # Blurs the whole surface; the region does not grow with the surface.
    private def blur_region(effect : Wayland::ExtBackgroundEffectSurfaceV1) : Nil
      region = @connection.compositor.create_region
      region.add(0, 0, @width, @height)
      effect.set_blur_region(region)
      region.destroy
    end

    # Asks the compositor to bring the surface to the front and focus it;
    # compositors may only mark it as wanting attention.
    def activate : Nil
      request_activation_token do |token|
        @connection.activation.try &.activate(token, @surface) if token && !@closed
      end
    end

    # Asks the compositor to mark the surface as wanting the user's
    # attention, such as by an urgent hint in the task bar, without taking
    # the focus.
    def request_attention : Nil
      activation = @connection.activation || return
      # without the serial of an input, the token cannot take the focus
      token = activation.get_activation_token
      token.set_surface(@surface)
      token.on_event do |opcode, args|
        if opcode == Wayland::XdgActivationTokenV1::ON_DONE
          token.destroy
          name = Wayland.string(args, 0)
          @connection.activation.try &.activate(name, @surface) if name && !@closed
        end
      end
      token.commit
      @connection.flush
    end

    # Asks the compositor for an XDG activation token tied to the surface and
    # its latest input, and calls *block* with it, or with nil when the
    # compositor has no activation support. Another program may use the
    # token to activate its own window.
    #
    # The block runs from `#each_event` or `#wait_events`, on the thread that
    # handles the surface's events.
    def request_activation_token(&block : String? ->) : Nil
      unless activation = @connection.activation
        block.call(nil)
        return
      end
      token = activation.get_activation_token
      if seat = @connection.seat
        token.set_serial(@connection.serial, seat)
      end
      token.set_surface(@surface)
      token.on_event do |opcode, args|
        if opcode == Wayland::XdgActivationTokenV1::ON_DONE
          token.destroy
          block.call(Wayland.string(args, 0))
        end
      end
      token.commit
      @connection.flush
    end

    # Marks the surface as asked to close, as a window's close button does;
    # `#should_close?` turns true.
    def close_requested : Nil
      return if @should_close
      @should_close = true
      @events << CloseEvent.new
    end

    # Closes the surface and frees what it holds, closing the surfaces it
    # owns (popups and subsurfaces) first; finishes
    # captures first.
    def close : Nil
      return if @closed
      @children.reverse_each &.close
      capture.finish
      @closed = true
      @owner.try &.disown(self)
      @connection.remove(self)
      release_constraint
      @frame_callback.try &.destroy
      destroy_gl
      @shm_buffers.each &.destroy
      @shm_buffers.clear
      @cursor_image.try &.[0].destroy
      @blur_effect.try &.destroy
      @kde_blur.try &.release
      @fractional_scale.try &.destroy
      @viewport.try &.destroy
      destroy_role
      @surface.destroy
      @connection.flush
    end

    # Destroys the role objects of the surface; `#close` calls it before
    # destroying the `wl_surface`.
    protected abstract def destroy_role : Nil

    protected def adopt(child : Surface) : Nil
      @children << child
    end

    protected def disown(child : Surface) : Nil
      @children.delete(child)
    end

    private def surface_event(opcode : UInt32, args : Wayland::Args) : Nil
      case opcode
      when Wayland::WlSurface::ON_ENTER
        if (output = @connection.output(args[0].o)) && !@outputs.includes?(output)
          @outputs << output
        end
      when Wayland::WlSurface::ON_LEAVE
        if output = @connection.output(args[0].o)
          @outputs.delete(output)
        end
      when Wayland::WlSurface::ON_PREFERRED_BUFFER_SCALE
        rescale(args[0].i.to_f) if @fractional_scale.nil?
      end
    end

    protected def output_removed(output : Output) : Nil
      @outputs.delete(output)
    end

    # Events.

    # Yields each waiting event, after reading what the compositor sent;
    # does not wait for events.
    def each_event(& : Event ->) : Nil
      @connection.pump(0)
      close_requested if capture.close_due?
      clear_edges
      while event = @events.shift?
        take(event)
        yield event
      end
      @drained = true
    end

    # Returns the next waiting event, nil when none waits; does not wait.
    def poll_event : Event?
      if @events.empty?
        @connection.pump(0)
        close_requested if capture.close_due?
      end
      if @drained
        clear_edges
        @drained = false
      end
      if event = @events.shift?
        take(event)
        event
      else
        @drained = true
        nil
      end
    end

    # Takes every waiting event, for programs that only use callbacks and
    # state lookups.
    def drain_events : Nil
      each_event { }
    end

    # Waits until an event is waiting, *timeout* passes or `#wake` is
    # called; without *timeout*, waits as long as it takes.
    def wait_events(timeout : Time::Span? = nil) : Nil
      deadline = timeout.try { |t| Fenestra.now_ms + t.total_milliseconds }
      loop do
        return unless @events.empty?
        left = deadline ? (deadline - Fenestra.now_ms).ceil.to_i : -1
        return if deadline && left <= 0
        left = capture.timeout(left)
        @connection.pump(left)
        close_requested if capture.close_due?
        return if @connection.woken?
      end
    end

    # Makes a `#wait_events` in progress return; callable from any thread.
    def wake : Nil
      @connection.wake
    end

    # Calls *block* from `#wait_events` and the other event calls whenever
    # file descriptor *fd* is ready for *ready*, with what it is ready for
    # (`Ready::Hangup` is always reported); `#wait_events` then returns.
    # Watching *fd* again replaces the block.
    #
    # ```
    # window.watch(pty_fd) { |ready| read_pty if ready.read? || ready.hangup? }
    # ```
    def watch(fd : Int32, ready : Ready = Ready::Read, &block : Ready ->) : Nil
      @connection.watch(fd, ready, block)
    end

    # Stops watching file descriptor *fd*.
    def unwatch(fd : Int32) : Nil
      @connection.unwatch(fd)
    end

    # Runs *block* with each event of type *type* as the queue drains,
    # before `#each_event` or `#poll_event` hands it out. *type* may be a
    # union or `Event` for all events.
    #
    # ```
    # window.on(Fenestra::DropEvent) { |drop| open(drop.paths) }
    # ```
    def on(type : T.class, &block : T ->) : Nil forall T
      @callbacks << ->(event : Event) do
        block.call(event) if event.is_a?(T)
        nil
      end
    end

    # Queues *event*.
    protected def push(event : Event) : Nil
      @events << event
    end

    # Queues a key event, with the text it types; capture keys are taken.
    protected def key(event : KeyEvent) : Nil
      return if capture.key(event, pixel_width, pixel_height)
      @events << event
      held = event.mods & (Mods::Control | Mods::Alt | Mods::Super)
      if (text = event.text) && held.none? && !event.action.release?
        @events << TextEvent.new(text)
      end
    end

    private def take(event : Event) : Nil
      @input.take(event)
      @callbacks.each &.call(event)
    end

    private def clear_edges : Nil
      @input.clear_edges
    end

    # State lookups.

    # Returns whether *key* is held down.
    def key_down?(key : Key) : Bool
      @input.key_down?(key)
    end

    # Returns whether *key* went down among the events taken last; key
    # repeats do not count.
    def key_pressed?(key : Key) : Bool
      @input.key_pressed?(key)
    end

    # Returns whether *key* went up among the events taken last.
    def key_released?(key : Key) : Bool
      @input.key_released?(key)
    end

    # Returns whether *button* is held down.
    def mouse_down?(button : MouseButton) : Bool
      @input.mouse_down?(button)
    end

    # Returns whether *button* went down among the events taken last.
    def mouse_pressed?(button : MouseButton) : Bool
      @input.mouse_pressed?(button)
    end

    # Returns whether *button* went up among the events taken last.
    def mouse_released?(button : MouseButton) : Bool
      @input.mouse_released?(button)
    end

    # Returns the mouse buttons held down.
    def mouse_buttons : MouseButtons
      @input.buttons
    end

    # Returns the pointer's last position in logical pixels.
    def mouse_position : {Float64, Float64}
      @input.mouse
    end

    # Returns whether the pointer is over the surface.
    def mouse_inside? : Bool
      @input.mouse_inside?
    end

    def focused? : Bool
      @input.focused?
    end

    # Returns the modifiers held, as of the events taken last.
    def mods : Mods
      @input.mods
    end

    # Surface events.

    # Takes the size of a configure, keeping the current one for a zero
    # dimension; returns whether the size changed or this is the first
    # configure.
    private def configure_size(width : Int32, height : Int32) : Bool
      width = @width if width <= 0
      height = @height if height <= 0
      first = !@configured
      @configured = true
      resized = first || width != @width || height != @height
      @width = width
      @height = height
      resized
    end

    private def rescale(scale : Float64) : Nil
      return if scale <= 0 || scale == @scale
      @scale = scale
      @buffer_scale = scale.round.to_i.clamp(1, 16) if @viewport.nil?
      @connection.apply_cursor(self)
      resized_now if @configured
    end

    private def resized_now : Nil
      @blur_effect.try { |effect| blur_region(effect) }
      if gl = @gl
        gl.resize(pixel_width, pixel_height)
        place_buffer
      end
      @events << ResizeEvent.new(@width, @height, pixel_width, pixel_height, @scale)
    end

    # Sets how a buffer of the surface's pixel size maps to its logical size.
    private def place_buffer : Nil
      if viewport = @viewport
        viewport.set_destination(@width, @height)
      else
        @surface.set_buffer_scale(@buffer_scale)
      end
    end

    # Asks for a `FrameEvent` when the compositor wants the next frame.
    private def request_frame : Nil
      return if @frame_callback
      callback = @surface.frame
      callback.on_event do |opcode, args|
        if opcode == Wayland::WlCallback::ON_DONE
          @frame_callback = nil
          @events << FrameEvent.new(args[0].u)
        end
      end
      @frame_callback = callback
    end

    # Drawing.

    # Shows *rgba*, rows of straight RGBA pixels from the top, *width* x
    # *height* device pixels; usually `#pixel_width` x `#pixel_height`.
    # Raises `ArgumentError` when the size does not match.
    def blit(rgba : Bytes, width : Int32, height : Int32) : Nil
      raise ArgumentError.new("Expected #{width * height * 4} bytes, got #{rgba.size}") if rgba.size != width * height * 4
      raise Error.new("blit on a surface with an OpenGL context") if @gl
      return if @unmapped
      buffer = @shm_buffers.find { |b| !b.busy? && b.width == width && b.height == height }
      unless buffer
        @shm_buffers.reject! do |b|
          stale = !b.busy? && (b.width != width || b.height != height)
          b.destroy if stale
          stale
        end
        buffer = ShmBuffer.new(@connection.shm, width, height)
        @shm_buffers << buffer
      end
      buffer.write(rgba)
      place_buffer
      @surface.attach(buffer.buffer, 0, 0)
      @surface.damage_buffer(0, 0, width, height)
      request_frame
      @surface.commit
      @connection.flush
      capture.shown(buffer, width, height) { rgba.dup }
    end

    # Returns whether the compositor takes dma-bufs for `#present`.
    def dmabuf? : Bool
      !@connection.dmabuf.nil?
    end

    # Shows the GPU buffer *buffer*; *on_release* runs once the compositor
    # no longer reads it and it may be drawn into again.
    #
    # Raises `Error` when the compositor does not take dma-bufs (see
    # `#dmabuf?`).
    def present(buffer : Dmabuf, &on_release : ->) : Nil
      raise Error.new("present on a surface with an OpenGL context") if @gl
      return on_release.call if @unmapped
      wl_buffer = buffer.wl_buffer(@connection, &on_release)
      place_buffer
      @surface.attach(wl_buffer, 0, 0)
      @surface.damage_buffer(0, 0, buffer.width, buffer.height)
      request_frame
      @surface.commit
      @connection.flush
      capture.shown(buffer, buffer.width, buffer.height) { @connection.egl.read(buffer) }
    end

    # OpenGL.

    # Creates the surface's OpenGL or OpenGL ES context as *hints* ask and
    # makes it current; raises `Error` when the driver has no match.
    #
    # Load GL functions with `Fenestra.gl_proc_address`. A surface
    # with a context shows frames with `#swap_buffers` only.
    def create_gl_context(hints : GLHints = GLHints.new) : Nil
      raise Error.new("The surface already has an OpenGL context") if @gl
      raise Error.new("A surface with OpenGL cannot also blit or present") unless @shm_buffers.empty?
      gl = GLContext.new(@connection.egl, @surface, pixel_width, pixel_height, hints)
      @gl = gl
      place_buffer
      gl.make_current
    end

    # Makes the surface's OpenGL context current on the calling thread.
    def make_current : Nil
      gl.make_current
    end

    # Shows what was drawn with OpenGL since the last swap.
    def swap_buffers : Nil
      return if @unmapped
      gl = self.gl
      capture.shown(nil, pixel_width, pixel_height) { gl.read(pixel_width, pixel_height) }
      request_frame
      gl.swap
    end

    # Sets how many compositor frames `#swap_buffers` waits for; 0 does
    # not wait.
    def swap_interval=(interval : Int32) : Int32
      gl = self.gl
      gl.make_current
      gl.interval = interval
    end

    private def gl : GLContext
      @gl || raise Error.new("The surface has no OpenGL context")
    end

    private def destroy_gl : Nil
      @gl.try &.destroy
      @gl = nil
    end

    # Cursor and pointer.

    # Sets the pointer's shape over the surface.
    def cursor=(cursor : Cursor) : Cursor
      @cursor = cursor
      @cursor_image.try &.[0].destroy
      @cursor_image = nil
      @connection.apply_cursor(self)
      @connection.flush
      cursor
    end

    # Shows *rgba*, straight RGBA rows from the top, *width* x *height*
    # logical pixels, as the pointer over the surface, its tip at
    # *hot_x*, *hot_y*.
    def cursor_image(rgba : Bytes, width : Int32, height : Int32, hot_x : Int32 = 0, hot_y : Int32 = 0) : Nil
      raise ArgumentError.new("Expected #{width * height * 4} bytes, got #{rgba.size}") if rgba.size != width * height * 4
      buffer = ShmBuffer.new(@connection.shm, width, height)
      buffer.write(rgba)
      @cursor_image.try &.[0].destroy
      @cursor_image = {buffer, hot_x, hot_y}
      @connection.apply_cursor(self)
      @connection.flush
    end

    # Shows or hides the pointer over the surface.
    def cursor_visible=(visible : Bool) : Bool
      @cursor_visible = visible
      @connection.apply_cursor(self)
      @connection.flush
      visible
    end

    # Locks the pointer in place while it is over the focused surface;
    # motion then arrives as `RelativeMotionEvent`s. A `PointerLockEvent`
    # tells when the lock takes or ends.
    def pointer_lock=(lock : Bool) : Bool
      @pointer_lock = lock
      @pointer_confine = false if lock
      @connection.constrain(self)
      @connection.flush
      lock
    end

    # Keeps the pointer inside the surface while it is focused.
    def pointer_confine=(confine : Bool) : Bool
      @pointer_confine = confine
      @pointer_lock = false if confine
      @connection.constrain(self)
      @connection.flush
      confine
    end

    # Sends `RelativeMotionEvent`s, the pointer's unclipped movement, along
    # with `MouseMotionEvent`s.
    def relative_motion=(relative : Bool) : Bool
      @relative_motion = relative
      @connection.constrain(self)
      relative
    end

    protected def constraint=(constraint : Wayland::ZwpLockedPointerV1 | Wayland::ZwpConfinedPointerV1) : Nil
      @constraint = constraint
    end

    protected def release_constraint : Nil
      @constraint.try &.destroy
      @constraint = nil
    end

    # Text input.

    # Turns the input method on or off; while on, it composes text shown
    # as `PreeditEvent`s and commits it as `TextEvent`s.
    def text_input=(enabled : Bool) : Bool
      @text_input = enabled
      @connection.update_text_input(self)
      @connection.flush
      enabled
    end

    # Tells the input method where the text cursor is, in logical pixels.
    def text_cursor(x : Int32, y : Int32, width : Int32, height : Int32) : Nil
      return if @text_cursor == {x, y, width, height}
      @text_cursor = {x, y, width, height}
      @connection.update_text_input(self) if @text_input
      @connection.flush
    end

    # Clipboard.

    # Returns the clipboard's text, nil when it holds none; waits up to two
    # seconds for the program that holds it.
    def clipboard : String?
      @connection.clipboard
    end

    # Starts dragging *text* and the files *paths* out of the surface, to
    # another program or back onto a window; returns false when it cannot
    # start. Call it while a mouse button is held down in the surface: the
    # system takes the pointer until the drop, so the button's release
    # arrives right away and the drop comes as a `DropEvent` to the surface
    # it lands on.
    def start_drag(text : String? = nil, paths : Array(String) = [] of String) : Bool
      @connection.start_drag(self, text, paths)
    end

    # Whether drops wait for the program instead of arriving read: a drop
    # comes as a `DropEvent` that is `held`, to read with `#read_drop` and
    # end with `#finish_drop` or `#take_drop`. Drags over the surface offer
    # files or text until `#accept_drag` says otherwise.
    property? hold_drops = false

    # Tells the source of the drag over the surface that a drop would take
    # *mime* (none: nil, refusing it), with one of *actions*, *preferred*
    # first. Call it on a `DragEvent`; it holds until the drag leaves or the
    # next call.
    def accept_drag(mime : String?, actions : DragAction = DragAction::Copy | DragAction::Move,
                    preferred : DragAction = DragAction::Copy) : Nil
      @connection.accept_drag(self, mime, actions, preferred)
    end

    # Reads the held drop's data as *mime* and calls *block* with it, nil
    # when the source sends nothing; returns false, without calling
    # *block*, when no drop is held.
    def read_drop(mime : String, &block : Bytes? ->) : Bool
      @connection.read_drop(self, mime, block)
    end

    # Ends the held drop: with *action* done, or refused when none.
    def finish_drop(action : DragAction) : Nil
      @connection.finish_drop(self, action)
    end

    # Reads the held drop as files or text and queues it as an ordinary
    # `DropEvent`.
    def take_drop : Nil
      @connection.take_drop(self)
    end

    # Starts dragging data of the types *mimes* out of the surface, allowing
    # *actions*; returns false when it cannot start. Call it while a mouse
    # button is held down in the surface. The drag reports to the surface as
    # `DragSourceEvent`s; answer each `DragStatus::Request` with its
    # request's data.
    def offer_drag(mimes : Array(String), actions : DragAction = DragAction::Copy) : Bool
      @connection.offer_drag(self, mimes, actions)
    end

    # Puts *text* on the clipboard.
    def clipboard=(text : String) : String
      @connection.clipboard = text
      text
    end

    # Returns the MIME types the clipboard holds.
    def clipboard_mimes : Array(String)
      @connection.clipboard_mimes
    end

    # Returns the clipboard's data as *mime*, nil when it has none; waits up
    # to two seconds for the program that holds it.
    def clipboard(mime : String) : Bytes?
      @connection.clipboard(mime)
    end

    # Puts *data* on the clipboard: the same content under each of its MIME
    # types, of which the program that pastes picks one.
    #
    # ```
    # window.set_clipboard({"image/png" => png, "text/plain" => "a chart".to_slice})
    # ```
    def set_clipboard(data : Hash(String, Bytes)) : Nil
      @connection.set_clipboard(data)
    end

    # Returns the primary selection's text (what was last selected,
    # pasted with the middle button), nil when it holds none or the
    # compositor has no primary selection; waits up to two seconds for the
    # program that holds it.
    def primary_selection : String?
      @connection.primary_selection
    end

    # Makes *text* the primary selection; does nothing when the compositor
    # has none (see `#primary_selection?`).
    def primary_selection=(text : String) : String
      @connection.primary_selection = text
      text
    end

    # Returns the MIME types the primary selection holds.
    def primary_selection_mimes : Array(String)
      @connection.primary_selection_mimes
    end

    # Returns the primary selection's data as *mime* (see
    # `#clipboard(mime)`).
    def primary_selection(mime : String) : Bytes?
      @connection.primary_selection(mime)
    end

    # Makes *data* the primary selection (see `#set_clipboard`).
    def set_primary_selection(data : Hash(String, Bytes)) : Nil
      @connection.set_primary_selection(data)
    end

    # Whether the compositor has a primary selection.
    def primary_selection? : Bool
      @connection.primary_selection?
    end
  end
end
