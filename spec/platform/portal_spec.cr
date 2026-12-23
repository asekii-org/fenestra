require "spec"
require "socket"
require "../../src/fenestra/platform/portal"

# A session bus with a settings portal on one connection, in a fiber.
private class FakeBus
  getter path : String
  getter calls = [] of String
  property scheme : UInt32? = 1_u32
  property read_one = true
  @client : UNIXSocket?

  def initialize
    @path = File.tempname("fenestra-bus", ".sock")
    @server = UNIXServer.new(@path)
    spawn { serve }
  end

  def address : String
    "unix:path=#{URI.encode_path(@path)},guid=0123456789abcdef"
  end

  def close : Nil
    @client.try(&.close)
    @server.close
  end

  def signal(namespace : String, key : String, value : UInt32) : Nil
    send(Fenestra::Portal.encode(4_u8, 1000_u32, path: "/org/freedesktop/portal/desktop",
      interface: "org.freedesktop.portal.Settings", member: "SettingChanged", signature: "ssv") do |w|
      w.string(namespace)
      w.string(key)
      w.variant(value)
    end)
  end

  private def serve : Nil
    client = @server.accept
    @client = client
    client.read_byte
    client.gets.not_nil!.should start_with("AUTH EXTERNAL ")
    client << "OK 0123456789abcdef0123456789abcdef\r\n"
    client.flush
    client.gets.should eq("BEGIN")
    while bytes = message(client)
      call = Fenestra::Portal::Message.parse(bytes)
      @calls << call.member.not_nil!
      answer(call)
    end
  rescue IO::Error | Socket::Error
  end

  private def answer(call : Fenestra::Portal::Message) : Nil
    case call.member
    when "Hello"
      reply(call, "s", &.string(":1.7"))
    when "ReadOne"
      if !read_one
        error(call, "org.freedesktop.DBus.Error.UnknownMethod")
      elsif value = scheme
        reply(call, "v", &.variant(value))
      else
        error(call, "org.freedesktop.DBus.Error.ServiceUnknown")
      end
    when "Read"
      value = scheme.not_nil!
      reply(call, "v") do |w|
        w.signature("v")
        w.variant(value)
      end
    else
      reply(call, "") { }
    end
  end

  private def reply(call, signature : String, & : Fenestra::Portal::Writer ->) : Nil
    send(Fenestra::Portal.encode(2_u8, 500_u32 + call.serial, reply_serial: call.serial, signature: signature) { |w| yield w })
  end

  private def error(call, name : String) : Nil
    send(Fenestra::Portal.encode(3_u8, 500_u32 + call.serial, reply_serial: call.serial, error: name,
      signature: "s", &.string("no")))
  end

  private def send(bytes : Bytes) : Nil
    client = @client.not_nil!
    client.write(bytes)
    client.flush
  end

  private def message(io : IO) : Bytes?
    head = Bytes.new(16)
    return nil unless io.read_fully?(head)
    size = (16 + IO::ByteFormat::LittleEndian.decode(UInt32, head[12, 4]) + 7) // 8 * 8 +
           IO::ByteFormat::LittleEndian.decode(UInt32, head[4, 4])
    bytes = Bytes.new(size)
    head.copy_to(bytes)
    io.read_fully(bytes + 16)
    bytes
  end
end

# Calls `Portal#receive` until *done* holds, letting the bus fiber run.
private def drive(portal : Fenestra::Portal, & : -> Bool) : Nil
  200.times do
    return if yield
    sleep 5.milliseconds
    portal.receive
  end
  fail "the portal never got there"
end

describe Fenestra::Portal do
  it "reads the bus path from an address" do
    Fenestra::Portal.bus_path("unix:path=/run/user/1000/bus").should eq("/run/user/1000/bus")
    Fenestra::Portal.bus_path("tcp:host=x;unix:guid=1,path=/tmp/a%20b").should eq("/tmp/a b")
    Fenestra::Portal.bus_path("unix:abstract=/tmp/dbus-x").should be_nil
  end

  it "reads the color scheme and follows its changes" do
    bus = FakeBus.new
    portal = Fenestra::Portal.open(0.seconds, bus.address).not_nil!
    drive(portal) { portal.color_scheme == Fenestra::Portal::ColorScheme::Dark }
    bus.calls.should eq(%w(Hello AddMatch ReadOne))

    bus.signal("org.freedesktop.appearance", "accent-color", 2)
    bus.signal("org.freedesktop.appearance", "color-scheme", 2)
    drive(portal) { portal.color_scheme == Fenestra::Portal::ColorScheme::Light }
    bus.signal("org.freedesktop.appearance", "color-scheme", 0)
    drive(portal) { portal.color_scheme == Fenestra::Portal::ColorScheme::Default }
    portal.close
    portal.receive.should be_false
    bus.close
  end

  it "says whether the scheme changed" do
    bus = FakeBus.new
    portal = Fenestra::Portal.open(0.seconds, bus.address).not_nil!
    drive(portal) { !portal.color_scheme.nil? }
    bus.signal("org.freedesktop.appearance", "color-scheme", 1)
    sleep 20.milliseconds
    portal.receive.should be_false
    bus.signal("org.freedesktop.appearance", "color-scheme", 2)
    sleep 20.milliseconds
    portal.receive.should be_true
    bus.close
  end

  it "falls back to Read on an older portal" do
    bus = FakeBus.new
    bus.read_one = false
    bus.scheme = 2
    portal = Fenestra::Portal.open(0.seconds, bus.address).not_nil!
    drive(portal) { portal.color_scheme == Fenestra::Portal::ColorScheme::Light }
    bus.calls.should eq(%w(Hello AddMatch ReadOne Read))
    bus.close
  end

  it "closes when no portal runs" do
    bus = FakeBus.new
    bus.scheme = nil
    portal = Fenestra::Portal.open(0.seconds, bus.address).not_nil!
    drive(portal) { portal.closed? }
    portal.color_scheme.should be_nil
    bus.close
  end

  it "returns nil without a bus" do
    Fenestra::Portal.open(0.seconds, "unix:path=/nonexistent/bus").should be_nil
  end
end
