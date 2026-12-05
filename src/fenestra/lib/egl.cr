module Fenestra
  # :nodoc:
  @[Link("EGL")]
  lib LibEGL
    alias Display = Void*
    alias Config = Void*
    alias Context = Void*
    alias Surface = Void*
    alias Image = Void*

    PLATFORM_WAYLAND_KHR = 0x31D8
    NONE                 = 0x3038
    SURFACE_TYPE         = 0x3033
    WINDOW_BIT           =    0x4
    RENDERABLE_TYPE      = 0x3040
    OPENGL_BIT           =    0x8
    OPENGL_ES2_BIT       =    0x4
    OPENGL_ES3_BIT       =   0x40
    RED_SIZE             = 0x3024
    GREEN_SIZE           = 0x3023
    BLUE_SIZE            = 0x3022
    ALPHA_SIZE           = 0x3021
    DEPTH_SIZE           = 0x3025
    STENCIL_SIZE         = 0x3026
    SAMPLE_BUFFERS       = 0x3032
    SAMPLES              = 0x3031
    OPENGL_API           = 0x30A2
    OPENGL_ES_API        = 0x30A0
    CONTEXT_MAJOR        = 0x3098
    CONTEXT_MINOR        = 0x30FB
    CONTEXT_PROFILE_MASK = 0x30FD
    CORE_PROFILE_BIT     =    0x1
    COMPAT_PROFILE_BIT   =    0x2
    CONTEXT_DEBUG        = 0x31B0
    DRAW                 = 0x3059
    READ                 = 0x305A

    LINUX_DMA_BUF    = 0x3270
    WIDTH            = 0x3057
    HEIGHT           = 0x3056
    LINUX_DRM_FOURCC = 0x3271
    IMAGE_PRESERVED  = 0x30D2
    # Attribute names of planes 0 to 3: fd, offset, pitch, modifier low, modifier high.
    PLANE_ATTRIBUTES = {
      {0x3272, 0x3273, 0x3274, 0x3443, 0x3444},
      {0x3275, 0x3276, 0x3277, 0x3445, 0x3446},
      {0x3278, 0x3279, 0x327A, 0x3447, 0x3448},
      {0x3440, 0x3441, 0x3442, 0x3449, 0x344A},
    }

    fun eglGetPlatformDisplay(platform : UInt32, native : Void*, attributes : LibC::Long*) : Display
    fun eglInitialize(display : Display, major : Int32*, minor : Int32*) : UInt32
    fun eglTerminate(display : Display) : UInt32
    fun eglBindAPI(api : UInt32) : UInt32
    fun eglChooseConfig(display : Display, attributes : Int32*, configs : Config*, size : Int32, count : Int32*) : UInt32
    fun eglCreateContext(display : Display, config : Config, share : Context, attributes : Int32*) : Context
    fun eglDestroyContext(display : Display, context : Context) : UInt32
    fun eglCreatePlatformWindowSurface(display : Display, config : Config, window : Void*,
                                       attributes : LibC::Long*) : Surface
    fun eglDestroySurface(display : Display, surface : Surface) : UInt32
    fun eglMakeCurrent(display : Display, draw : Surface, read : Surface, context : Context) : UInt32
    fun eglGetCurrentContext : Context
    fun eglGetCurrentSurface(which : Int32) : Surface
    fun eglGetCurrentDisplay : Display
    fun eglSwapBuffers(display : Display, surface : Surface) : UInt32
    fun eglSwapInterval(display : Display, interval : Int32) : UInt32
    fun eglGetProcAddress(name : UInt8*) : Void*
    fun eglCreateImage(display : Display, context : Context, target : UInt32, buffer : Void*,
                       attributes : LibC::Long*) : Image
    fun eglDestroyImage(display : Display, image : Image) : UInt32
    fun eglGetError : Int32
  end
end
