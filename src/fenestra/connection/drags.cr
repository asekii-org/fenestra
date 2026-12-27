module Fenestra
  class Connection
    # Drags in and out of the windows.
    private class Drags
      private alias Actions = WindowUtil::Window::DragActions
      private alias Offer = WindowUtil::Window::DragOffer

      # The drag over a window, or the drop it holds, and where it is.
      private class Target
        getter window : Surface
        getter offer : Offer
        property x : Float64
        property y : Float64

        def initialize(@window : Surface, @offer : Offer, @x : Float64, @y : Float64)
        end
      end

      @hover : Target?
      # The drop a window holds (`Surface#hold_drops?`).
      @held : Target?
      # Whether the drag going out reports to its window (`#offer_drag`).
      @reports = false

      def forget(window : Surface) : Nil
        @hover = nil if @hover.try(&.window.same?(window))
        discard_held if @held.try(&.window.same?(window))
      end

      # Drags *paths*, *text* or both out of *window*.
      def start_drag(window : Surface, text : String?, paths : Array(String)) : Bool
        return false if text.nil? && paths.empty?
        payload = WindowUtil::Window::Payload.new
        unless paths.empty?
          payload.add("text/uri-list", paths.join { |path| Connection.file_uri(path) + "\r\n" })
        end
        plain = text || paths.join('\n')
        TEXT_OFFERS.each { |mime| payload.add(mime, plain) }
        begin_drag(window, payload, Actions::Copy, reports: false)
      end

      # Drags data out of *window* that it provides on request.
      def offer_drag(window : Surface, mimes : Array(String), actions : DragAction) : Bool
        return false if mimes.empty?
        payload = WindowUtil::Window::Payload.new
        mimes.each do |mime|
          payload.defer(mime) do |request|
            window.push(DragSourceEvent.new(DragStatus::Request, mime, request: DragRequest.new(request)))
          end
        end
        begin_drag(window, payload, native(actions), reports: true)
      end

      # Says what *window* does with the drag over it; nil *mime* refuses it.
      def accept_drag(window : Surface, mime : String?, actions : DragAction, preferred : DragAction) : Nil
        target = @hover || return
        return unless target.window.same?(window)
        if mime
          choice = native(preferred) & native(actions)
          choice = nil unless choice.copy? ^ choice.move?
          target.offer.accept(mime, native(actions), choice)
        else
          target.offer.refuse
        end
      end

      # Reads the drop *window* holds; returns whether it holds one.
      def read_drop(window : Surface, mime : String, block : Bytes? ->) : Bool
        target = held(window) || return false
        block.call(nil) unless target.offer.read(mime) { |bytes| block.call(bytes) }
        true
      end

      # Ends the drop *window* holds, after it did *action* with it.
      def finish_drop(window : Surface, action : DragAction) : Nil
        target = held(window) || return
        @held = nil
        action.none? ? target.offer.refuse : settle(target.offer)
      end

      # Hands *window* the drop it holds as an ordinary `DropEvent`.
      def take_drop(window : Surface) : Nil
        target = held(window) || return
        @held = nil
        take(target)
      end

      def event(window : Surface, event : WindowUtil::Window::Event::DragEntered) : Nil
        offer = event.drag
        # Fenestra decides itself when a drop is done.
        offer.hold
        @hover = target = Target.new(window, offer, event.x, event.y)
        if mime = drop_mime(offer)
          offer.accept(mime, Actions::Copy | Actions::Move, Actions::Copy)
        end
        push(target, DragPhase::Enter)
      end

      def event(window : Surface, event : WindowUtil::Window::Event::DragMoved) : Nil
        target = @hover || return
        target.x = event.x
        target.y = event.y
        push(target, DragPhase::Move)
      end

      def event(window : Surface, event : WindowUtil::Window::Event::DragLeft) : Nil
        target = @hover || return
        @hover = nil
        push(target, DragPhase::Leave)
      end

      def event(window : Surface, event : WindowUtil::Window::Event::Dropped) : Nil
        @hover = nil
        target = Target.new(window, event.drag, event.x, event.y)
        return take(target) unless window.hold_drops?
        discard_held
        @held = target
        window.push(DropEvent.new(target.x, target.y, [] of String, nil, target.offer.mime_types.dup, true))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::DragTargetChanged) : Nil
        report(window, DragSourceEvent.new(DragStatus::Target, event.mime_type))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::DragActionChanged) : Nil
        report(window, DragSourceEvent.new(DragStatus::Action, action: public(event.action)))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::DragReleased) : Nil
        report(window, DragSourceEvent.new(DragStatus::Dropped))
      end

      def event(window : Surface, event : WindowUtil::Window::Event::DragFinished) : Nil
        report(window, DragSourceEvent.new(event.action.none? ? DragStatus::Cancelled : DragStatus::Finished))
      end

      private def begin_drag(window : Surface, payload : WindowUtil::Window::Payload, actions : Actions, reports : Bool) : Bool
        return false unless window.native.begin_drag(payload, actions)
        @reports = reports
        true
      end

      private def report(window : Surface, event : DragSourceEvent) : Nil
        window.push(event) if @reports
      end

      private def push(target : Target, phase : DragPhase) : Nil
        mimes = target.offer.mime_types.dup
        target.window.push(DragEvent.new(phase, target.x, target.y, mimes.includes?("text/uri-list"), mimes,
          public(target.offer.actions)))
      end

      private def held(window : Surface) : Target?
        @held.try { |target| target if target.window.same?(window) }
      end

      private def discard_held : Nil
        @held.try(&.offer.refuse)
        @held = nil
      end

      # Tells the source that the drop is done, if it was accepted.
      private def settle(offer : Offer) : Nil
        offer.refuse unless offer.finish
      end

      # Reads the drop and queues it for its window.
      private def take(target : Target) : Nil
        offer = target.offer
        mime = drop_mime(offer)
        return offer.refuse unless mime
        reading = offer.read(mime) do |bytes|
          bytes.try { |data| target.window.push(drop(target, mime, String.new(data))) }
        end
        reading ? settle(offer) : offer.refuse
      end

      private def drop(target : Target, mime : String, content : String) : DropEvent
        return DropEvent.new(target.x, target.y, [] of String, content) unless mime == "text/uri-list"
        paths, others = Connection.uri_list(content)
        DropEvent.new(target.x, target.y, paths, others.empty? ? nil : others.join('\n'))
      end

      # The type a drop is read as: files first, then text.
      private def drop_mime(offer : Offer) : String?
        mimes = offer.mime_types
        mimes.includes?("text/uri-list") ? "text/uri-list" : Connection.text_mime(mimes)
      end

      private def native(actions : DragAction) : Actions
        result = Actions::None
        result |= Actions::Copy if actions.copy?
        result |= Actions::Move if actions.move?
        result
      end

      private def public(actions : Actions) : DragAction
        result = DragAction::None
        result |= DragAction::Copy if actions.copy?
        result |= DragAction::Move if actions.move?
        result
      end
    end
  end
end
