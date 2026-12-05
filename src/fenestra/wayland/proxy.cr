module Fenestra
  # :nodoc:
  # Thin wrappers over libwayland's proxies. Requests are generated typed
  # methods; events reach the block of `Proxy#on_event` with their opcode
  # and raw arguments.
  module Wayland
    alias Args = Pointer(LibWayland::Argument)
    alias Table = Array({String, Int32, Array({String, String, Array(String?)}), Array({String, String, Array(String?)})})

    @@interfaces = {} of String => Pointer(LibWayland::Interface)
    @@error : Exception?

    @@tables : Array(Table) = [PROTOCOL]

    # Adds the interfaces of *table*, in the form of `PROTOCOL`, to those
    # built on first use; call before any connection.
    def self.register(table : Table) : Nil
      raise Error.new("Wayland interfaces are built already") unless @@interfaces.empty?
      @@tables << table
    end

    # Returns the C description of the interface *name*, building every
    # registered interface on first use; they live as long as the process.
    def self.interface(name : String) : Pointer(LibWayland::Interface)
      build if @@interfaces.empty?
      @@interfaces[name]
    end

    private def self.build : Nil
      all = @@tables.flatten
      list = Pointer(LibWayland::Interface).new(LibC.malloc(sizeof(LibWayland::Interface) * all.size).address)
      all.each_with_index { |(name, _, _, _), i| @@interfaces[name] = list + i }
      all.each_with_index do |(name, version, requests, events), i|
        list[i] = LibWayland::Interface.new(name: name.to_unsafe, version: version,
          method_count: requests.size, methods: messages(requests),
          event_count: events.size, events: messages(events))
      end
    end

    private def self.messages(list : Array({String, String, Array(String?)})) : Pointer(LibWayland::Message)
      result = Pointer(LibWayland::Message).new(LibC.malloc(sizeof(LibWayland::Message) * Math.max(list.size, 1)).address)
      list.each_with_index do |(name, signature, types), i|
        table = Pointer(Pointer(LibWayland::Interface)).new(
          LibC.malloc(sizeof(Pointer(LibWayland::Interface)) * Math.max(types.size, 1)).address)
        types.each_with_index do |t, j|
          table[j] = t ? @@interfaces[t] : Pointer(LibWayland::Interface).null
        end
        result[i] = LibWayland::Message.new(name: name.to_unsafe, signature: signature.to_unsafe, types: table)
      end
      result
    end

    # Converts a 24.8 fixed-point argument.
    def self.fixed(value : Int32) : Float64
      value / 256.0
    end

    # Returns the string argument at *i*; nil when the server sent none.
    def self.string(args : Args, i : Int32) : String?
      ptr = args[i].s
      ptr.null? ? nil : String.new(ptr)
    end

    # Returns the array argument at *i* as bytes valid during the event.
    def self.bytes(args : Args, i : Int32) : Bytes
      a = args[i].a
      a.null? ? Bytes.empty : Bytes.new(a.value.data.as(UInt8*), a.value.size, read_only: true)
    end

    protected def self.error=(error : Exception) : Exception
      @@error ||= error
      error
    end

    # Raises the first exception an event block raised during the last
    # dispatch.
    def self.raise_pending : Nil
      if error = @@error
        @@error = nil
        raise error
      end
    end

    DISPATCH = LibWayland::Dispatcher.new do |_, target, opcode, _, args|
      data = LibWayland.wl_proxy_get_user_data(target)
      unless data.null?
        begin
          data.as(Proxy).dispatch(opcode, args)
        rescue ex
          Wayland.error = ex
        end
      end
      0
    end

    abstract class Proxy
      DESTROY = 1_u32

      getter to_unsafe : Void*
      getter? destroyed = false
      @handler : Proc(UInt32, Args, Nil)?

      def initialize(@to_unsafe : Void*)
        raise Error.new("Wayland request failed") if @to_unsafe.null?
      end

      def version : UInt32
        LibWayland.wl_proxy_get_version(@to_unsafe)
      end

      # Calls *block* with each event; whoever calls it keeps the proxy
      # referenced for as long as events may come.
      def on_event(&block : UInt32, Args ->) : self
        @handler = block
        LibWayland.wl_proxy_add_dispatcher(@to_unsafe, DISPATCH, Pointer(Void).null, self.as(Void*))
        self
      end

      protected def dispatch(opcode : UInt32, args : Args) : Nil
        @handler.try &.call(opcode, args)
      end

      # Destroys the proxy without telling the server, for objects without
      # a destructor request.
      def destroy : Nil
        return if @destroyed
        @destroyed = true
        LibWayland.wl_proxy_destroy(@to_unsafe)
      end

      def ==(other : Proxy) : Bool
        @to_unsafe == other.to_unsafe
      end

      def ==(other : Void*) : Bool
        @to_unsafe == other
      end

      protected def marshal(opcode : UInt32, interface : Pointer(LibWayland::Interface), version : UInt32,
                            flags : UInt32, *args) : Void*
        raise Error.new("Wayland object used after it was destroyed") if @destroyed
        values = uninitialized LibWayland::Argument[20]
        args.each_with_index { |a, i| values[i] = a }
        LibWayland.wl_proxy_marshal_array_flags(@to_unsafe, opcode, interface, version, flags, values.to_unsafe)
      end

      def self.arg(value : Int32) : LibWayland::Argument
        a = LibWayland::Argument.new
        a.i = value
        a
      end

      def self.arg(value : UInt32) : LibWayland::Argument
        a = LibWayland::Argument.new
        a.u = value
        a
      end

      def self.arg(value : Float64) : LibWayland::Argument
        a = LibWayland::Argument.new
        a.f = (value * 256.0).round.to_i32
        a
      end

      def self.arg(value : String?) : LibWayland::Argument
        a = LibWayland::Argument.new
        a.s = value ? value.to_unsafe : Pointer(UInt8).null
        a
      end

      def self.arg(value : Proxy?) : LibWayland::Argument
        a = LibWayland::Argument.new
        a.o = value ? value.to_unsafe : Pointer(Void).null
        a
      end

      def self.arg(value : Bytes) : LibWayland::Argument
        array = Pointer(LibWayland::Array).malloc(1)
        array.value = LibWayland::Array.new(size: value.size, alloc: value.size, data: value.to_unsafe.as(Void*))
        a = LibWayland::Argument.new
        a.a = array
        a
      end
    end
  end
end
