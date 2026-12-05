require "compress/zlib"
require "digest/crc32"

module Fenestra
  # :nodoc:
  # Encodes RGBA rows, top row first, as an 8-bit PNG.
  module PNG
    private SIGNATURE = Bytes[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

    def self.encode(rgba : Bytes, width : Int32, height : Int32) : Bytes
      raise ArgumentError.new("Expected #{width * height * 4} bytes, got #{rgba.size}") if rgba.size != width * height * 4
      io = IO::Memory.new
      io.write(SIGNATURE)
      header = IO::Memory.new
      header.write_bytes(width.to_u32, IO::ByteFormat::BigEndian)
      header.write_bytes(height.to_u32, IO::ByteFormat::BigEndian)
      header.write(Bytes[8, 6, 0, 0, 0])
      chunk(io, "IHDR", header.to_slice)
      data = IO::Memory.new
      Compress::Zlib::Writer.open(data) do |z|
        stride = width * 4
        filtered = Bytes.new(stride + 1)
        previous = Bytes.new(stride)
        height.times do |y|
          row = rgba[y * stride, stride]
          # Up filter: rows of a UI repeat their neighbours.
          filtered[0] = 2_u8
          stride.times { |i| filtered[i + 1] = row[i] &- previous[i] }
          z.write(filtered)
          previous = row
        end
      end
      chunk(io, "IDAT", data.to_slice)
      chunk(io, "IEND", Bytes.empty)
      io.to_slice
    end

    private def self.chunk(io : IO, type : String, body : Bytes) : Nil
      io.write_bytes(body.size.to_u32, IO::ByteFormat::BigEndian)
      io << type
      io.write(body)
      crc = Digest::CRC32.update(body, Digest::CRC32.update(type.to_slice, Digest::CRC32.initial))
      io.write_bytes(crc, IO::ByteFormat::BigEndian)
    end
  end
end
