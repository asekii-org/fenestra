module Fenestra
  # A GPU buffer shared as dma-buf file descriptors, for `Surface#present`.
  #
  # The caller owns the file descriptors and keeps them open while the
  # buffer is in use; `#close` lets go of the window's handle to it but
  # does not close them. A buffer shows in one window at a time.
  class Dmabuf
    # The modifier of buffers laid out the way the driver chose implicitly.
    INVALID_MODIFIER = 0x00ffffffffffffff_u64

    # One plane of the buffer: its file descriptor, the byte offset of its
    # first row and the bytes from one row to the next.
    record Plane, fd : Int32, offset : UInt32, stride : UInt32

    getter width : Int32
    getter height : Int32
    # The DRM fourcc of the pixel format, such as `ARGB8888`.
    getter fourcc : UInt32
    getter modifier : UInt64
    getter planes : Array(Plane)

    # DRM fourcc of 32-bit pixels with alpha: bytes B, G, R, A in memory.
    ARGB8888 = 0x34325241_u32
    # DRM fourcc of 32-bit pixels without alpha: bytes B, G, R, X in memory.
    XRGB8888 = 0x34325258_u32
    # DRM fourcc of 32-bit pixels with alpha: bytes R, G, B, A in memory.
    ABGR8888 = 0x34324241_u32
    # DRM fourcc of 32-bit pixels without alpha: bytes R, G, B, X in memory.
    XBGR8888 = 0x34324258_u32

    @wl_buffer : Wayland::Protocol::WlBuffer?
    @on_release : Proc(Nil)?

    # Describes a *width* x *height* buffer in *fourcc* format with up to
    # four *planes*; raises `ArgumentError` for no planes or more than four.
    def initialize(@width : Int32, @height : Int32, @fourcc : UInt32, @planes : Array(Plane),
                   @modifier : UInt64 = INVALID_MODIFIER)
      raise ArgumentError.new("A dma-buf has 1 to 4 planes, got #{@planes.size}") unless 1 <= @planes.size <= 4
    end

    # Lets go of the Wayland buffer made for it; it shows in no window
    # afterwards until presented again.
    def close : Nil
      @wl_buffer.try &.destroy
      @wl_buffer = nil
      @on_release = nil
    end

    protected def busy? : Bool
      !@on_release.nil?
    end

    # Ends this showing and tells the caller of `#wl_buffer`.
    protected def release : Nil
      callback = @on_release
      @on_release = nil
      callback.try &.call
    end

    # The Wayland buffer for it, made on first use; *on_release* runs when
    # the compositor lets go of this showing.
    protected def wl_buffer(connection : Connection, &on_release : ->) : Wayland::Protocol::WlBuffer
      @on_release = on_release
      @wl_buffer ||= begin
        dmabuf = connection.dmabuf || raise Error.new("The compositor does not take dma-bufs")
        params = dmabuf.create_params(Wayland::NoopData.new)
        @planes.each_with_index do |plane, i|
          params.add(plane.fd, i.to_u32, plane.offset, plane.stride, (@modifier >> 32).to_u32,
            (@modifier & 0xffffffff).to_u32)
        end
        buffer = params.create_immed(@width, @height, @fourcc,
          Wayland::Protocol::ZwpLinuxBufferParamsV1::Flags::None, connection.app.handle) do |_, _, event|
          release if event.is_a?(Wayland::Protocol::WlBuffer::Event::Release)
        end
        params.destroy
        buffer
      end
    end
  end
end
