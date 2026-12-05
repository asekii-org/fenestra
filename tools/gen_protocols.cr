# Generates src/fenestra/wayland/protocols.cr from the Wayland
# protocol XML files installed with libwayland and wayland-protocols, and
# spec/support/protocols.cr from tools/protocols/*.xml. tools/vendor holds
# protocols no common package installs (KDE's blur).
#
#   crystal run tools/gen_protocols.cr
require "xml"

PROTOCOLS = {
  {"wayland-client", "wayland.xml"},
  {"wayland-protocols", "stable/xdg-shell/xdg-shell.xml"},
  {"wayland-protocols", "stable/viewporter/viewporter.xml"},
  {"wayland-protocols", "stable/linux-dmabuf/linux-dmabuf-v1.xml"},
  {"wayland-protocols", "staging/fractional-scale/fractional-scale-v1.xml"},
  {"wayland-protocols", "staging/cursor-shape/cursor-shape-v1.xml"},
  {"wayland-protocols", "staging/xdg-activation/xdg-activation-v1.xml"},
  {"wayland-protocols", "staging/ext-background-effect/ext-background-effect-v1.xml"},
  {"wayland-protocols", "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml"},
  {"wayland-protocols", "unstable/text-input/text-input-unstable-v3.xml"},
  {"wayland-protocols", "unstable/relative-pointer/relative-pointer-unstable-v1.xml"},
  {"wayland-protocols", "unstable/pointer-constraints/pointer-constraints-unstable-v1.xml"},
  {"wayland-protocols", "unstable/xdg-output/xdg-output-unstable-v1.xml"},
  {"wayland-protocols", "unstable/xdg-foreign/xdg-foreign-unstable-v2.xml"},
  {"wayland-protocols", "staging/xdg-dialog/xdg-dialog-v1.xml"},
  {"wayland-protocols", "staging/xdg-toplevel-icon/xdg-toplevel-icon-v1.xml"},
  {"wayland-protocols", "staging/xdg-toplevel-tag/xdg-toplevel-tag-v1.xml"},
  {"wayland-protocols", "staging/ext-session-lock/ext-session-lock-v1.xml"},
}

# Protocols kept in tools/vendor: not installed by a common package.
VENDORED = {"kde-blur.xml", "wlr-layer-shell-unstable-v1.xml"}

# Interfaces left out: obsolete or for other kinds of clients.
SKIP = {"wl_shell", "wl_shell_surface", "wl_touch", "wl_fixes"}

KEYWORDS = %w[abstract alias annotation as asm begin break case class def do else elsif end ensure enum extend
  false for fun if in include instance_sizeof lib macro module next nil of offsetof out pointerof private
  protected require rescue return select self sizeof struct super then true type typeof uninitialized
  union unless until verbatim when while with yield]

record Arg, name : String, type : String, interface : String?, nullable : Bool
record Message, name : String, since : Int32, destructor : Bool, args : Array(Arg)
record Entry, name : String, value : String
record Enumeration, name : String, entries : Array(Entry)
record Interface, name : String, version : Int32, requests : Array(Message), events : Array(Message),
  enums : Array(Enumeration)

def pkgdatadir(package : String) : String
  dir = `pkg-config --variable=pkgdatadir #{package}`.strip
  abort "pkg-config does not know #{package}" if dir.empty? || !$?.success?
  dir
end

def messages(node : XML::Node, kind : String) : Array(Message)
  node.children.select { |c| c.element? && c.name == kind }.map do |m|
    args = m.children.select { |c| c.element? && c.name == "arg" }.map do |a|
      Arg.new(a["name"], a["type"], a["interface"]?, a["allow-null"]? == "true")
    end
    Message.new(m["name"], (m["since"]? || "1").to_i, m["type"]? == "destructor", args)
  end
end

def camel(name : String) : String
  name.split('_').join(&.capitalize)
end

def ident(name : String) : String
  KEYWORDS.includes?(name) ? "#{name}_" : name
end

def constant(name : String) : String
  name = name.upcase
  name[0].ascii_number? ? "N#{name}" : name
end

def signature(m : Message) : String
  String.build do |io|
    io << m.since if m.since > 1
    m.args.each do |a|
      io << '?' if a.nullable
      if a.type == "new_id" && a.interface.nil?
        io << "sun"
      else
        io << {"int" => 'i', "uint" => 'u', "fixed" => 'f', "string" => 's', "object" => 'o', "new_id" => 'n',
               "array" => 'a', "fd" => 'h'}[a.type]
      end
    end
  end
end

def types(m : Message, known : Set(String)) : Array(String?)
  m.args.flat_map do |a|
    if a.type == "new_id" && a.interface.nil?
      [nil, nil, nil] of String?
    elsif (a.type == "object" || a.type == "new_id") && (i = a.interface) && known.includes?(i)
      [i] of String?
    else
      [nil] of String?
    end
  end
end

def crystal_type(a : Arg, known : Set(String)) : String
  type = case a.type
         when "int", "fd" then "Int32"
         when "uint"      then "UInt32"
         when "fixed"     then "Float64"
         when "string"    then "String"
         when "array"     then "Bytes"
         else
           (i = a.interface) && known.includes?(i) ? camel(i) : "Proxy"
         end
  a.nullable ? "#{type}?" : type
end

def emit_request(io : IO, iface : Interface, m : Message, opcode : Int32, known : Set(String)) : Nil
  new_id = m.args.find { |a| a.type == "new_id" }
  params = [] of String
  values = [] of String
  free = false
  m.args.each do |a|
    if a.type == "new_id"
      if a.interface.nil?
        free = true
        params << "type : T.class" << "version : UInt32"
        values << "Proxy.arg(T::NAME)" << "Proxy.arg(version)" << "Proxy.arg(0_u32)"
      else
        values << "Proxy.arg(0_u32)"
      end
    else
      params << "#{ident(a.name)} : #{crystal_type(a, known)}"
      values << "Proxy.arg(#{ident(a.name)})"
    end
  end
  name = ident(m.name)
  flags = m.destructor ? "Proxy::DESTROY" : "0_u32"
  io << "    def " << name
  io << '(' << params.join(", ") << ')' unless params.empty?
  if new_id && free
    io << " : T forall T\n"
    io << "      T.new(marshal(" << opcode << "_u32, T.interface, version, " << flags << ", " << values.join(", ") << "))\n"
  elsif new_id && (i = new_id.interface)
    io << " : " << camel(i) << "\n"
    io << "      " << camel(i) << ".new(marshal(" << opcode << "_u32, " << camel(i) << ".interface, version, " << flags
    io << ", " << values.join(", ") << "))\n"
  else
    io << " : Nil\n"
    io << "      marshal(" << opcode << "_u32, Pointer(LibWayland::Interface).null, version, " << flags
    io << (values.empty? ? "" : ", ") << values.join(", ") << ")\n"
    io << "      @destroyed = true\n" if m.destructor
  end
  io << "    end\n\n"
end

def message_table(io : IO, list : Array(Message), known : Set(String)) : Nil
  io << '['
  list.each_with_index do |m, i|
    io << ", " if i > 0
    io << '{' << m.name.inspect << ", " << signature(m).inspect << ", ["
    types(m, known).each_with_index do |t, j|
      io << ", " if j > 0
      io << (t ? t.inspect : "nil")
    end
    io << "] of String?}"
  end
  io << "] of {String, String, Array(String?)}"
end

def parse(files : Enumerable(String)) : Array(Interface)
  interfaces = [] of Interface
  files.each do |file|
    doc = XML.parse(File.read(file))
    doc.xpath_nodes("/protocol/interface").each do |node|
      next if SKIP.includes?(node["name"])
      enums = node.children.select { |c| c.element? && c.name == "enum" }.map do |e|
        entries = e.children.select { |c| c.element? && c.name == "entry" }.map { |c| Entry.new(c["name"], c["value"]) }
        Enumeration.new(e["name"], entries)
      end
      interfaces << Interface.new(node["name"], node["version"].to_i, messages(node, "request"), messages(node, "event"),
        enums)
    end
  end
  interfaces
end

def write(path : String, interfaces : Array(Interface), known : Set(String), table : String) : Nil
  code = String.build do |io|
    io << "# Generated by tools/gen_protocols.cr from the Wayland protocol XML files; do not edit.\n"
    io << "module Fenestra\n"
    io << "  module Wayland\n"
    io << "    # :nodoc:\n"
    io << "    # Name, version, requests and events of every interface: each message as name,\n"
    io << "    # libwayland signature and the interface of each argument.\n"
    io << "    " << table << " = [\n"
    interfaces.each do |iface|
      io << "      {" << iface.name.inspect << ", " << iface.version << ",\n        "
      message_table(io, iface.requests, known)
      io << ",\n        "
      message_table(io, iface.events, known)
      io << "},\n"
    end
    io << "    ] of {String, Int32, Array({String, String, Array(String?)}), Array({String, String, Array(String?)})}\n\n"
    interfaces.each do |iface|
      io << "    # :nodoc:\n"
      io << "    class " << camel(iface.name) << " < Proxy\n"
      io << "      NAME    = " << iface.name.inspect << "\n"
      io << "      VERSION = " << iface.version << "_u32\n"
      iface.events.each_with_index do |e, i|
        io << "      ON_" << e.name.upcase << " = " << i << "_u32\n"
      end
      iface.enums.each do |e|
        io << "\n      module " << camel(e.name) << "\n"
        e.entries.each do |entry|
          io << "        " << constant(entry.name) << " = " << entry.value << "_u32\n"
        end
        io << "      end\n"
      end
      io << "\n      class_getter interface : Pointer(LibWayland::Interface) { Wayland.interface(NAME) }\n\n"
      iface.requests.each_with_index do |m, i|
        buffer = IO::Memory.new
        emit_request(buffer, iface, m, i, known)
        io << buffer.to_s.gsub(/^    /m, "      ")
      end
      io << "    end\n\n"
    end
    io << "  end\n"
    io << "end\n"
  end
  File.write(path, code)
  system("crystal", ["tool", "format", path])
  puts "wrote #{path} (#{interfaces.size} interfaces)"
end

root = File.join(__DIR__, "..")
interfaces = parse(PROTOCOLS.map { |package, file| File.join(pkgdatadir(package), file) } +
                   VENDORED.map { |file| File.join(__DIR__, "vendor", file) })
known = interfaces.map(&.name).to_set
write(File.join(root, "src", "fenestra", "wayland", "protocols.cr"), interfaces, known, "PROTOCOL")

# Virtual input devices the specs drive a nested compositor with.
spec_interfaces = parse(Dir.glob(File.join(__DIR__, "protocols", "*.xml")).sort)
spec_known = known + spec_interfaces.map(&.name).to_set
write(File.join(root, "spec", "support", "protocols.cr"), spec_interfaces, spec_known, "SPEC_PROTOCOL")
