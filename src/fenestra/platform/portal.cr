require "socket"
require "uri"
require "../lib/sys"

module Fenestra
  # The desktop's color scheme from the XDG desktop portal
  # (`org.freedesktop.portal.Settings`, key `org.freedesktop.appearance`
  # `color-scheme`) on the D-Bus session bus, and its changes.
  #
  # ```
  # if portal = Fenestra::Portal.open
  #   portal.color_scheme # => Fenestra::Portal::ColorScheme::Dark
  #   # each time portal.fd is readable:
  #   puts portal.color_scheme if portal.receive
  # end
  # ```
  #
  # It speaks only the D-Bus this needs, with no library: it owns no name
  # and exports no objects. Use it from one thread.
  class Portal
    # The values of `color-scheme`.
    enum ColorScheme
      # No preference: the light mode of most desktops.
      Default
      Dark
      Light
    end

    NAMESPACE = "org.freedesktop.appearance"
    KEY       = "color-scheme"

    private SETTINGS = "org.freedesktop.portal.Settings"
    private DESKTOP  = "org.freedesktop.portal.Desktop"
    private PATH     = "/org/freedesktop/portal/desktop"
    private MATCH    = "type='signal',interface='#{SETTINGS}',member='SettingChanged',path='#{PATH}'," \
                       "arg0='#{NAMESPACE}',arg1='#{KEY}'"
    private LIMIT = 1 << 24

    # :nodoc:
    alias Value = Bool | Int64 | UInt64 | Float64 | String | Array(Value)

    # Returns the socket path of the session bus *address* names (the
    # first `unix:path=` entry), else `$XDG_RUNTIME_DIR/bus` when it
    # exists; nil when there is none.
    def self.bus_path(address : String? = ENV["DBUS_SESSION_BUS_ADDRESS"]?) : String?
      if address
        address.split(';') do |entry|
          next unless entry.starts_with?("unix:")
          entry[5..].split(',') do |pair|
            key, _, value = pair.partition('=')
            return URI.decode(value) if key == "path"
          end
        end
        return nil
      end
      ENV["XDG_RUNTIME_DIR"]?.try { |dir| File.join(dir, "bus") }.try { |path| path if File.exists?(path) }
    end

    # Connects to the session bus and asks the portal for the color
    # scheme, waiting up to *timeout* for the answer; a later one comes
    # through `#receive`. Returns nil when no bus answers, or when it
    # says within *timeout* that no portal runs; a later such answer
    # closes it (`#closed?`).
    def self.open(timeout : Time::Span = 500.milliseconds,
                  address : String? = ENV["DBUS_SESSION_BUS_ADDRESS"]?) : Portal?
      return nil unless path = bus_path(address)
      socket = begin
        UNIXSocket.new(path)
      rescue IO::Error | Socket::Error
        return nil
      end
      fd = LibSys.dup(socket.fd)
      socket.close
      return nil if fd < 0
      portal = new(fd)
      return portal if portal.start(timeout)
      portal.close
      nil
    end

    # The descriptor to watch for reading; call `#receive` when it is
    # readable.
    getter fd : Int32

    # Returns the color scheme, nil until the portal told it.
    getter color_scheme : ColorScheme? = nil

    @data = Bytes.empty
    @serial = 0_u32
    @pending = {} of UInt32 => String
    @closed = false
    @authed = false

    private def initialize(@fd : Int32)
      LibC.fcntl(@fd, LibC::F_SETFD, LibC::FD_CLOEXEC)
      LibC.fcntl(@fd, LibC::F_SETFL, LibC.fcntl(@fd, LibC::F_GETFL, 0) | LibC::O_NONBLOCK)
    end

    # Reads what the bus sent; returns true when the color scheme changed.
    # A closed connection returns false.
    def receive : Bool
      return false if @closed
      before = @color_scheme
      fill
      process
      @color_scheme != before
    end

    # Returns true once the connection is closed (`#close`, or the bus
    # hung up).
    def closed? : Bool
      @closed
    end

    # Closes the connection; `#fd` is no longer valid.
    def close : Nil
      return if @closed
      @closed = true
      LibC.close(@fd)
    end

    protected def start(timeout : Time::Span) : Bool
      deadline = Time.instant + timeout
      send(Bytes[0])
      send("AUTH EXTERNAL #{LibC.getuid.to_s.to_slice.hexstring}\r\n".to_slice)
      while !@closed && (!@authed || !@pending.empty?) && wait(deadline)
        fill
        process
      end
      !@closed
    end

    # Finishes the handshake once the bus accepted us, then handles each
    # whole message read.
    private def process : Nil
      unless @authed
        return unless at = @data.index(10_u8)
        line = String.new(@data[0, at])
        @data = @data[(at + 1)..]
        return close unless line.starts_with?("OK ")
        @authed = true
        send("BEGIN\r\n".to_slice)
        call("Hello", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", destination: "org.freedesktop.DBus")
        call("AddMatch", "s", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus",
          destination: "org.freedesktop.DBus") { |w| w.string(MATCH) }
        ask("ReadOne")
      end
      drain
    end

    # Asks *member* (`ReadOne`, else the older `Read`) for the setting.
    private def ask(member : String) : Nil
      @pending[call(member, "ss") { |w| w.string(NAMESPACE); w.string(KEY) }] = member
    end

    private def call(member : String, signature : String = "", *, path : String = PATH,
                     interface : String = SETTINGS, destination : String = DESKTOP) : UInt32
      call(member, signature, path: path, interface: interface, destination: destination) { }
    end

    private def call(member : String, signature : String = "", *, path : String = PATH,
                     interface : String = SETTINGS, destination : String = DESKTOP, & : Writer ->) : UInt32
      serial = @serial += 1
      send(Portal.encode(1_u8, serial, path: path, interface: interface, member: member,
        destination: destination, signature: signature) { |w| yield w })
      serial
    end

    private def handle(m : Message) : Nil
      case m.type
      when 2, 3
        return unless (serial = m.reply_serial) && (member = @pending.delete(serial))
        if m.type == 2
          m.body.first?.try { |value| scheme(value) }
        elsif member == "ReadOne" && m.error == "org.freedesktop.DBus.Error.UnknownMethod"
          ask("Read")
        elsif m.error.in?("org.freedesktop.DBus.Error.ServiceUnknown", "org.freedesktop.DBus.Error.NameHasNoOwner")
          close
        end
      when 4
        return unless m.interface == SETTINGS && m.member == "SettingChanged" && m.body.size == 3
        scheme(m.body[2]) if m.body[0] == NAMESPACE && m.body[1] == KEY
      end
    end

    private def scheme(value : Value) : Nil
      @color_scheme = case value
                      when 1 then ColorScheme::Dark
                      when 2 then ColorScheme::Light
                      else        ColorScheme::Default
                      end
    end

    # Handles each whole message read; closes on a malformed one.
    private def drain : Nil
      while !@closed && @data.size >= 16
        format = @data[0] == 'B'.ord ? IO::ByteFormat::BigEndian : IO::ByteFormat::LittleEndian
        size = (16 + format.decode(UInt32, @data[12, 4]).to_i64 + 7) // 8 * 8 + format.decode(UInt32, @data[4, 4])
        return close if size > LIMIT
        return if @data.size < size
        bytes = @data[0, size]
        @data = @data[size..]
        begin
          handle(Message.parse(bytes))
        rescue IndexError | ArgumentError | TypeCastError
          close
        end
      end
    end

    # Reads what is there; false once the bus hung up.
    private def fill : Bool
      buffer = uninitialized UInt8[4096]
      loop do
        n = LibC.read(@fd, buffer.to_unsafe, buffer.size)
        if n > 0
          joined = Bytes.new(@data.size + n)
          @data.copy_to(joined)
          buffer.to_slice[0, n].copy_to(joined + @data.size)
          @data = joined
          if @data.size > LIMIT
            close
            return false
          end
        elsif n < 0 && Errno.value == Errno::EINTR
          next
        elsif n < 0 && Errno.value == Errno::EAGAIN
          return true
        else
          close
          return false
        end
      end
    end

    private def send(bytes : Bytes) : Nil
      until bytes.empty? || @closed
        n = LibC.write(@fd, bytes.to_unsafe, bytes.size)
        if n >= 0
          bytes += n
        elsif Errno.value == Errno::EAGAIN
          poll(LibSys::POLLOUT, 100)
        elsif Errno.value != Errno::EINTR
          close
        end
      end
    end

    # Waits until the bus sent something, at most until *deadline*.
    private def wait(deadline : Time::Instant) : Bool
      left = (deadline - Time.instant).total_milliseconds.ceil.to_i
      left > 0 && poll(LibSys::POLLIN, left)
    end

    private def poll(events : Int16, ms : Int32) : Bool
      fds = Wayland::LibPoll::PollFd.new(fd: @fd, events: events)
      Wayland::LibPoll.poll(pointerof(fds), 1, ms) > 0
    end

    # :nodoc:
    # Encodes a message: *type* 1 call, 2 return, 3 error, 4 signal; the
    # block writes the body that *signature* describes.
    def self.encode(type : UInt8, serial : UInt32, *, path : String? = nil, interface : String? = nil,
                    member : String? = nil, error : String? = nil, reply_serial : UInt32? = nil,
                    destination : String? = nil, signature : String = "", & : Writer ->) : Bytes
      body = Writer.new
      yield body
      head = Writer.new
      head.byte('l'.ord)
      head.byte(type)
      head.byte(0)
      head.byte(1)
      head.u32(body.size)
      head.u32(serial)
      head.u32(0)
      head.field(1, "o", path)
      head.field(2, "s", interface)
      head.field(3, "s", member)
      head.field(4, "s", error)
      head.field(5, "u", reply_serial)
      head.field(6, "s", destination)
      head.field(8, "g", signature) unless signature.empty?
      head.patch(12, head.size - 16)
      head.align(8)
      head.write(body.to_slice)
      head.to_slice
    end

    # :nodoc:
    record Message, type : UInt8, serial : UInt32, reply_serial : UInt32?, interface : String?,
      member : String?, error : String?, body : Array(Value) do
      def self.parse(bytes : Bytes) : Message
        r = Reader.new(bytes)
        r.skip(1)
        type = r.value("y").as(UInt64).to_u8
        r.skip(6)
        serial = r.value("u").as(UInt64).to_u32
        fields = {} of UInt64 => Value
        r.value("a(yv)").as(Array).each do |field|
          pair = field.as(Array)
          fields[pair[0].as(UInt64)] = pair[1]
        end
        r.align(8)
        signature = fields[8_u64]?.try(&.as(String)) || ""
        new(type, serial, fields[5_u64]?.try(&.as(UInt64).to_u32), fields[2_u64]?.try(&.as(String)),
          fields[3_u64]?.try(&.as(String)), fields[4_u64]?.try(&.as(String)), r.values(signature))
      end
    end

    # :nodoc:
    class Writer
      @io = IO::Memory.new

      def size : Int32
        @io.pos
      end

      def to_slice : Bytes
        @io.to_slice
      end

      def align(n : Int32) : Nil
        until @io.pos % n == 0
          @io.write_byte(0_u8)
        end
      end

      def byte(b : Int) : Nil
        @io.write_byte(b.to_u8)
      end

      def u32(v : Int) : Nil
        align(4)
        @io.write_bytes(v.to_u32, IO::ByteFormat::LittleEndian)
      end

      def string(s : String) : Nil
        u32(s.bytesize)
        @io << s
        @io.write_byte(0_u8)
      end

      def signature(s : String) : Nil
        byte(s.bytesize)
        @io << s
        @io.write_byte(0_u8)
      end

      # Writes a variant holding the `u` *v*.
      def variant(v : UInt32) : Nil
        signature("u")
        u32(v)
      end

      def write(bytes : Bytes) : Nil
        @io.write(bytes)
      end

      # Writes the header field *code* unless *value* is nil.
      def field(code : Int32, type : String, value : String | UInt32 | Nil) : Nil
        return if value.nil?
        align(8)
        byte(code)
        signature(type)
        case value
        when UInt32 then u32(value)
        when String then type == "g" ? signature(value) : string(value)
        end
      end

      def patch(at : Int32, v : Int) : Nil
        end_at = @io.pos
        @io.pos = at
        @io.write_bytes(v.to_u32, IO::ByteFormat::LittleEndian)
        @io.pos = end_at
      end
    end

    # :nodoc:
    class Reader
      def initialize(@bytes : Bytes)
        @format = bytes[0] == 'B'.ord ? IO::ByteFormat::BigEndian : IO::ByteFormat::LittleEndian
        @pos = 0
      end

      def skip(n : Int32) : Nil
        @pos += n
      end

      def align(n : Int32) : Nil
        @pos = (@pos + n - 1) // n * n
      end

      # Reads one value of each complete type in *signature*.
      def values(signature : String) : Array(Value)
        list = [] of Value
        at = 0
        while at < signature.size
          after = Reader.type_end(signature, at)
          list << value(signature[at...after])
          at = after
        end
        list
      end

      # Reads a value of the complete type *type*; a variant gives its
      # content, a struct or dict entry an array of its fields.
      def value(type : String) : Value
        case type[0]
        when 'y'      then number(UInt8).to_u64
        when 'b'      then number(UInt32) != 0
        when 'n'      then number(Int16).to_i64
        when 'q'      then number(UInt16).to_u64
        when 'i'      then number(Int32).to_i64
        when 'u', 'h' then number(UInt32).to_u64
        when 'x'      then number(Int64)
        when 't'      then number(UInt64)
        when 'd'      then number(Float64)
        when 's', 'o' then text(number(UInt32).to_i)
        when 'g'      then text(number(UInt8).to_i)
        when 'v'      then value(text(number(UInt8).to_i))
        when 'a'
          size = number(UInt32).to_i
          element = type[1..]
          align(Reader.alignment(element[0]))
          stop = @pos + size
          raise IndexError.new if stop > @bytes.size
          list = [] of Value
          while @pos < stop
            list << value(element)
          end
          list
        when '(', '{'
          align(8)
          values(type[1...-1])
        else
          raise ArgumentError.new("unknown D-Bus type #{type}")
        end
      end

      private def number(type : T.class) : T forall T
        align(sizeof(T))
        v = @format.decode(T, @bytes[@pos, sizeof(T)])
        @pos += sizeof(T)
        v
      end

      private def text(size : Int32) : String
        s = String.new(@bytes[@pos, size])
        @pos += size + 1
        s
      end

      def self.alignment(code : Char) : Int32
        case code
        when 'n', 'q'                          then 2
        when 'b', 'i', 'u', 'h', 's', 'o', 'a' then 4
        when 'x', 't', 'd', '(', '{'           then 8
        else                                        1
        end
      end

      # Returns the index past the complete type starting at *at*.
      def self.type_end(signature : String, at : Int32) : Int32
        case signature[at]
        when 'a' then type_end(signature, at + 1)
        when '(', '{'
          depth = 0
          i = at
          loop do
            depth += 1 if signature[i].in?('(', '{')
            depth -= 1 if signature[i].in?(')', '}')
            i += 1
            return i if depth == 0
          end
        else at + 1
        end
      end
    end
  end
end
