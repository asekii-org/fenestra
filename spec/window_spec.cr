require "./spec_helper"

include Fenestra

# Every example needs the nested compositor; they are skipped when sway
# is missing.
NESTED = Nested.start

private def with_window(&)
  unless NESTED
    pending!("sway is not installed")
    return
  end
  window = Window.new("spec", 400, 300)
  window.screenshot_key = nil
  window.record_key = nil
  window.blit(Bytes.new(400 * 300 * 4, 128_u8), 400, 300)
  injector = Injector.new
  # The seat gains its keyboard and pointer only with the injector.
  settle(window, 200)
  begin
    yield window, injector
  ensure
    window.close
  end
end

describe Window do
  it "fills the tiled output and reports focus" do
    with_window do |window, _|
      window.width.should eq Nested::WIDTH
      window.height.should eq Nested::HEIGHT
      window.focused?.should be_true
      window.activated?.should be_true
    end
  end

  it "reports keys, text and key state" do
    with_window do |window, input|
      input.tap(30_u32)
      event = next_event(window, KeyEvent)
      event.key.should eq Key::A
      event.action.should eq KeyAction::Press
      next_event(window, TextEvent).text.should eq "a"
      next_event(window, KeyEvent).action.should eq KeyAction::Release

      input.tap(30_u32, shift: true)
      next_event(window, TextEvent).text.should eq "A"

      input.key(44_u32, true)
      settle(window)
      window.key_down?(Key::Z).should be_true
      input.key(44_u32, false)
      settle(window)
      window.key_down?(Key::Z).should be_false
    end
  end

  it "reports pointer motion, buttons with click counts and the wheel" do
    with_window do |window, input|
      input.move(100, 50)
      motion = next_event(window, MouseMotionEvent)
      motion.x.should eq 100.0
      motion.y.should eq 50.0
      motion.buttons.should eq MouseButtons::None
      motion.serial.should_not eq 0
      window.mouse_position.should eq({100.0, 50.0})
      window.mouse_inside?.should be_true

      input.click
      press = next_event(window, MousePressEvent)
      press.button.should eq MouseButton::Left
      press.buttons.should eq MouseButtons::Left
      press.count.should eq 1
      release = next_event(window, MouseReleaseEvent)
      release.buttons.should eq MouseButtons::None
      release.count.should eq 1
      release.serial.should_not eq press.serial
      (release.time >= press.time).should be_true
      input.click
      events = settle(window)
      events.compact_map(&.as?(MousePressEvent)).last.count.should eq 2
      events.compact_map(&.as?(MouseReleaseEvent)).last.count.should eq 2

      input.button(true, 0x111_u32)
      settle(window)
      window.mouse_down?(MouseButton::Right).should be_true
      window.mouse_buttons.should eq MouseButtons::Right
      input.move(110, 50)
      next_event(window, MouseMotionEvent).buttons.should eq MouseButtons::Right
      input.button(false, 0x111_u32)
      settle(window)
      window.mouse_buttons.should eq MouseButtons::None

      input.wheel(2)
      scroll = next_event(window, ScrollEvent)
      scroll.dy.should eq 240.0
      scroll.unit.should eq ScrollUnit::Wheel
      scroll.source.should eq ScrollSource::Wheel
      scroll.phase.should eq ScrollPhase::None
    end
  end

  it "reports touchpad scrolling as gestures in pixels" do
    with_window do |window, input|
      input.move(100, 50)
      settle(window)
      input.finger(-12.0)
      input.finger(-30.0)
      input.finger_stop
      scrolls = settle(window).compact_map(&.as?(ScrollEvent))
      scrolls.map(&.phase).should eq [ScrollPhase::Began, ScrollPhase::Continued, ScrollPhase::Ended]
      scrolls.map(&.dy).should eq [-12.0, -30.0, 0.0]
      scrolls.all?(&.unit.pixels?).should be_true
      scrolls.all?(&.source.finger?).should be_true
    end
  end

  it "watches file descriptors while it waits" do
    with_window do |window, _|
      reader, writer = IO.pipe
      got = [] of Ready
      window.watch(reader.fd) { |ready| got << ready; reader.read_byte }
      writer.write_byte(1_u8)
      window.wait_events(2.seconds)
      got.should eq [Ready::Read]
      window.unwatch(reader.fd)
      writer.write_byte(1_u8)
      window.wait_events(50.milliseconds)
      got.size.should eq 1
    end
  end

  it "runs callbacks during the drain" do
    with_window do |window, input|
      keys = [] of Key
      everything = 0
      window.on(KeyEvent) { |e| keys << e.key }
      window.on(Event) { everything += 1 }
      input.tap(48_u32)
      settle(window)
      keys.should eq [Key::B, Key::B]
      everything.should be >= 3
    end
  end

  it "swallows the screenshot key and saves a PNG" do
    with_window do |window, input|
      path = File.tempname("fenestra", ".png")
      window.screenshot(path)
      File.exists?(path).should be_true
      File.read(path).to_slice[0, 4].should eq Bytes[0x89, 0x50, 0x4E, 0x47]
      File.delete(path)

      window.captures = Dir.tempdir
      window.screenshot_key = Combo.new(Key::F12)
      input.tap(88_u32)
      settle(window).any?(KeyEvent).should be_false
      Dir.glob(File.join(Dir.tempdir, "fenestra-*.png")).each { |f| File.delete(f) }
    end
  end

  it "records a GIF" do
    with_window do |window, _|
      path = File.tempname("fenestra", ".gif")
      window.record(path)
      window.recording?.should be_true
      3.times do |i|
        window.blit(Bytes.new(400 * 300 * 4, (i * 80).to_u8), 400, 300)
        settle(window, 60)
      end
      window.stop
      window.recording?.should be_false
      File.read(path).starts_with?("GIF89a").should be_true
      File.delete(path)
    end
  end

  it "copies and pastes through the clipboard" do
    with_window do |window, _|
      window.clipboard = "fenestra clipboard"
      window.clipboard.should eq "fenestra clipboard"
    end
  end
end
