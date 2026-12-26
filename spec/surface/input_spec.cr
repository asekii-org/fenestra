require "../spec_helper"

include Fenestra

# Every example needs the nested compositor; they are skipped when sway
# is missing.
private def with_window(&)
  unless session = SESSION
    pending!("sway is not installed")
    return
  end
  window = Window.new("spec", 400, 300)
  window.screenshot_key = nil
  window.record_key = nil
  window.blit(Bytes.new(400 * 300 * 4, 128_u8), 400, 300)
  settle(window, 200)
  begin
    yield window, session
  ensure
    session.keyboard.release_all
    session.pointer.release_all
    window.close
  end
end

# Floats the window, so that the output's corner is outside it.
private def float(window, session)
  session.command("floating enable")
  session.pointer.move_to(400, 300)
  settle(window, 200)
end

private def only(events, type : T.class) : Array(T) forall T
  events.compact_map(&.as?(T))
end

# Moves *drag* over the window, which makes it enter.
private def hover(window, drag) : Array(Fenestra::Event)
  events = settle(window, 100)
  drag.move_to(200, 150)
  events.concat(settle(window, 100))
end

# Runs a dropped *drag* until the program has finished it.
private def pump(window, drag) : Array(Fenestra::Event)
  events = [] of Fenestra::Event
  drag.wait do
    window.wait_events(10.milliseconds)
    window.each_event { |event| events << event }
  end
  events.concat(settle(window, 100))
end

describe "keyboard input" do
  it "names a shifted digit by its key and gives the character as text" do
    with_window do |window, session|
      session.keyboard.tap(:digit1, :shift)
      events = settle(window, 150)
      press = only(events, KeyEvent).find! { |event| event.key.digit1? && event.action.press? }
      press.physical.should eq Key::Digit1
      press.mods.shift?.should be_true
      press.code.should_not eq 0
      only(events, TextEvent).map(&.text).should eq ["!"]
    end
  end

  it "repeats a held key until its release" do
    with_window do |window, session|
      session.keyboard.press(:a)
      held = only(settle(window, 1200), KeyEvent)
      session.keyboard.release(:a)
      settle(window, 100)
      held.count(&.action.press?).should eq 1
      held.count(&.action.repeat?).should be > 1
      only(settle(window, 300), KeyEvent).should be_empty
    end
  end
end

describe "pointer input" do
  it "alternates enter and leave, with serials that are never zero" do
    with_window do |window, session|
      float(window, session)
      events = [] of Fenestra::Event
      2.times do
        session.pointer.move_to(2, 2)
        events.concat(settle(window, 100))
        session.pointer.move_to(400, 300)
        events.concat(settle(window, 100))
      end
      crossings = events.compact_map do |event|
        case event
        when MouseEnterEvent then {:enter, event.serial}
        when MouseLeaveEvent then {:leave, event.serial}
        end
      end
      crossings.map(&.first).should eq [:leave, :enter, :leave, :enter]
      crossings.map(&.last).should_not contain 0
    end
  end

  it "releases a button dragged out of the window before it leaves" do
    with_window do |window, session|
      float(window, session)
      session.pointer.press
      settle(window, 100)
      session.pointer.move_to(2, 2)
      events = settle(window, 100)
      session.pointer.release
      events.concat(settle(window, 100))
      release = events.index!(&.is_a?(MouseReleaseEvent))
      leave = events.index!(&.is_a?(MouseLeaveEvent))
      release.should be < leave
      only(events, MouseReleaseEvent).size.should eq 1
    end
  end

  it "starts the click count again after a move, another button or a pause" do
    with_window do |window, session|
      counts = -> { only(settle(window, 100), MousePressEvent).map(&.count) }
      session.pointer.move_to(100, 100)
      session.pointer.click(count: 2)
      counts.call.should eq [1, 2]
      session.pointer.move_to(140, 100)
      session.pointer.click
      counts.call.should eq [1]
      session.pointer.click(:right)
      counts.call.should eq [1]
      settle(window, 800)
      session.pointer.click(:right)
      counts.call.should eq [1]
    end
  end

  it "gives the release its press's click count and never goes back in time" do
    with_window do |window, session|
      session.pointer.move_to(100, 100)
      session.pointer.click(count: 2)
      events = settle(window, 150)
      only(events, MouseReleaseEvent).map(&.count).should eq [1, 2]
      times = events.compact_map do |event|
        case event
        when MousePressEvent, MouseReleaseEvent, MouseMotionEvent then event.time
        end
      end
      times.should eq times.sort
    end
  end

  it "locks the pointer and reports relative motion" do
    with_window do |window, session|
      session.pointer.move_to(300, 300)
      settle(window, 100)
      window.relative_motion = true
      (window.pointer_lock = true).should be_true
      next_event(window, PointerLockEvent).locked?.should be_true
      session.pointer.move_by(10, 5)
      events = settle(window, 150)
      only(events, MouseMotionEvent).should be_empty
      motion = only(events, RelativeMotionEvent)
      motion.sum(&.dx).should be_close(10, 0.5)
      motion.sum(&.dy).should be_close(5, 0.5)
      window.pointer_lock = false
      settle(window, 100)
    end
  end
end

describe "text input" do
  it "reports the preedit, its end and the committed text" do
    with_window do |window, session|
      (window.text_input = true).should be_true
      window.text_cursor(10, 10, 2, 16)
      settle(window, 200)
      session.input_method.preedit("né")
      preedit = next_event(window, PreeditEvent)
      {preedit.text, preedit.cursor_begin, preedit.cursor_end}.should eq({"né", 3, 3})
      session.input_method.preedit("né", -1, -1)
      preedit = next_event(window, PreeditEvent)
      {preedit.cursor_begin, preedit.cursor_end}.should eq({-1, -1})
      session.input_method.commit("né")
      events = settle(window, 200)
      only(events, PreeditEvent).last.text.should eq ""
      only(events, TextEvent).map(&.text).should eq ["né"]
      window.text_input = false
      settle(window, 100)
    end
  end
end

describe "drags from other programs" do
  it "reports the drag and reads dropped files" do
    with_window do |window, session|
      drag = session.drag(100, 100, paths: [__FILE__])
      events = hover(window, drag)
      drag.move_to(220, 150)
      events.concat(settle(window, 100))
      drag.drop
      events.concat(pump(window, drag))
      enter = only(events, DragEvent).first
      enter.phase.enter?.should be_true
      enter.files?.should be_true
      only(events, DragEvent).any?(&.phase.move?).should be_true
      only(events, DropEvent).map(&.paths).should eq [[__FILE__]]
      drag.finished?.should be_true
    end
  end

  it "reports a drag that is called off" do
    with_window do |window, session|
      drag = session.drag(100, 100, text: "no")
      only(hover(window, drag), DragEvent).first.phase.enter?.should be_true
      drag.cancel
      events = settle(window, 200)
      only(events, DragEvent).map(&.phase).should contain DragPhase::Leave
      only(events, DropEvent).should be_empty
    end
  end

  it "holds a drop until the program finishes it" do
    with_window do |window, session|
      window.hold_drops = true
      drag = session.drag(100, 100, text: "held")
      only(hover(window, drag), DragEvent).first.phase.enter?.should be_true
      drag.drop
      drop = next_event(window, DropEvent)
      drop.held.should be_true
      drop.paths.should be_empty
      drop.text.should be_nil
      drop.mimes.should contain "text/plain;charset=utf-8"
      settle(window, 100)
      drag.finished?.should be_false

      read = [] of String?
      2.times do
        window.read_drop("text/plain;charset=utf-8") do |bytes|
          read << bytes.try { |data| String.new(data) }
        end.should be_true
        settle(window, 100)
      end
      read.should eq ["held", "held"]
      window.finish_drop(DragAction::Copy)
      pump(window, drag)
      drag.finished?.should be_true
      window.read_drop("text/plain") { }.should be_false
    end
  end

  it "reads a held drop like any other when asked to" do
    with_window do |window, session|
      window.hold_drops = true
      drag = session.drag(100, 100, text: "taken")
      only(hover(window, drag), DragEvent).first.phase.enter?.should be_true
      drag.drop
      next_event(window, DropEvent).held.should be_true
      window.take_drop
      drop = next_event(window, DropEvent)
      drop.held.should be_false
      drop.text.should eq "taken"
    end
  end
end

describe "drags the program starts" do
  it "reports every step and asks for the data" do
    with_window do |window, session|
      session.pointer.move_to(100, 100)
      session.pointer.press
      settle(window, 100)
      events = [] of Fenestra::Event
      drops = [] of DropEvent
      finished = false
      window.on(DragSourceEvent) do |event|
        event.request.try &.reply("mine".to_slice)
        finished = true if event.status.finished?
      end
      window.on(DropEvent) { |event| drops << event }
      window.offer_drag([] of String).should be_false
      window.offer_drag(["text/plain;charset=utf-8"]).should be_true
      events.concat(settle(window, 100))
      session.pointer.move_to(200, 200)
      events.concat(settle(window, 100))
      session.pointer.release
      deadline = Fenestra.now_ms + 2000
      until (finished && !drops.empty?) || Fenestra.now_ms > deadline
        events.concat(settle(window, 50))
      end
      drops.map(&.text).should eq ["mine"]
      statuses = only(events, DragSourceEvent).map(&.status)
      statuses.should contain DragStatus::Target
      statuses.should contain DragStatus::Action
      statuses.index!(DragStatus::Dropped).should be < statuses.index!(DragStatus::Finished)
      statuses.should contain DragStatus::Request
    end
  end
end

describe "the clipboard" do
  it "returns the program's own data and nil for a type not offered" do
    with_window do |window, session|
      session.pointer.move_to(100, 100)
      session.pointer.click
      settle(window, 100)
      window.set_clipboard({"application/x-spec" => Bytes[1, 2, 3]})
      settle(window, 100)
      window.clipboard("application/x-spec").should eq Bytes[1, 2, 3]
      window.clipboard("image/png").should be_nil
      window.clipboard_mimes.should contain "application/x-spec"
    end
  end
end
