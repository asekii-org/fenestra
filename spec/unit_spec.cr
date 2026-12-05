require "./spec_helper"

include Fenestra

private def us_keyboard : Keyboard
  context = LibXkb.xkb_context_new(0)
  names = Poltergeist::LibXkb::RuleNames.new(rules: "evdev", model: "pc105", layout: "us", variant: "".to_unsafe, options: "".to_unsafe)
  keymap = Poltergeist::LibXkb.xkb_keymap_new_from_names(context, pointerof(names), 0)
  keyboard = Keyboard.new
  keyboard.keymap = String.new(Poltergeist::LibXkb.xkb_keymap_get_as_string(keymap, 1))
  keyboard
end

describe Combo do
  it "parses modifiers and keys" do
    Combo.parse("ctrl+shift+F12").should eq Combo.new(Key::F12, Mods::Control | Mods::Shift)
    Combo.parse("a").should eq Combo.new(Key::A)
    Combo.parse("super+Enter").to_s.should eq "super+enter"
  end

  it "rejects unknown names" do
    expect_raises(ArgumentError) { Combo.parse("fn+a") }
    expect_raises(ArgumentError) { Combo.parse("ctrl+nokey") }
    expect_raises(ArgumentError) { Combo.parse("") }
  end
end

describe Keyboard do
  it "maps evdev codes to physical keys" do
    Keyboard.physical(30_u32).should eq Key::A
    Keyboard.physical(88_u32).should eq Key::F12
    Keyboard.physical(9999_u32).should eq Key::Unknown
  end

  it "types text by the keymap" do
    keyboard = us_keyboard
    keyboard.loaded?.should be_true
    event = keyboard.event(30_u32, KeyAction::Press)
    event.key.should eq Key::A
    event.text.should eq "a"
    keyboard.modifiers(1_u32, 0_u32, 0_u32, 0_u32)
    event = keyboard.event(30_u32, KeyAction::Press)
    event.text.should eq "A"
    event.mods.shift?.should be_true
    keyboard.event(2_u32, KeyAction::Press).text.should eq "!"
  end

  it "reports Hyper and Meta only apart from Super and Alt" do
    keyboard = us_keyboard
    keyboard.modifiers(0x40_u32, 0_u32, 0_u32, 0_u32)
    keyboard.mods.should eq Mods::Super
    keyboard.modifiers(0x08_u32, 0_u32, 0_u32, 0_u32)
    keyboard.mods.should eq Mods::Alt
  end

  it "gives no text for control keys" do
    keyboard = us_keyboard
    keyboard.event(1_u32, KeyAction::Press).key.should eq Key::Escape
    keyboard.event(1_u32, KeyAction::Press).text.should be_nil
    keyboard.event(28_u32, KeyAction::Press).text.should be_nil
  end
end

describe "uri lists" do
  it "splits file paths from other URIs" do
    paths, others = Connection.uri_list("# comment\r\nfile:///tmp/a%20b.txt\r\nhttps://example.com/\r\nfile://localhost/etc/hosts\n")
    paths.should eq ["/tmp/a b.txt", "/etc/hosts"]
    others.should eq ["https://example.com/"]
  end

  it "makes file URIs that split back to the paths" do
    uri = Connection.file_uri("/tmp/a b#c.txt")
    uri.should eq "file:///tmp/a%20b%23c.txt"
    Connection.uri_list(uri + "\r\n")[0].should eq ["/tmp/a b#c.txt"]
  end
end

describe Pixels do
  it "converts RGBA to premultiplied ARGB and back" do
    rgba = Bytes[10, 20, 30, 255, 200, 100, 50, 128]
    argb = Bytes.new(8)
    Pixels.to_argb(rgba, argb.to_unsafe)
    argb[0, 4].should eq Bytes[30, 20, 10, 255]
    back = Pixels.from_argb(argb.to_unsafe, 8)
    back[0, 4].should eq rgba[0, 4]
    back[7].should eq 128
    (back[4].to_i - 200).abs.should be <= 2
  end
end

describe PNG do
  it "writes a PNG of the given size" do
    png = PNG.encode(Bytes.new(3 * 2 * 4, 255_u8), 3, 2)
    png[0, 8].should eq Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    IO::ByteFormat::BigEndian.decode(UInt32, png[16, 4]).should eq 3
    IO::ByteFormat::BigEndian.decode(UInt32, png[20, 4]).should eq 2
  end
end

describe Gif do
  it "writes frames with their delays" do
    io = IO::Memory.new
    gif = Gif.new(io, 2, 2)
    gif.add(Bytes.new(16, 255_u8), 0.0)
    red = Bytes.new(16) { |i| i % 4 == 0 || i % 4 == 3 ? 255_u8 : 0_u8 }
    gif.add(red, 100.0)
    gif.finish(300.0)
    gif.frames.should eq 2
    bytes = io.to_slice
    String.new(bytes[0, 6]).should eq "GIF89a"
    bytes[-1].should eq 0x3B
  end
end
