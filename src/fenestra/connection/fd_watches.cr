module Fenestra
  class Connection
    # The file descriptors `#pump` polls besides the display: queued
    # writes and watched descriptors.
    private class FdWatches
      # A pending write to a non-blocking descriptor, closed when done.
      private class Write
        getter fd : Int32
        getter bytes : Bytes
        property offset = 0

        def initialize(@fd : Int32, @bytes : Bytes)
        end
      end

      @writes = [] of Write
      @watches = {} of Int32 => {Ready, Proc(Ready, Nil)}

      def queue_write(fd : Int32, bytes : Bytes) : Nil
        @writes << Write.new(fd, bytes)
      end

      def watch(fd : Int32, ready : Ready, block : Ready ->) : Nil
        @watches[fd] = {ready, block}
      end

      def unwatch(fd : Int32) : Nil
        @watches.delete(fd)
      end

      # Appends the poll entries of the writes and watches to *fds*;
      # returns what `#dispatch` needs to match them up.
      def poll_fds(fds : Array(LibSys::PollFd)) : {Int32, Int32, Array(Int32)}
        first = fds.size
        @writes.each { |w| fds << LibSys::PollFd.new(fd: w.fd, events: LibSys::POLLOUT) }
        watched = @watches.keys
        watched.each { |fd| fds << LibSys::PollFd.new(fd: fd, events: poll_events(@watches[fd][0])) }
        {first, @writes.size, watched}
      end

      # Writes to the ready descriptors and calls the watches whose
      # descriptors are ready; returns whether any watch was called.
      def dispatch(fds : Array(LibSys::PollFd), polled : {Int32, Int32, Array(Int32)}) : Bool
        first, writes, watched = polled
        write_pending(fds, first, writes)
        notify(fds, first + writes, watched)
      end

      private def poll_events(ready : Ready) : Int16
        events = 0_i16
        events |= LibSys::POLLIN if ready.read?
        events |= LibSys::POLLOUT if ready.write?
        events
      end

      private def notify(fds : Array(LibSys::PollFd), first : Int32, watched : Array(Int32)) : Bool
        called = false
        watched.each_with_index do |fd, i|
          revents = fds[first + i].revents
          next if revents == 0
          next unless entry = @watches[fd]?
          got = Ready::None
          got |= Ready::Read if revents & LibSys::POLLIN != 0
          got |= Ready::Write if revents & LibSys::POLLOUT != 0
          got |= Ready::Hangup if revents & (LibSys::POLLHUP | LibSys::POLLERR) != 0
          called = true
          entry[1].call(got)
        end
        called
      end

      private def write_pending(fds : Array(LibSys::PollFd), first : Int32, writes : Int32) : Nil
        finished = [] of Write
        # Writes queued while dispatching have no poll entry yet.
        @writes.first(writes).each_with_index do |w, i|
          next if fds[first + i].revents == 0
          n = LibC.write(w.fd, (w.bytes + w.offset).to_unsafe.as(Void*), w.bytes.size - w.offset)
          w.offset += n if n > 0
          finished << w if n < 0 && Errno.value != Errno::EAGAIN || w.offset >= w.bytes.size
        end
        finished.each do |w|
          LibC.close(w.fd)
          @writes.delete(w)
        end
      end
    end
  end
end
