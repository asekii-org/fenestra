module Fenestra
  # :nodoc:
  # A buffer of premultiplied ARGB pixels in shared memory.
  class ShmBuffer
    # Whether the compositor still reads the buffer. Apart from the buffer, so
    # that the release callback does not need `self` in the constructor.
    private class Usage
      property? busy = false
    end

    getter width : Int32
    getter height : Int32
    getter buffer : Wayland::Protocol::WlBuffer
    @usage : Usage
    @data : Pointer(UInt8)
    @size : Int32

    def initialize(shm : Wayland::Protocol::WlShm, queue : Wayland::QueueHandle(WindowUtil::Window::App),
                   @width : Int32, @height : Int32)
      usage = @usage = Usage.new
      @size = @width * @height * 4
      fd = LibSys.memfd_create("fenestra", LibSys::MFD_CLOEXEC)
      raise Error.new("Cannot create shared memory: #{Errno.value.message}") if fd < 0
      begin
        raise Error.new("Cannot size shared memory: #{Errno.value.message}") if LibC.ftruncate(fd, @size.to_i64) != 0
        data = LibC.mmap(Pointer(Void).null, @size, LibSys::PROT_READ | LibSys::PROT_WRITE, LibSys::MAP_SHARED, fd, 0)
        raise Error.new("Cannot map shared memory: #{Errno.value.message}") if data.address == UInt64::MAX
        @data = data.as(UInt8*)
        pool = shm.create_pool(fd, @size, Wayland::NoopData.new)
        @buffer = pool.create_buffer(0, @width, @height, @width * 4,
          Wayland::Protocol::WlShm::Format::Argb8888, queue) do |_, _, event|
          usage.busy = false if event.is_a?(Wayland::Protocol::WlBuffer::Event::Release)
        end
        pool.destroy
      ensure
        LibC.close(fd)
      end
    end

    def busy? : Bool
      @usage.busy?
    end

    # Marks the buffer free when it was never shown.
    def release : Nil
      @usage.busy = false
    end

    # Copies straight RGBA *rgba* in and marks the buffer in use until the
    # compositor releases it.
    def write(rgba : Bytes) : Nil
      Pixels.to_argb(rgba, @data)
      @usage.busy = true
    end

    # Reads the pixels back as straight RGBA.
    def read : Bytes
      Pixels.from_argb(@data, @size)
    end

    def destroy : Nil
      @buffer.destroy
      LibC.munmap(@data.as(Void*), @size)
    end
  end
end
