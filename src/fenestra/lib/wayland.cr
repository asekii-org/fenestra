require "./sys"

module Fenestra
  # :nodoc:
  alias Wayland = WindowUtil::Wayland

  # :nodoc:
  @[Link("wayland-egl")]
  lib LibWaylandEGL
    fun wl_egl_window_create(surface : Void*, width : Int32, height : Int32) : Void*
    fun wl_egl_window_destroy(window : Void*) : Void
    fun wl_egl_window_resize(window : Void*, width : Int32, height : Int32, dx : Int32, dy : Int32) : Void
  end
end
