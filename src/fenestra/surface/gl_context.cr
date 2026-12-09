module Fenestra
  abstract class Surface
    # A surface's OpenGL context with its EGL window and surface.
    private class GLContext
      @window : Void*
      @context : Void*
      @surface : Void*

      # Raises `Error` when the driver has no match for *hints*.
      def initialize(@egl : Egl, wl_surface : Wayland::WlSurface, width : Int32, height : Int32, hints : GLHints)
        @window = LibWaylandEGL.wl_egl_window_create(wl_surface.to_unsafe, width, height)
        raise Error.new("Cannot create a wl_egl_window") if @window.null?
        @context, @surface = begin
          @egl.window(hints, @window)
        rescue ex
          LibWaylandEGL.wl_egl_window_destroy(@window)
          raise ex
        end
      end

      def resize(width : Int32, height : Int32) : Nil
        LibWaylandEGL.wl_egl_window_resize(@window, width, height, 0, 0)
      end

      def make_current : Nil
        LibEGL.eglMakeCurrent(@egl.display, @surface, @surface, @context)
      end

      def swap : Nil
        LibEGL.eglSwapBuffers(@egl.display, @surface)
      end

      def interval=(interval : Int32) : Int32
        LibEGL.eglSwapInterval(@egl.display, interval)
        interval
      end

      # Returns the pixels of the default framebuffer.
      def read(width : Int32, height : Int32) : Bytes
        Fenestra.load_gl
        binding = 0
        GL.get_integerv(GL::FRAMEBUFFER_BINDING, pointerof(binding))
        bytes = GL.read_rgba(width, height, 0_u32, unpremultiply: true)
        GL.bind_framebuffer(GL::FRAMEBUFFER, binding)
        bytes
      end

      def destroy : Nil
        display = @egl.display
        if LibEGL.eglGetCurrentContext == @context
          LibEGL.eglMakeCurrent(display, Pointer(Void).null, Pointer(Void).null, Pointer(Void).null)
        end
        LibEGL.eglDestroySurface(display, @surface)
        LibEGL.eglDestroyContext(display, @context)
        LibWaylandEGL.wl_egl_window_destroy(@window)
      end
    end
  end
end
