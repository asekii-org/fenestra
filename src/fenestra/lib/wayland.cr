module Fenestra
  # :nodoc:
  @[Link("wayland-client")]
  lib LibWayland
    struct Message
      name : UInt8*
      signature : UInt8*
      types : Interface**
    end

    struct Interface
      name : UInt8*
      version : Int32
      method_count : Int32
      methods : Message*
      event_count : Int32
      events : Message*
    end

    struct Array
      size : LibC::SizeT
      alloc : LibC::SizeT
      data : Void*
    end

    union Argument
      i : Int32
      u : UInt32
      f : Int32
      s : UInt8*
      o : Void*
      n : UInt32
      a : Array*
      h : Int32
    end

    alias Dispatcher = Void*, Void*, UInt32, Message*, Argument* -> Int32

    fun wl_display_connect(name : UInt8*) : Void*
    fun wl_display_disconnect(display : Void*) : Void
    fun wl_display_get_fd(display : Void*) : Int32
    fun wl_display_roundtrip(display : Void*) : Int32
    fun wl_display_dispatch_pending(display : Void*) : Int32
    fun wl_display_prepare_read(display : Void*) : Int32
    fun wl_display_read_events(display : Void*) : Int32
    fun wl_display_cancel_read(display : Void*) : Void
    fun wl_display_flush(display : Void*) : Int32
    fun wl_display_get_error(display : Void*) : Int32

    fun wl_proxy_marshal_array_flags(proxy : Void*, opcode : UInt32, interface : Interface*, version : UInt32,
                                     flags : UInt32, args : Argument*) : Void*
    fun wl_proxy_add_dispatcher(proxy : Void*, dispatcher : Dispatcher, implementation : Void*, data : Void*) : Int32
    fun wl_proxy_get_user_data(proxy : Void*) : Void*
    fun wl_proxy_get_version(proxy : Void*) : UInt32
    fun wl_proxy_destroy(proxy : Void*) : Void
  end

  # :nodoc:
  @[Link("wayland-cursor")]
  lib LibWaylandCursor
    struct CursorImage
      width : UInt32
      height : UInt32
      hotspot_x : UInt32
      hotspot_y : UInt32
      delay : UInt32
    end

    struct Cursor
      image_count : UInt32
      images : CursorImage**
      name : UInt8*
    end

    fun wl_cursor_theme_load(name : UInt8*, size : Int32, shm : Void*) : Void*
    fun wl_cursor_theme_destroy(theme : Void*) : Void
    fun wl_cursor_theme_get_cursor(theme : Void*, name : UInt8*) : Cursor*
    fun wl_cursor_image_get_buffer(image : CursorImage*) : Void*
  end

  # :nodoc:
  @[Link("wayland-egl")]
  lib LibWaylandEGL
    fun wl_egl_window_create(surface : Void*, width : Int32, height : Int32) : Void*
    fun wl_egl_window_destroy(window : Void*) : Void
    fun wl_egl_window_resize(window : Void*, width : Int32, height : Int32, dx : Int32, dy : Int32) : Void
  end

  # :nodoc:
  lib LibSys
    struct PollFd
      fd : Int32
      events : Int16
      revents : Int16
    end

    POLLIN  = 0x001_i16
    POLLOUT = 0x004_i16
    POLLERR = 0x008_i16
    POLLHUP = 0x010_i16

    MFD_CLOEXEC  = 0x0001_u32
    EFD_CLOEXEC  =  0o2000000
    EFD_NONBLOCK =     0o4000
    O_CLOEXEC    =  0o2000000
    O_NONBLOCK   =     0o4000
    F_SETFL      =          4
    F_GETFL      =          3
    PROT_READ    =          1
    PROT_WRITE   =          2
    MAP_PRIVATE  =          2
    MAP_SHARED   =          1

    fun poll(fds : PollFd*, count : LibC::ULong, timeout : Int32) : Int32
    fun memfd_create(name : UInt8*, flags : UInt32) : Int32
  end
end
