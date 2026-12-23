module Fenestra
  # :nodoc:
  # A buffer of premultiplied ARGB pixels in shared memory.
  class ShmBuffer
    getter width : Int32
    getter height : Int32
    getter? busy = false
    getter buffer : Wayland::WlBuffer
    @data : Pointer(UInt8)
    @size : Int32

    def initialize(shm : Wayland::WlShm, @width : Int32, @height : Int32)
      @size = @width * @height * 4
      fd = LibSys.memfd_create("fenestra", LibSys::MFD_CLOEXEC)
      raise Error.new("Cannot create shared memory: #{Errno.value.message}") if fd < 0
      begin
        raise Error.new("Cannot size shared memory: #{Errno.value.message}") if LibC.ftruncate(fd, @size.to_i64) != 0
        data = LibC.mmap(Pointer(Void).null, @size, LibSys::PROT_READ | LibSys::PROT_WRITE, LibSys::MAP_SHARED, fd, 0)
        raise Error.new("Cannot map shared memory: #{Errno.value.message}") if data.address == UInt64::MAX
        @data = data.as(UInt8*)
        pool = shm.create_pool(fd, @size)
        @buffer = pool.create_buffer(0, @width, @height, @width * 4, Wayland::WlShm::Format::ARGB8888)
        pool.destroy
      ensure
        LibC.close(fd)
      end
      @buffer.on_event { |opcode, _| @busy = false if opcode == Wayland::WlBuffer::ON_RELEASE }
    end

    # Copies straight RGBA *rgba* in and marks the buffer in use until the
    # compositor releases it.
    def write(rgba : Bytes) : Nil
      Pixels.to_argb(rgba, @data)
      @busy = true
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
