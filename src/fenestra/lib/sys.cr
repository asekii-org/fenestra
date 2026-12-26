require "wayland"

module Fenestra
  # :nodoc:
  lib LibSys
    POLLIN  = 0x001_i16
    POLLOUT = 0x004_i16

    MFD_CLOEXEC  = 0x0001_u32
    EFD_CLOEXEC  =  0o2000000
    EFD_NONBLOCK =     0o4000
    PROT_READ    =          1
    PROT_WRITE   =          2
    MAP_SHARED   =          1

    fun dup(fd : Int32) : Int32
    fun memfd_create(name : UInt8*, flags : UInt32) : Int32
  end
end
