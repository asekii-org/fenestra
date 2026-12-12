module Fenestra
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
    fun dup(fd : Int32) : Int32
    fun memfd_create(name : UInt8*, flags : UInt32) : Int32
  end
end
