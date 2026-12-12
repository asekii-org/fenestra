require "./sys"

module Fenestra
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
end
