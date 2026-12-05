require "./protocols"

Fenestra::Wayland.register(Fenestra::Wayland::SPEC_PROTOCOL)

@[Link("xkbcommon")]
lib LibXkbNames
  struct RuleNames
    rules : UInt8*
    model : UInt8*
    layout : UInt8*
    variant : UInt8*
    options : UInt8*
  end

  fun xkb_keymap_new_from_names(context : Void*, names : RuleNames*, flags : Int32) : Void*
  fun xkb_keymap_get_as_string(keymap : Void*, format : Int32) : UInt8*
end

# A headless sway the input specs run their windows in, and a virtual
# keyboard and pointer driving it.
module Nested
  WIDTH  = 800
  HEIGHT = 600

  @@process : Process?
  @@dir = ""

  # Starts sway headless and points WAYLAND_DISPLAY at it; false when sway
  # is missing or does not come up.
  def self.start : Bool
    return true if @@process
    return false unless Process.find_executable("sway")
    @@dir = File.tempname("fenestra-sway")
    Dir.mkdir(@@dir)
    display_file = File.join(@@dir, "display")
    File.write(File.join(@@dir, "config"), <<-CONFIG)
      output HEADLESS-1 resolution #{WIDTH}x#{HEIGHT}
      default_border none
      focus_follows_mouse no
      exec sh -c 'echo $WAYLAND_DISPLAY > #{display_file}'
      CONFIG
    env = {"WLR_BACKENDS" => "headless", "WLR_LIBINPUT_NO_DEVICES" => "1", "WLR_RENDERER" => "pixman",
           "SWAYSOCK" => File.join(@@dir, "sock"), "WAYLAND_DISPLAY" => nil, "DISPLAY" => nil}
    log = File.open(File.join(@@dir, "sway.log"), "w")
    @@process = Process.new("sway", ["-c", File.join(@@dir, "config")], env: env, output: log, error: log)
    deadline = Fenestra.now_ms + 5000
    until File.exists?(display_file) && !File.read(display_file).strip.empty?
      return false if Fenestra.now_ms > deadline
      sleep 20.milliseconds
    end
    ENV["WAYLAND_DISPLAY"] = File.read(display_file).strip
    Spec.after_suite { stop }
    true
  end

  def self.stop : Nil
    @@process.try do |process|
      process.terminate rescue nil
      process.wait rescue nil
    end
    @@process = nil
    FileUtils.rm_rf(@@dir) unless @@dir.empty?
  end
end

# A second client of the nested compositor with a virtual keyboard (US
# layout) and pointer.
class Injector
  include Fenestra

  @display : Void*
  @keyboard : Wayland::ZwpVirtualKeyboardV1
  @pointer : Wayland::ZwlrVirtualPointerV1
  @time = 0_u32

  def initialize
    @display = LibWayland.wl_display_connect(nil)
    raise "cannot connect to the nested compositor" if @display.null?
    registry = Wayland::WlDisplay.new(@display).get_registry
    globals = {} of String => {UInt32, UInt32}
    registry.on_event do |opcode, args|
      globals[Wayland.string(args, 1) || ""] = {args[0].u, args[2].u} if opcode == Wayland::WlRegistry::ON_GLOBAL
    end
    roundtrip
    seat = bind(registry, globals, Wayland::WlSeat)
    @keyboard = bind(registry, globals, Wayland::ZwpVirtualKeyboardManagerV1).create_virtual_keyboard(seat)
    @pointer = bind(registry, globals, Wayland::ZwlrVirtualPointerManagerV1).create_virtual_pointer(seat)
    load_keymap
    roundtrip
  end

  private def bind(registry, globals, type : T.class) : T forall T
    name, version = globals[T::NAME]? || raise "the nested compositor has no #{T::NAME}"
    registry.bind(name, type, Math.min(version, T::VERSION))
  end

  private def load_keymap : Nil
    context = LibXkb.xkb_context_new(0)
    names = LibXkbNames::RuleNames.new(rules: "evdev", model: "pc105", layout: "us", variant: "".to_unsafe, options: "".to_unsafe)
    keymap = LibXkbNames.xkb_keymap_new_from_names(context, pointerof(names), 0)
    text = String.new(LibXkbNames.xkb_keymap_get_as_string(keymap, 1))
    fd = LibSys.memfd_create("keymap", LibSys::MFD_CLOEXEC)
    bytes = text.to_slice
    LibC.write(fd, bytes.to_unsafe.as(Void*), bytes.size)
    LibC.write(fd, Bytes[0].to_unsafe.as(Void*), 1)
    @keyboard.keymap(1_u32, fd, (bytes.size + 1).to_u32)
    LibC.close(fd)
  end

  def roundtrip : Nil
    LibWayland.wl_display_roundtrip(@display)
  end

  private def tick : UInt32
    @time += 10
  end

  # Presses and releases the key with evdev *code*.
  def tap(code : UInt32, shift : Bool = false) : Nil
    @keyboard.modifiers(1_u32, 0_u32, 0_u32, 0_u32) if shift
    @keyboard.key(tick, code, 1_u32)
    @keyboard.key(tick, code, 0_u32)
    @keyboard.modifiers(0_u32, 0_u32, 0_u32, 0_u32) if shift
    roundtrip
  end

  def key(code : UInt32, pressed : Bool) : Nil
    @keyboard.key(tick, code, pressed ? 1_u32 : 0_u32)
    roundtrip
  end

  def move(x : Int32, y : Int32) : Nil
    @pointer.motion_absolute(tick, x.to_u32, y.to_u32, Nested::WIDTH.to_u32, Nested::HEIGHT.to_u32)
    @pointer.frame
    roundtrip
  end

  def click(button : UInt32 = 0x110_u32) : Nil
    @pointer.button(tick, button, 1_u32)
    @pointer.frame
    @pointer.button(tick, button, 0_u32)
    @pointer.frame
    roundtrip
  end

  def button(pressed : Bool, button : UInt32 = 0x110_u32) : Nil
    @pointer.button(tick, button, pressed ? 1_u32 : 0_u32)
    @pointer.frame
    roundtrip
  end

  # Turns the wheel *steps* notches down.
  # Scrolls *dy* pixels with fingers on a touchpad.
  def finger(dy : Float64) : Nil
    @pointer.axis_source(1_u32)
    @pointer.axis(tick, 0_u32, dy)
    @pointer.frame
    roundtrip
  end

  # Lifts the fingers off the touchpad.
  def finger_stop : Nil
    @pointer.axis_source(1_u32)
    @pointer.axis_stop(tick, 0_u32)
    @pointer.frame
    roundtrip
  end

  def wheel(steps : Int32) : Nil
    @pointer.axis_source(0_u32)
    @pointer.axis_discrete(tick, 0_u32, 15.0 * steps, steps)
    @pointer.frame
    roundtrip
  end
end

# Returns the next event of type *type* the window gets within two
# seconds, taking the events before it.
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
