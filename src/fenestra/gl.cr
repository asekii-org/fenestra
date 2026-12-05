module Fenestra
  # The graphics API of a window's context.
  enum GLApi
    OpenGL
    OpenGLES
  end

  # The profile of an OpenGL context.
  enum GLProfile
    Core
    Compatibility
  end

  # Returns what a window's OpenGL context needs: the API and version,
  # the profile, bits of depth and stencil, samples per pixel for
  # multisampling (0: none), an alpha channel and a debug context.
  record GLHints, api : GLApi = GLApi::OpenGL, major : Int32 = 3, minor : Int32 = 3,
    profile : GLProfile = GLProfile::Core, depth : Int32 = 24, stencil : Int32 = 8, samples : Int32 = 0,
    alpha : Bool = true, debug : Bool = false

  # Returns the address of the OpenGL or OpenGL ES function *name*, for
  # loading functions while a window's context is current; null when the
  # driver has none.
  def self.gl_proc_address(name : String) : Void*
    LibEGL.eglGetProcAddress(name)
  end

  # :nodoc:
  # The few GL functions the library itself calls, loaded through EGL.
  module GL
    TEXTURE_2D            = 0x0DE1_u32
    FRAMEBUFFER           = 0x8D40_u32
    READ_FRAMEBUFFER      = 0x8CA8_u32
    READ_FRAMEBUFFER_BIND = 0x8CAA_u32
    TEXTURE_BINDING_2D    = 0x8069_u32
    COLOR_ATTACHMENT0     = 0x8CE0_u32
    RGBA                  = 0x1908_u32
    UNSIGNED_BYTE         = 0x1401_u32
    PACK_ALIGNMENT        = 0x0D05_u32
    BACK                  = 0x0405_u32
    READ_BUFFER           = 0x0C02_u32

    macro function(name, crystal, *types)
      @@{{ crystal.id }} : Proc({{ types.splat }})?

      def self.{{ crystal.id }}
        @@{{ crystal.id }} ||= begin
          ptr = LibEGL.eglGetProcAddress({{ name }})
          raise Error.new("The driver has no #{{{ name }}}") if ptr.null?
          Proc({{ types.splat }}).new(ptr, Pointer(Void).null)
        end
      end
    end

    function "glGenTextures", gen_textures, Int32, Pointer(UInt32), Nil
    function "glDeleteTextures", delete_textures, Int32, Pointer(UInt32), Nil
    function "glBindTexture", bind_texture, UInt32, UInt32, Nil
    function "glEGLImageTargetTexture2DOES", image_target_texture, UInt32, Pointer(Void), Nil
    function "glGenFramebuffers", gen_framebuffers, Int32, Pointer(UInt32), Nil
    function "glDeleteFramebuffers", delete_framebuffers, Int32, Pointer(UInt32), Nil
    function "glBindFramebuffer", bind_framebuffer, UInt32, UInt32, Nil
    function "glFramebufferTexture2D", framebuffer_texture, UInt32, UInt32, UInt32, UInt32, Int32, Nil
    function "glReadPixels", read_pixels, Int32, Int32, Int32, Int32, UInt32, UInt32, Pointer(Void), Nil
    function "glPixelStorei", pixel_store, UInt32, Int32, Nil
    function "glGetIntegerv", get_integer, UInt32, Pointer(Int32), Nil
    function "glReadBuffer", read_buffer, UInt32, Nil
    function "glFinish", finish, Nil

    # Reads the bound read framebuffer's *width* x *height* pixels as
    # RGBA rows, top row first, alpha not premultiplied.
    def self.read(width : Int32, height : Int32) : Bytes
      bytes = Bytes.new(width * height * 4)
      pixel_store.call(PACK_ALIGNMENT, 1)
      read_pixels.call(0, 0, width, height, RGBA, UNSIGNED_BYTE, bytes.to_unsafe.as(Void*))
      stride = width * 4
      row = Bytes.new(stride)
      (height // 2).times do |y|
        top = bytes[y * stride, stride]
        bottom = bytes[(height - 1 - y) * stride, stride]
        row.copy_from(top)
        top.copy_from(bottom)
        bottom.copy_from(row)
      end
      Pixels.unpremultiply(bytes)
      bytes
    end
  end

  # :nodoc:
  module Pixels
    # Divides color by alpha in RGBA *bytes*, in place.
    def self.unpremultiply(bytes : Bytes) : Nil
      i = 0
      while i < bytes.size
        a = bytes[i + 3]
        if a != 0 && a != 255
          3.times { |c| bytes[i + c] = Math.min(255, (bytes[i + c].to_i * 255 + a // 2) // a).to_u8 }
        end
        i += 4
      end
    end

    # Writes straight RGBA *src* as premultiplied little-endian ARGB, the
    # memory order of `WL_SHM_FORMAT_ARGB8888`.
    def self.to_argb(src : Bytes, dst : Pointer(UInt8)) : Nil
      i = 0
      while i < src.size
        r = src[i].to_u32
        g = src[i + 1].to_u32
        b = src[i + 2].to_u32
        a = src[i + 3].to_u32
        if a != 255
          r = (r * a + 127) // 255
          g = (g * a + 127) // 255
          b = (b * a + 127) // 255
        end
        dst[i] = b.to_u8
        dst[i + 1] = g.to_u8
        dst[i + 2] = r.to_u8
        dst[i + 3] = a.to_u8
        i += 4
      end
    end

    # Reads premultiplied little-endian ARGB back as straight RGBA.
    def self.from_argb(src : Pointer(UInt8), size : Int32) : Bytes
      bytes = Bytes.new(size)
      i = 0
      while i < size
        bytes[i] = src[i + 2]
        bytes[i + 1] = src[i + 1]
        bytes[i + 2] = src[i]
        bytes[i + 3] = src[i + 3]
        i += 4
      end
      unpremultiply(bytes)
      bytes
    end
  end

  # :nodoc:
  # The EGL display on the Wayland connection: window contexts and a
  # context of its own for reading dma-bufs back.
  class Egl
    getter display : LibEGL::Display
    @reader = Pointer(Void).null

    def initialize(wl_display : Void*)
      @display = LibEGL.eglGetPlatformDisplay(LibEGL::PLATFORM_WAYLAND_KHR, wl_display, Pointer(LibC::Long).null)
      raise Error.new("No EGL display for the Wayland connection") if @display.null?
      major = minor = 0
      raise Error.new("Cannot initialize EGL (error 0x#{LibEGL.eglGetError.to_s(16)})") if LibEGL.eglInitialize(@display, pointerof(major), pointerof(minor)) == 0
    end

    # Creates a context and window surface on *native*, a `wl_egl_window`.
    # ameba:disable Metrics/CyclomaticComplexity
    def window(hints : GLHints, native : Void*) : {LibEGL::Context, LibEGL::Surface}
      es = hints.api.open_gles?
      LibEGL.eglBindAPI(es ? LibEGL::OPENGL_ES_API : LibEGL::OPENGL_API)
      renderable = es ? (hints.major >= 3 ? LibEGL::OPENGL_ES3_BIT : LibEGL::OPENGL_ES2_BIT) : LibEGL::OPENGL_BIT
      attributes = [LibEGL::SURFACE_TYPE, LibEGL::WINDOW_BIT, LibEGL::RENDERABLE_TYPE, renderable,
                    LibEGL::RED_SIZE, 8, LibEGL::GREEN_SIZE, 8, LibEGL::BLUE_SIZE, 8,
                    LibEGL::ALPHA_SIZE, hints.alpha ? 8 : 0, LibEGL::DEPTH_SIZE, hints.depth,
                    LibEGL::STENCIL_SIZE, hints.stencil]
      attributes.concat([LibEGL::SAMPLE_BUFFERS, 1, LibEGL::SAMPLES, hints.samples]) if hints.samples > 0
      attributes << LibEGL::NONE
      config = Pointer(Void).null
      count = 0
      if LibEGL.eglChooseConfig(@display, attributes.to_unsafe, pointerof(config), 1, pointerof(count)) == 0 || count == 0
        raise Error.new("No EGL configuration matches #{hints}")
      end
      context_attributes = [LibEGL::CONTEXT_MAJOR, hints.major, LibEGL::CONTEXT_MINOR, hints.minor]
      unless es
        mask = hints.profile.core? ? LibEGL::CORE_PROFILE_BIT : LibEGL::COMPAT_PROFILE_BIT
        context_attributes.concat([LibEGL::CONTEXT_PROFILE_MASK, mask])
      end
      context_attributes.concat([LibEGL::CONTEXT_DEBUG, 1]) if hints.debug
      context_attributes << LibEGL::NONE
      context = LibEGL.eglCreateContext(@display, config, Pointer(Void).null, context_attributes.to_unsafe)
      raise Error.new("Cannot create an EGL context for #{hints} (error 0x#{LibEGL.eglGetError.to_s(16)})") if context.null?
      surface = LibEGL.eglCreatePlatformWindowSurface(@display, config, native, Pointer(LibC::Long).null)
      if surface.null?
        LibEGL.eglDestroyContext(@display, context)
        raise Error.new("Cannot create an EGL window surface (error 0x#{LibEGL.eglGetError.to_s(16)})")
      end
      {context, surface}
    end

    # Reads *buffer* as RGBA rows, top row first, alpha not premultiplied;
    # the caller's current context stays current.
    def read(buffer : Dmabuf) : Bytes?
      saved = {LibEGL.eglGetCurrentDisplay, LibEGL.eglGetCurrentSurface(LibEGL::DRAW),
               LibEGL.eglGetCurrentSurface(LibEGL::READ), LibEGL.eglGetCurrentContext}
      begin
        return unless make_reader_current
        image = import(buffer)
        return if image.null?
        texture = 0_u32
        framebuffer = 0_u32
        GL.gen_textures.call(1, pointerof(texture))
        GL.bind_texture.call(GL::TEXTURE_2D, texture)
        GL.image_target_texture.call(GL::TEXTURE_2D, image)
        GL.gen_framebuffers.call(1, pointerof(framebuffer))
        GL.bind_framebuffer.call(GL::FRAMEBUFFER, framebuffer)
        GL.framebuffer_texture.call(GL::FRAMEBUFFER, GL::COLOR_ATTACHMENT0, GL::TEXTURE_2D, texture, 0)
        bytes = GL.read(buffer.width, buffer.height)
        # Rows of a dma-buf come top first, `GL.read` flipped them.
        flip(bytes, buffer.width, buffer.height)
        GL.bind_framebuffer.call(GL::FRAMEBUFFER, 0_u32)
        GL.delete_framebuffers.call(1, pointerof(framebuffer))
        GL.delete_textures.call(1, pointerof(texture))
        LibEGL.eglDestroyImage(@display, image)
        bytes
      ensure
        if saved[3].null?
          LibEGL.eglMakeCurrent(@display, Pointer(Void).null, Pointer(Void).null, Pointer(Void).null)
        else
          LibEGL.eglMakeCurrent(saved[0], saved[1], saved[2], saved[3])
        end
      end
    end

    private def make_reader_current : Bool
      if @reader.null?
        LibEGL.eglBindAPI(LibEGL::OPENGL_API)
        attributes = [LibEGL::NONE]
        @reader = LibEGL.eglCreateContext(@display, Pointer(Void).null, Pointer(Void).null, attributes.to_unsafe)
        return false if @reader.null?
      end
      LibEGL.eglMakeCurrent(@display, Pointer(Void).null, Pointer(Void).null, @reader) != 0
    end

    private def import(buffer : Dmabuf) : LibEGL::Image
      attributes = [LibEGL::WIDTH, buffer.width, LibEGL::HEIGHT, buffer.height,
                    LibEGL::LINUX_DRM_FOURCC, buffer.fourcc.to_i64, LibEGL::IMAGE_PRESERVED, 1] of Int64
      buffer.planes.each_with_index do |plane, i|
        fd, offset, pitch, lo, hi = LibEGL::PLANE_ATTRIBUTES[i]
        attributes.concat([fd.to_i64, plane.fd.to_i64, offset.to_i64, plane.offset.to_i64, pitch.to_i64,
                           plane.stride.to_i64])
        unless buffer.modifier == Dmabuf::INVALID_MODIFIER
          attributes.concat([lo.to_i64, (buffer.modifier & 0xffffffff).to_i64, hi.to_i64,
                             (buffer.modifier >> 32).to_i64])
        end
      end
      attributes << LibEGL::NONE.to_i64
      LibEGL.eglCreateImage(@display, Pointer(Void).null, LibEGL::LINUX_DMA_BUF, Pointer(Void).null,
        attributes.to_unsafe.as(LibC::Long*))
    end

    private def flip(bytes : Bytes, width : Int32, height : Int32) : Nil
      stride = width * 4
      row = Bytes.new(stride)
      (height // 2).times do |y|
        top = bytes[y * stride, stride]
        bottom = bytes[(height - 1 - y) * stride, stride]
        row.copy_from(top)
        top.copy_from(bottom)
        bottom.copy_from(row)
      end
    end

    def finalize
      LibEGL.eglDestroyContext(@display, @reader) unless @reader.null?
    end
  end
end
