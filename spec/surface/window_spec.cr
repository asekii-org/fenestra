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
    window.close
  end
end

# Fills *window* with opaque red.
private def fill_red(window : Window) : Nil
  width, height = window.pixel_width, window.pixel_height
  pixels = Bytes.new(width * height * 4) { |i| i % 4 == 0 || i % 4 == 3 ? 255_u8 : 0_u8 }
  window.blit(pixels, width, height)
  settle(window, 200)
end

describe Window do
  it "fills the tiled output and reports focus" do
    with_window do |window, _|
      window.width.should eq 800
      window.height.should eq 600
      window.focused?.should be_true
      window.activated?.should be_true
    end
  end

  it "keeps its content when only its states change" do
    with_window do |window, session|
      fill_red(window)
      session.screenshot[400, 300].to_a.first(3).should eq [255, 0, 0]
      session.command("fullscreen enable")
      events = settle(window, 400)
      events.any?(ResizeEvent).should be_false
      session.screenshot[400, 300].to_a.first(3).should eq [255, 0, 0]
    end
  end

  it "keeps its content after a resize until the next frame" do
    with_window do |window, session|
      fill_red(window)
      session.command("floating enable, resize set 500 400, move position 0 0")
      settle(window, 500).any?(ResizeEvent).should be_true
      session.screenshot[200, 150].to_a.first(3).should eq [255, 0, 0]
      fill_red(window)
      {window.width, window.height}.should eq({500, 400})
      session.screenshot[490, 390].to_a.first(3).should eq [255, 0, 0]
    end
  end

  it "changes its app id" do
    with_window do |window, session|
      window.app_id.should be_nil
      window.app_id = "org.example.spec"
      settle(window, 200)
      window.app_id.should eq "org.example.spec"
      session.windows.map(&.app_id).should contain "org.example.spec"
    end
  end

  it "reports keys, text and key state" do
    with_window do |window, input|
      input.keyboard.tap(:a)
      event = next_event(window, KeyEvent)
      event.key.should eq Key::A
      event.action.should eq KeyAction::Press
      next_event(window, TextEvent).text.should eq "a"
      next_event(window, KeyEvent).action.should eq KeyAction::Release

      input.keyboard.tap(:a, :shift)
      next_event(window, TextEvent).text.should eq "A"

      input.keyboard.press(:z)
      settle(window)
      window.key_down?(Key::Z).should be_true
      input.keyboard.release(:z)
      settle(window)
      window.key_down?(Key::Z).should be_false
    end
  end

  it "reports pointer motion, buttons with click counts and the wheel" do
    with_window do |window, input|
      input.pointer.move_to(100, 50)
      motion = next_event(window, MouseMotionEvent)
      motion.x.should eq 100.0
      motion.y.should eq 50.0
      motion.buttons.should eq MouseButtons::None
      motion.serial.should_not eq 0
      window.mouse_position.should eq({100.0, 50.0})
      window.mouse_inside?.should be_true

      input.pointer.click
      press = next_event(window, MousePressEvent)
      press.button.should eq MouseButton::Left
      press.buttons.should eq MouseButtons::Left
      press.count.should eq 1
      release = next_event(window, MouseReleaseEvent)
      release.buttons.should eq MouseButtons::None
      release.count.should eq 1
      release.serial.should_not eq press.serial
      (release.time >= press.time).should be_true
      input.pointer.click
      events = settle(window)
      events.compact_map(&.as?(MousePressEvent)).last.count.should eq 2
      events.compact_map(&.as?(MouseReleaseEvent)).last.count.should eq 2

      input.pointer.press(:right)
      settle(window)
      window.mouse_down?(MouseButton::Right).should be_true
      window.mouse_buttons.should eq MouseButtons::Right
      input.pointer.move_to(110, 50)
      next_event(window, MouseMotionEvent).buttons.should eq MouseButtons::Right
      input.pointer.release(:right)
      settle(window)
      window.mouse_buttons.should eq MouseButtons::None

      input.pointer.wheel(dy: 2)
      scroll = next_event(window, ScrollEvent)
      scroll.dy.should eq 240.0
      scroll.unit.should eq ScrollUnit::Wheel
      scroll.source.should eq ScrollSource::Wheel
      scroll.phase.should eq ScrollPhase::None
    end
  end

  it "reports touchpad scrolling as gestures in pixels" do
    with_window do |window, input|
      input.pointer.move_to(100, 50)
      settle(window)
      input.pointer.scroll(dy: -12.0)
      input.pointer.scroll(dy: -30.0)
      input.pointer.scroll_end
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
      input.keyboard.tap(:b)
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
      input.keyboard.tap(:f12)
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

  it "shares the clipboard with other programs" do
    with_window do |window, session|
      window.clipboard = "from fenestra"
      session.clipboard.text { window.wait_events(10.milliseconds) }.should eq "from fenestra"
      session.clipboard.text = "from elsewhere"
      window.clipboard.should eq "from elsewhere"
    end
  end

  it "shares data of any type, under several types" do
    with_window do |window, session|
      png = Bytes[0x89, 0x50, 0, 255]
      window.set_clipboard({"image/png" => png, "text/plain" => "a picture".to_slice})
      window.clipboard_mimes.should eq ["image/png", "text/plain"]
      window.clipboard("image/png").should eq png
      window.clipboard("text/html").should be_nil
      window.clipboard.should eq "a picture"
      session.clipboard.read("image/png") { window.wait_events(10.milliseconds) }.should eq png
      session.clipboard.set({"text/html" => "<b>x</b>".to_slice})
      window.clipboard_mimes.should eq ["text/html"]
      window.clipboard("text/html").should eq "<b>x</b>".to_slice
      window.clipboard.should be_nil
      window.set_primary_selection({"text/html" => "<i>".to_slice})
      window.primary_selection("text/html").should eq "<i>".to_slice
      session.primary_selection.read("text/html") { window.wait_events(10.milliseconds) }.should eq "<i>".to_slice
    end
  end

  it "resizes itself while nothing else sets its size" do
    with_window do |window, session|
      window.resize(300, 200).should be_false # sway tiles it
      session.command("floating enable")
      settle(window)
      window.resize(300, 200).should be_true
      event = next_event(window, Fenestra::ResizeEvent)
      {event.width, event.height}.should eq({300, 200})
      window.blit(Bytes.new(window.pixel_width * window.pixel_height * 4, 255_u8), window.pixel_width, window.pixel_height)
      settle(window)
      {window.width, window.height}.should eq({300, 200})
      session.windows.map { |w| {w.width, w.height} }.should contain({300, 200})
    end
  end

  it "shares the primary selection with other programs, apart from the clipboard" do
    with_window do |window, session|
      window.primary_selection?.should be_true
      window.clipboard = "clipboard"
      window.primary_selection = "selected"
      window.primary_selection.should eq "selected"
      window.clipboard.should eq "clipboard"
      session.primary_selection.text { window.wait_events(10.milliseconds) }.should eq "selected"
      session.primary_selection.text = "selected elsewhere"
      window.primary_selection.should eq "selected elsewhere"
      window.clipboard.should eq "clipboard"
    end
  end
end
