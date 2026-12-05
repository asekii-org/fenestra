module Fenestra
  class Connection
    # The seat's data device: the clipboard and drags in and out.
    private class DataDevice
      # Data another client offers: the clipboard or a drag.
      private class Offer
        getter proxy : Wayland::WlDataOffer
        getter mimes = [] of String
        property actions = 0_u32
        property accepted : String?

        def initialize(@proxy : Wayland::WlDataOffer)
        end
      end

      @device : Wayland::WlDataDevice
      @offers = {} of UInt64 => Offer
      @selection : Offer?
      @drag : Offer?
      @drag_window : Surface?
      @drag_x = 0.0
      @drag_y = 0.0
      @dropped = false
      @source : Wayland::WlDataSource?
      @drag_source : Wayland::WlDataSource?
      @drag_serial = 0_u32
      # The drop a window holds (`Surface#hold_drops?`).
      @held_drop : Offer?
      @held_window : Surface?
      # Offers being read, by the read end of their pipe.
      @reads = {} of Int32 => Offer
      @read_buffer = Bytes.new(65536)
      @own_text : String?

      def initialize(@connection : Connection, @manager : Wayland::WlDataDeviceManager, seat : Wayland::WlSeat)
        @device = @manager.get_data_device(seat)
        @device.on_event { |opcode, args| event(opcode, args) }
      end

      def forget(window : Surface) : Nil
        @drag_window = nil if @drag_window.same?(window)
      end

      # Returns the clipboard's text, nil when it holds none.
      def clipboard : String?
        return @own_text if @source
        return unless offer = @selection
        mime = text_mime(offer) || return
        receive(offer, mime).try { |bytes| String.new(bytes) }
      end

      # Offers *text* as the clipboard's content.
      def set_clipboard(text : String, serial : UInt32) : Nil
        @source.try &.destroy
        source = @manager.create_data_source
        {"text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "TEXT", "STRING"}.each { |m| source.offer(m) }
        source.on_event do |opcode, args|
          case opcode
          when Wayland::WlDataSource::ON_SEND
            fd = args[1].h
            if own = @own_text
              LibC.fcntl(fd, LibSys::F_SETFL, LibC.fcntl(fd, LibSys::F_GETFL, 0) | LibSys::O_NONBLOCK)
              @connection.queue_write(fd, own.to_slice)
            else
              LibC.close(fd)
            end
          when Wayland::WlDataSource::ON_CANCELLED
            source.destroy
            if @source.same?(source)
              @source = nil
              @own_text = nil
            end
          end
        end
        @source = source
        @own_text = text
        @device.set_selection(source, serial)
        @connection.flush
      end

      # Starts dragging *text* and the files *paths* out of *window*, which
      # must hold the pointer with a button down; returns false when it
      # cannot start.
      def start_drag(window : Surface, text : String?, paths : Array(String), serial : UInt32) : Bool
        return false if text.nil? && paths.empty?
        payload = {} of String => Bytes
        unless paths.empty?
          payload["text/uri-list"] = paths.join { |path| Connection.file_uri(path) + "\r\n" }.to_slice
        end
        plain = (text || paths.join('\n')).to_slice
        {"text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "TEXT", "STRING"}.each { |m| payload[m] = plain }
        begin_drag(window, payload.keys, DragAction::Copy, serial) do |event|
          if request = event.request
            payload[request.mime]?.try { |bytes| request.reply(bytes) } || request.fail
          end
        end
      end

      # Starts dragging data of the types *mimes* out of *window*, reporting
      # to it with `DragSourceEvent`s.
      def offer_drag(window : Surface, mimes : Array(String), actions : DragAction, serial : UInt32) : Bool
        return false if mimes.empty?
        begin_drag(window, mimes, actions, serial) { |event| window.push(event) }
      end

      private def begin_drag(window : Surface, mimes : Array(String), actions : DragAction, serial : UInt32,
                             &handler : DragSourceEvent ->) : Bool
        @drag_source.try &.destroy
        source = @manager.create_data_source
        mimes.each { |m| source.offer(m) }
        source.set_actions(actions.value.to_u32) if source.version >= 3
        source.on_event do |opcode, args|
          case opcode
          when Wayland::WlDataSource::ON_TARGET
            handler.call(DragSourceEvent.new(DragStatus::Target, Wayland.string(args, 0)))
          when Wayland::WlDataSource::ON_SEND
            fd = args[1].h
            LibC.fcntl(fd, LibSys::F_SETFL, LibC.fcntl(fd, LibSys::F_GETFL, 0) | LibSys::O_NONBLOCK)
            request = DragRequest.new(Wayland.string(args, 0) || "", fd, @connection)
            handler.call(DragSourceEvent.new(DragStatus::Request, request.mime, request: request))
          when Wayland::WlDataSource::ON_ACTION
            handler.call(DragSourceEvent.new(DragStatus::Action, action: DragAction.new(args[0].u.to_i32)))
          when Wayland::WlDataSource::ON_DND_DROP_PERFORMED
            handler.call(DragSourceEvent.new(DragStatus::Dropped))
          when Wayland::WlDataSource::ON_CANCELLED, Wayland::WlDataSource::ON_DND_FINISHED
            source.destroy
            @drag_source = nil if @drag_source.same?(source)
            done = opcode == Wayland::WlDataSource::ON_CANCELLED ? DragStatus::Cancelled : DragStatus::Finished
            handler.call(DragSourceEvent.new(done))
          end
        end
        @drag_source = source
        @device.start_drag(source, window.surface, nil, serial)
        @connection.flush
        true
      end

      private def text_mime(offer : Offer) : String?
        {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"}.find { |m| offer.mimes.includes?(m) }
      end

      # Reads what *offer* holds as *mime*; nil when it sends nothing
      # within two seconds.
      private def receive(offer : Offer, mime : String) : Bytes?
        fds = uninitialized Int32[2]
        return if LibC.pipe2(fds, LibSys::O_CLOEXEC) != 0
        offer.proxy.receive(mime, fds[1])
        LibC.close(fds[1])
        @connection.flush
        io = IO::Memory.new
        buffer = uninitialized UInt8[65536]
        deadline = Fenestra.now_ms + 2000.0
        begin
          loop do
            left = (deadline - Fenestra.now_ms).to_i
            return if left <= 0
            poll = LibSys::PollFd.new(fd: fds[0], events: LibSys::POLLIN)
            next if LibSys.poll(pointerof(poll), 1, left) <= 0
            n = LibC.read(fds[0], buffer.to_unsafe.as(Void*), buffer.size)
            break if n == 0
            return if n < 0 && Errno.value != Errno::EINTR
            io.write(buffer.to_slice[0, n]) if n > 0
          end
        ensure
          LibC.close(fds[0])
        end
        io.to_slice
      end

      # ameba:disable Metrics/CyclomaticComplexity
      private def event(opcode : UInt32, args : Wayland::Args) : Nil
        case opcode
        when Wayland::WlDataDevice::ON_DATA_OFFER
          offer = Offer.new(Wayland::WlDataOffer.new(args[0].o))
          offer.proxy.on_event do |op, a|
            case op
            when Wayland::WlDataOffer::ON_OFFER          then offer.mimes << (Wayland.string(a, 0) || "")
            when Wayland::WlDataOffer::ON_SOURCE_ACTIONS then offer.actions = a[0].u
            end
          end
          @offers[offer.proxy.to_unsafe.address] = offer
        when Wayland::WlDataDevice::ON_ENTER
          drag = offer(args[4].o)
          @drag = drag
          @dropped = false
          @drag_window = @connection.window(args[1].o)
          @drag_x = Wayland.fixed(args[2].i)
          @drag_y = Wayland.fixed(args[3].i)
          @drag_serial = args[0].u
          return unless drag
          mime = drop_mime(drag)
          accept(drag, mime, DragAction::Copy | DragAction::Move, DragAction::Copy)
          @drag_window.try &.push(drag_event(DragPhase::Enter, drag))
        when Wayland::WlDataDevice::ON_MOTION
          @drag_x = Wayland.fixed(args[1].i)
          @drag_y = Wayland.fixed(args[2].i)
          if (w = @drag_window) && (drag = @drag)
            w.push(drag_event(DragPhase::Move, drag))
          end
        when Wayland::WlDataDevice::ON_LEAVE
          unless @dropped
            if (w = @drag_window) && (drag = @drag)
              w.push(drag_event(DragPhase::Leave, drag))
            end
            @drag.try { |d| discard(d) }
          end
          @drag = nil
          @drag_window = nil
          @dropped = false
        when Wayland::WlDataDevice::ON_DROP
          drop
        when Wayland::WlDataDevice::ON_SELECTION
          selection = offer(args[0].o)
          @selection.try { |s| discard(s) unless s.same?(selection) || s.same?(@drag) }
          @selection = selection
          # Offers that became neither selection nor drag are spent, unless
          # held or being read.
          @offers.values.each do |o|
            discard(o) unless o.same?(@selection) || o.same?(@drag) || o.same?(@held_drop) || @reads.values.any?(&.same?(o))
          end
        end
      end

      private def offer(pointer : Void*) : Offer?
        pointer.null? ? nil : @offers[pointer.address]?
      end

      private def discard(offer : Offer) : Nil
        @reads.select { |_, o| o.same?(offer) }.each_key { |fd| stop_read(fd) }
        @offers.delete(offer.proxy.to_unsafe.address)
        offer.proxy.destroy unless offer.proxy.destroyed?
      end

      private def drop_mime(offer : Offer) : String?
        offer.mimes.includes?("text/uri-list") ? "text/uri-list" : text_mime(offer)
      end

      private def drag_event(phase : DragPhase, drag : Offer) : DragEvent
        DragEvent.new(phase, @drag_x, @drag_y, drag.mimes.includes?("text/uri-list"), drag.mimes,
          DragAction.new((drag.actions & 7).to_i32))
      end

      private def accept(drag : Offer, mime : String?, actions : DragAction, preferred : DragAction) : Nil
        drag.accepted = mime
        drag.proxy.accept(@drag_serial, mime)
        if drag.proxy.version >= 3
          drag.proxy.set_actions(mime ? actions.value.to_u32 : 0_u32, mime ? preferred.value.to_u32 : 0_u32)
        end
        @connection.flush
      end

      def accept_drag(window : Surface, mime : String?, actions : DragAction, preferred : DragAction) : Nil
        return unless (drag = @drag) && @drag_window.same?(window)
        accept(drag, mime, actions, preferred)
      end

      private def drop : Nil
        @dropped = true
        return unless drag = @drag
        @drag = nil
        return discard(drag) unless window = @drag_window
        if window.hold_drops?
          @held_drop.try { |h| discard(h) }
          @held_drop = drag
          @held_window = window
          window.push(DropEvent.new(@drag_x, @drag_y, [] of String, nil, drag.mimes.dup, true))
        else
          take(drag, window, @drag_x, @drag_y)
        end
      end

      # Reads *drag* as files or text and queues the `DropEvent` on *window*.
      private def take(drag : Offer, window : Surface, x : Float64, y : Float64) : Nil
        unless mime = drop_mime(drag)
          discard(drag)
          return
        end
        read(drag, mime) do |bytes|
          drag.proxy.finish if drag.proxy.version >= 3 && drag.accepted
          discard(drag)
          next unless bytes
          text = String.new(bytes)
          if mime == "text/uri-list"
            paths, others = Connection.uri_list(text)
            window.push(DropEvent.new(x, y, paths, others.empty? ? nil : others.join('\n')))
          else
            window.push(DropEvent.new(x, y, [] of String, text))
          end
        end
      end

      private def held(window : Surface) : Offer?
        @held_drop if @held_window.same?(window)
      end

      def read_drop(window : Surface, mime : String, block : Bytes? ->) : Bool
        return false unless drag = held(window)
        read(drag, mime) { |bytes| block.call(bytes) }
        true
      end

      def finish_drop(window : Surface, action : DragAction) : Nil
        return unless drag = held(window)
        @held_drop = nil
        @held_window = nil
        drag.proxy.finish if drag.proxy.version >= 3 && drag.accepted && !action.none?
        discard(drag)
      end

      def take_drop(window : Surface) : Nil
        return unless drag = held(window)
        @held_drop = nil
        @held_window = nil
        take(drag, window, @drag_x, @drag_y)
      end

      # Reads what *offer* holds as *mime* without waiting, calling *block*
      # with it once the source closes its end; nil on failure.
      private def read(offer : Offer, mime : String, &block : Bytes? ->) : Nil
        fds = uninitialized Int32[2]
        if LibC.pipe2(fds, LibSys::O_CLOEXEC | LibSys::O_NONBLOCK) != 0
          block.call(nil)
          return
        end
        offer.proxy.receive(mime, fds[1])
        LibC.close(fds[1])
        @connection.flush
        fd = fds[0]
        io = IO::Memory.new
        @reads[fd] = offer
        @connection.watch(fd, Ready::Read, ->(_ready : Ready) do
          loop do
            n = LibC.read(fd, @read_buffer.to_unsafe.as(Void*), @read_buffer.size)
            if n > 0
              io.write(@read_buffer[0, n])
            elsif n == 0
              stop_read(fd)
              block.call(io.to_slice)
              break
            else
              break if Errno.value.in?(Errno::EAGAIN, Errno::EINTR)
              stop_read(fd)
              block.call(nil)
              break
            end
          end
          nil
        end)
      end

      private def stop_read(fd : Int32) : Nil
        return unless @reads.delete(fd)
        @connection.unwatch(fd)
        LibC.close(fd)
      end
    end
  end
end
