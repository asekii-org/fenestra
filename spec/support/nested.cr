require "poltergeist"

# One headless sway session for the whole run, or nil when sway is missing.
SESSION = Poltergeist::Nested.available? ? Poltergeist::Nested.new(800, 600).tap(&.export) : nil
Spec.after_suite { SESSION.try &.close }

# Takes the window's events until one of type *T* arrives.
def next_event(window : Fenestra::Surface, type : T.class, timeout = 2000.0) : T forall T
  deadline = Fenestra.now_ms + timeout
  loop do
    while event = window.poll_event
      return event if event.is_a?(T)
    end
    raise "no #{T} within #{timeout} ms" if Fenestra.now_ms > deadline
    window.wait_events(20.milliseconds)
  end
end

# Takes the window's events for *ms* milliseconds.
def settle(window : Fenestra::Surface, ms = 100.0) : Array(Fenestra::Event)
  events = [] of Fenestra::Event
  deadline = Fenestra.now_ms + ms
  while Fenestra.now_ms < deadline
    window.wait_events(10.milliseconds)
    window.each_event { |e| events << e }
  end
  events
end
