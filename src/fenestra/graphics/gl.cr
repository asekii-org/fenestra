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
    GfxUtil::EGL.proc_address(name)
  end

  # :nodoc:
  alias LibEGL = GfxUtil::LibEGL

  # :nodoc:
  alias GL = GfxUtil::GL

  # :nodoc:
  # Loads the `GfxUtil::GL` functions the library calls, once a context is
  # current.
  def self.load_gl : Nil
    GfxUtil::GL.load { |name| GfxUtil::EGL.proc_address(name) } unless GfxUtil::GL.loaded?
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
      @display = LibEGL.eglGetPlatformDisplay(LibEGL::PLATFORM_WAYLAND_KHR, wl_display, Pointer(LibC::SSizeT).null)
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
      context_attributes = [LibEGL::CONTEXT_MAJOR_VERSION, hints.major, LibEGL::CONTEXT_MINOR_VERSION, hints.minor]
      unless es
        mask = hints.profile.core? ? LibEGL::CONTEXT_OPENGL_CORE_PROFILE_BIT : LibEGL::CONTEXT_OPENGL_COMPATIBILITY_PROFILE_BIT
        context_attributes.concat([LibEGL::CONTEXT_OPENGL_PROFILE_MASK, mask])
      end
      context_attributes.concat([LibEGL::CONTEXT_OPENGL_DEBUG, 1]) if hints.debug
      context_attributes << LibEGL::NONE
      context = LibEGL.eglCreateContext(@display, config, Pointer(Void).null, context_attributes.to_unsafe)
      raise Error.new("Cannot create an EGL context for #{hints} (error 0x#{LibEGL.eglGetError.to_s(16)})") if context.null?
      surface = LibEGL.eglCreatePlatformWindowSurface(@display, config, native, Pointer(LibC::SSizeT).null)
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
        Fenestra.load_gl
        raise Error.new("The driver has no glEGLImageTargetTexture2DOES") unless GL.loaded?(GL::Command::EGLImageTargetTexture2DOES)
        image = import(buffer)
        return if image.null?
        texture = 0_u32
        framebuffer = 0_u32
        GL.gen_textures(1, pointerof(texture))
        GL.bind_texture(GL::TEXTURE_2D, texture)
        GL.egl_image_target_texture2d_oes(GL::TEXTURE_2D, image)
        GL.gen_framebuffers(1, pointerof(framebuffer))
        GL.bind_framebuffer(GL::FRAMEBUFFER, framebuffer)
        GL.framebuffer_texture2d(GL::FRAMEBUFFER, GL::COLOR_ATTACHMENT0, GL::TEXTURE_2D, texture, 0)
        bytes = GL.read_rgba(buffer.width, buffer.height, framebuffer, unpremultiply: true)
        # Rows of a dma-buf come top first, `GL.read_rgba` flipped them.
        flip(bytes, buffer.width, buffer.height)
        GL.bind_framebuffer(GL::FRAMEBUFFER, 0)
        GL.delete_framebuffers(1, pointerof(framebuffer))
        GL.delete_textures(1, pointerof(texture))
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
                    LibEGL::LINUX_DRM_FOURCC_EXT, buffer.fourcc.to_i64, LibEGL::IMAGE_PRESERVED_KHR, 1] of Int64
      buffer.planes.each_with_index do |plane, i|
        fd, offset, pitch = LibEGL::DMA_BUF_PLANES[i]
        lo, hi = LibEGL::DMA_BUF_MODIFIERS[i]
        attributes.concat([fd.to_i64, plane.fd.to_i64, offset.to_i64, plane.offset.to_i64, pitch.to_i64,
                           plane.stride.to_i64])
        unless buffer.modifier == Dmabuf::INVALID_MODIFIER
          attributes.concat([lo.to_i64, (buffer.modifier & 0xffffffff).to_i64, hi.to_i64,
                             (buffer.modifier >> 32).to_i64])
        end
      end
      attributes << LibEGL::NONE.to_i64
      LibEGL.eglCreateImage(@display, Pointer(Void).null, LibEGL::LINUX_DMA_BUF_EXT, Pointer(Void).null,
        attributes.to_unsafe.as(LibC::SSizeT*))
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
