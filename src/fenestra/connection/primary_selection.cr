module Fenestra
  class Connection
    # The seat's primary selection: what was last selected, pasted with the
    # middle button.
    private class PrimarySelection
      # Data another client offers as the primary selection.
      private class Offer
        getter proxy : Wayland::ZwpPrimarySelectionOfferV1
        getter mimes = [] of String

        def initialize(@proxy : Wayland::ZwpPrimarySelectionOfferV1)
        end
      end

      @device : Wayland::ZwpPrimarySelectionDeviceV1
      @offers = {} of UInt64 => Offer
      @selection : Offer?
      @source : Wayland::ZwpPrimarySelectionSourceV1?
      # What the program itself selected, by MIME type.
      @own : Hash(String, Bytes)?

      def initialize(@connection : Connection, @manager : Wayland::ZwpPrimarySelectionDeviceManagerV1, seat : Wayland::WlSeat)
        @device = @manager.get_device(seat)
        @device.on_event { |opcode, args| event(opcode, args) }
      end

      # Returns the primary selection's text, nil when it holds none.
      def text : String?
        mime = Connection.text_mime(mimes) || return
        read(mime).try { |bytes| String.new(bytes) }
      end

      # Returns the types the primary selection holds.
      def mimes : Array(String)
        @own.try(&.keys) || @selection.try(&.mimes.dup) || [] of String
      end

      # Returns the primary selection's data as *mime*, nil when it has none.
      def read(mime : String) : Bytes?
        if own = @own
          return own[mime]?
        end
        return unless (offer = @selection) && offer.mimes.includes?(mime)
        @connection.receive { |fd| offer.proxy.receive(mime, fd) }
      end

      # Offers *data*, by MIME type, as the primary selection.
      def offer(data : Hash(String, Bytes)) : Nil
        @source.try &.destroy
        source = @manager.create_source
        data.each_key { |m| source.offer(m) }
        source.on_event do |opcode, args|
          case opcode
          when Wayland::ZwpPrimarySelectionSourceV1::ON_SEND
            fd = args[1].h
            if bytes = data[Wayland.string(args, 0) || ""]?
              @connection.send(fd, bytes)
            else
              LibC.close(fd)
            end
          when Wayland::ZwpPrimarySelectionSourceV1::ON_CANCELLED
            source.destroy
            if @source.same?(source)
              @source = nil
              @own = nil
            end
          end
        end
        @source = source
        @own = data
        @device.set_selection(source, @connection.serial)
        @connection.flush
      end

      private def event(opcode : UInt32, args : Wayland::Args) : Nil
        case opcode
        when Wayland::ZwpPrimarySelectionDeviceV1::ON_DATA_OFFER
          offer = Offer.new(Wayland::ZwpPrimarySelectionOfferV1.new(args[0].o))
          offer.proxy.on_event do |op, a|
            offer.mimes << (Wayland.string(a, 0) || "") if op == Wayland::ZwpPrimarySelectionOfferV1::ON_OFFER
          end
          @offers[offer.proxy.to_unsafe.address] = offer
        when Wayland::ZwpPrimarySelectionDeviceV1::ON_SELECTION
          pointer = args[0].o
          selection = pointer.null? ? nil : @offers[pointer.address]?
          @selection = selection
          # Every other offer is spent.
          @offers.values.each { |o| discard(o) unless o.same?(selection) }
        end
      end

      private def discard(offer : Offer) : Nil
        @offers.delete(offer.proxy.to_unsafe.address)
        offer.proxy.destroy unless offer.proxy.destroyed?
      end
    end
  end
end
