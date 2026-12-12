module Fenestra
  class Connection
    # The seat's primary selection: the text last selected, pasted with the
    # middle button.
    private class PrimarySelection
      # Text another client offers as the primary selection.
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
      @own_text : String?

      def initialize(@connection : Connection, @manager : Wayland::ZwpPrimarySelectionDeviceManagerV1, seat : Wayland::WlSeat)
        @device = @manager.get_device(seat)
        @device.on_event { |opcode, args| event(opcode, args) }
      end

      # Returns the primary selection's text, nil when it holds none.
      def text : String?
        return @own_text if @source
        return unless offer = @selection
        mime = Connection.text_mime(offer.mimes) || return
        @connection.receive { |fd| offer.proxy.receive(mime, fd) }.try { |bytes| String.new(bytes) }
      end

      # Offers *text* as the primary selection.
      def text=(text : String) : Nil
        @source.try &.destroy
        source = @manager.create_source
        TEXT_OFFERS.each { |m| source.offer(m) }
        source.on_event do |opcode, args|
          case opcode
          when Wayland::ZwpPrimarySelectionSourceV1::ON_SEND
            fd = args[1].h
            if own = @own_text
              @connection.send_text(fd, own)
            else
              LibC.close(fd)
            end
          when Wayland::ZwpPrimarySelectionSourceV1::ON_CANCELLED
            source.destroy
            if @source.same?(source)
              @source = nil
              @own_text = nil
            end
          end
        end
        @source = source
        @own_text = text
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
