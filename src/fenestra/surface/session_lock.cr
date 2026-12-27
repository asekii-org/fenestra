require "./surface"

module Fenestra
  # A lock of the user's session: while it holds, the compositor shows
  # only the program's `LockSurface`s, one per screen, and sends input
  # only to them. A screen locker uses it.
  #
  # Needs a compositor with session lock support (sway, Hyprland, niri,
  # COSMIC, and others; not KDE Plasma or GNOME): check `.supported?`
  # first.
  #
  # ```
  # lock = Fenestra::SessionLock.new
  # surfaces = Fenestra.outputs.map { |output| lock.surface(output) }
  # # draw a prompt on each, check the password, then:
  # lock.unlock
  # ```
  #
  # When the program exits or crashes without `#unlock`, the session stays
  # locked; the compositor shows its own fallback.
  class SessionLock
    # Returns true when the compositor supports session locks.
    def self.supported? : Bool
      Connection.instance.app.can_lock?
    end

    getter? locked = false
    # The lock surfaces made with `#surface` and not closed.
    getter surfaces = [] of LockSurface

    @finished = false
    @lock : WindowUtil::Window::Lock

    # Locks the session, waiting until the compositor confirms it. Raises
    # `Error` when the compositor does not support session locks or
    # refuses the lock, such as when another program holds one.
    def initialize
      @connection = Connection.instance
      unless @connection.app.can_lock?
        raise Error.new("The compositor does not support session locks")
      end
      @lock = lock = @connection.app.lock
      lock.on_lock { @locked = true }
      lock.on_finish { finished }
      until @locked || @finished
        @connection.roundtrip
      end
      raise Error.new("The compositor refused to lock the session") unless @locked
    end

    # Returns the finished state: true once the compositor ended the lock
    # (or refused it), after which the lock surfaces close.
    def finished? : Bool
      @finished
    end

    # Opens the lock surface for *output*, sized to the screen; a
    # `ResizeEvent` gives its size. Raises `Error` when the lock is over or
    # *output* already has one.
    def surface(output : Output) : LockSurface
      raise Error.new("The session lock is over") if @finished || !@locked
      if @surfaces.any?(&.output.same?(output))
        raise Error.new("The screen #{output.name} already has a lock surface")
      end
      surface = LockSurface.new(self, @lock, output)
      @surfaces << surface
      surface
    end

    # Unlocks the session and closes the lock surfaces.
    def unlock : Nil
      return if @finished
      @locked = false
      @finished = true
      close_surfaces
      @lock.unlock
      @connection.roundtrip
    end

    protected def forget(surface : LockSurface) : Nil
      @surfaces.delete(surface)
    end

    private def finished : Nil
      return if @finished
      @finished = true
      @locked = false
      @surfaces.dup.each &.close_requested
    end

    private def close_surfaces : Nil
      @surfaces.dup.each &.close
    end
  end

  # The surface a `SessionLock` shows on one screen, sized to that screen.
  # `SessionLock#surface` makes them.
  class LockSurface < Surface
    getter output : Output

    protected def initialize(@lock : SessionLock, native_lock : WindowUtil::Window::Lock, @output : Output)
      super(0, 0)
      map(native_lock.cover(@output.native, style))
    end

    protected def output_removed(output : Output) : Nil
      close_requested if @output.same?(output)
      super
    end

    protected def destroy_role : Nil
      @lock.forget(self)
    end
  end
end
