module Fenestra
  # :nodoc:
  # Writes an animated GIF frame by frame as the frames arrive, each shown
  # until the next one's time.
  #
  # A frame stores only the box of pixels that changed, the unchanged ones
  # in it transparent. Frames of at most 255 colors keep them exactly;
  # others get a palette cut from their histogram where the colors spread
  # most. Frames that arrive less than `MIN_DELAY` hundredths of a second
  # apart replace each other, since browsers slow shorter delays down.
  class Gif
    # The shortest delay between frames, in hundredths of a second.
    MIN_DELAY = 2

    # Size of the LZW hash table: a prime above 4096 codes.
    private HASH = 5003

    # Bits per channel of the color histogram.
    private BITS = 5

    private SIDE = 1 << BITS

    # A box of the color histogram: the first and last bin along red,
    # green and blue.
    private alias Box = {Int32, Int32, Int32, Int32, Int32, Int32}

    getter width : Int32
    getter height : Int32
    getter frames = 0

    @pending : Bytes? = nil
    @pending_at = 0.0
    @shown : Bytes? = nil
    @start : Float64? = nil
    @written = 0
    @indices = Bytes.empty
    @colors = {} of UInt32 => UInt8
    @counts = Slice(Int32).new(SIDE ** 3)
    @sums = Slice(Int64).new(SIDE ** 3 * 3)
    @lut = Slice(UInt8).new(SIDE ** 3)
    @keys = Slice(Int32).new(HASH)
    @codes = Slice(Int32).new(HASH)
    @block = Bytes.new(255)
    @fill = 0
    @acc = 0_u32
    @nbits = 0

    # Starts a GIF of *width* x *height* pixels that loops, written to *io*.
    def initialize(@io : IO, @width : Int32, @height : Int32)
      raise ArgumentError.new("bad GIF size #{width}x#{height}") unless 0 < width <= 0xffff && 0 < height <= 0xffff
      @io.write("GIF89a".to_slice)
      u16(width)
      u16(height)
      # No global color table, 8 bit color resolution.
      @io.write_byte(0x70_u8)
      @io.write_byte(0_u8)
      @io.write_byte(0_u8)
      @io.write_byte(0x21_u8)
      @io.write_byte(0xff_u8)
      @io.write_byte(11_u8)
      @io.write("NETSCAPE2.0".to_slice)
      @io.write_byte(3_u8)
      @io.write_byte(1_u8)
      u16(0)
      @io.write_byte(0_u8)
    end

    # Adds the frame of RGBA pixels *rgba*, top row first, shown from *ms*
    # milliseconds on; alpha is ignored. Takes ownership of *rgba*.
    def add(rgba : Bytes, ms : Float64) : Nil
      raise ArgumentError.new("#{rgba.size} bytes for #{@width}x#{@height}") unless rgba.size == @width * @height * 4
      @start ||= ms
      if pending = @pending
        return if pending == rgba
        if ms - @pending_at < MIN_DELAY * 10
          @pending = rgba
          return
        end
        emit(pending, ms)
      end
      @pending = rgba
      @pending_at = ms
    end

    # Shows the last frame until *ms* and ends the GIF; the IO stays open.
    def finish(ms : Float64) : Nil
      if pending = @pending
        emit(pending, Math.max(ms, @pending_at + MIN_DELAY * 10))
        @pending = nil
      end
      @io.write_byte(0x3b_u8)
      @io.flush
    end

    private def emit(rgba : Bytes, upto : Float64) : Nil
      total = ((upto - (@start || upto)) / 10).round.to_i
      delay = Math.max(total - @written, MIN_DELAY)
      @written += delay
      write_frame(rgba, delay)
      @shown = rgba
      @frames += 1
    end

    private def write_frame(rgba : Bytes, delay : Int32) : Nil
      shown = @shown
      x0, y0, x1, y1 = shown ? changed(rgba, shown) : {0, 0, @width, @height}
      # Nothing changed: one transparent pixel carries the delay.
      x0, y0, x1, y1 = 0, 0, 1, 1 if x0 >= x1
      w = x1 - x0
      h = y1 - y0
      palette = quantize(rgba, shown, x0, y0, w, h)
      bits = Math.max(1, Math.log2(palette.size).ceil.to_i)
      # Graphic control: leave the frame in place, index 0 transparent
      # after the first frame.
      @io.write_byte(0x21_u8)
      @io.write_byte(0xf9_u8)
      @io.write_byte(4_u8)
      @io.write_byte(shown ? 0x05_u8 : 0x04_u8)
      u16(delay)
      @io.write_byte(0_u8)
      @io.write_byte(0_u8)
      @io.write_byte(0x2c_u8)
      u16(x0)
      u16(y0)
      u16(w)
      u16(h)
      @io.write_byte((0x80 | (bits - 1)).to_u8)
      (1 << bits).times do |i|
        c = palette[i]? || 0_u32
        @io.write_byte((c & 0xff).to_u8)
        @io.write_byte((c >> 8 & 0xff).to_u8)
        @io.write_byte((c >> 16 & 0xff).to_u8)
      end
      lzw(@indices[0, w * h], Math.max(bits, 2))
    end

    # The box (x0, y0, x1, y1) of the pixels of *a* that differ from *b*;
    # empty when none do.
    private def changed(a : Bytes, b : Bytes) : {Int32, Int32, Int32, Int32}
      pa = a.to_unsafe.as(UInt32*)
      pb = b.to_unsafe.as(UInt32*)
      x0 = @width
      y0 = @height
      x1 = 0
      y1 = 0
      @height.times do |y|
        row = y * @width
        first = -1
        last = -1
        @width.times do |x|
          next if pa[row + x] == pb[row + x]
          first = x if first < 0
          last = x
        end
        next if first < 0
        y0 = y if y < y0
        y1 = y + 1
        x0 = first if first < x0
        x1 = last + 1 if last + 1 > x1
      end
      {x0, y0, x1, y1}
    end

    # Fills `@indices` for the box at *x0*, *y0* of *w* x *h* pixels and
    # returns the palette as packed RGB; with *shown*, index 0 is the
    # transparent one, for pixels it already shows.
    private def quantize(rgba : Bytes, shown : Bytes?, x0 : Int32, y0 : Int32, w : Int32, h : Int32) : Array(UInt32)
      @indices = Bytes.new(w * h) if @indices.size < w * h
      pa = rgba.to_unsafe.as(UInt32*)
      pb = shown.try(&.to_unsafe.as(UInt32*))
      first = pb ? 1 : 0
      exact(pa, pb, x0, y0, w, h, first) || cut(pa, pb, x0, y0, w, h, first)
    end

    # The palette of the box's colors when they fit, nil otherwise.
    private def exact(pa : UInt32*, pb : UInt32*?, x0 : Int32, y0 : Int32, w : Int32, h : Int32,
                      first : Int32) : Array(UInt32)?
      @colors.clear
      palette = Array(UInt32).new(256)
      palette << 0_u32 if first == 1
      h.times do |dy|
        row = (y0 + dy) * @width + x0
        w.times do |dx|
          i = row + dx
          if pb && pa[i] == pb[i]
            @indices[dy * w + dx] = 0_u8
            next
          end
          rgb = pa[i] & 0xffffff
          index = @colors[rgb]? || begin
            return if palette.size >= 256
            @colors[rgb] = palette.size.to_u8.tap { palette << rgb }
          end
          @indices[dy * w + dx] = index
        end
      end
      palette << 0_u32 if palette.empty?
      palette
    end

    # A palette of the box's changed pixels, cut from their histogram,
    # `@indices` mapped to it.
    private def cut(pa : UInt32*, pb : UInt32*?, x0 : Int32, y0 : Int32, w : Int32, h : Int32,
                    first : Int32) : Array(UInt32)
      @counts.fill(0)
      @sums.fill(0_i64)
      h.times do |dy|
        row = (y0 + dy) * @width + x0
        w.times do |dx|
          i = row + dx
          next if pb && pa[i] == pb[i]
          c = pa[i]
          k = bin(c)
          @counts[k] += 1
          @sums[k * 3] += c & 0xff
          @sums[k * 3 + 1] += c >> 8 & 0xff
          @sums[k * 3 + 2] += c >> 16 & 0xff
        end
      end
      boxes = [shrink({0, SIDE - 1, 0, SIDE - 1, 0, SIDE - 1})]
      scores = [score(boxes[0])]
      while boxes.size < 256 - first
        best = -1
        most = 0.0
        scores.each_with_index do |s, i|
          if s > most
            most = s
            best = i
          end
        end
        break if best < 0
        head, tail = split(boxes[best])
        boxes[best] = head
        scores[best] = score(head)
        boxes << tail
        scores << score(tail)
      end
      palette = Array(UInt32).new(boxes.size + first)
      palette << 0_u32 if first == 1
      boxes.each do |b|
        index = palette.size.to_u8
        n = 0_i64
        r = g = bl = 0_i64
        each_bin(b) do |k|
          @lut[k] = index
          n += @counts[k]
          r += @sums[k * 3]
          g += @sums[k * 3 + 1]
          bl += @sums[k * 3 + 2]
        end
        n = 1_i64 if n == 0
        palette << ((r // n) | (g // n) << 8 | (bl // n) << 16).to_u32
      end
      h.times do |dy|
        row = (y0 + dy) * @width + x0
        w.times do |dx|
          i = row + dx
          @indices[dy * w + dx] = pb && pa[i] == pb[i] ? 0_u8 : @lut[bin(pa[i])]
        end
      end
      palette
    end

    private def bin(c : UInt32) : Int32
      s = 8 - BITS
      ((c & 0xff) >> s | (c >> 8 & 0xff) >> s << BITS | (c >> 16 & 0xff) >> s << (2 * BITS)).to_i
    end

    private def each_bin(b : Box, &) : Nil
      (b[4]..b[5]).each do |bl|
        (b[2]..b[3]).each do |g|
          (b[0]..b[1]).each { |r| yield r | g << BITS | bl << (2 * BITS) }
        end
      end
    end

    # How much the box's pixels spread: the sum of their squared distances
    # from their mean, in bins.
    private def score(b : Box) : Float64
      spread(b).sum
    end

    # The squared distances of the box's pixels from their mean along each
    # axis, in bins.
    private def spread(b : Box) : StaticArray(Float64, 3)
      n = 0_i64
      s = StaticArray(Int64, 3).new(0_i64)
      ss = StaticArray(Int64, 3).new(0_i64)
      each_bin(b) do |k|
        m = @counts[k].to_i64
        next if m == 0
        c = coords(k)
        3.times do |a|
          s[a] += m * c[a]
          ss[a] += m * c[a] * c[a]
        end
        n += m
      end
      spreads = StaticArray(Float64, 3).new(0.0)
      return spreads if n == 0
      3.times { |a| spreads[a] = ss[a] - s[a].to_f * s[a] / n }
      spreads
    end

    private def coords(k : Int32) : {Int32, Int32, Int32}
      {k & (SIDE - 1), k >> BITS & (SIDE - 1), k >> (2 * BITS)}
    end

    # *b* shrunk to the bins that hold pixels.
    private def shrink(b : Box) : Box
      lo = StaticArray(Int32, 3).new(SIDE)
      hi = StaticArray(Int32, 3).new(-1)
      each_bin(b) do |k|
        next if @counts[k] == 0
        c = coords(k)
        3.times do |a|
          lo[a] = c[a] if c[a] < lo[a]
          hi[a] = c[a] if c[a] > hi[a]
        end
      end
      return b if hi[0] < 0
      {lo[0], hi[0], lo[1], hi[1], lo[2], hi[2]}
    end

    # *b* cut in two across the axis its pixels spread most along, where
    # the two halves spread least.
    private def split(b : Box) : {Box, Box}
      sp = spread(b)
      axis = (0..2).max_by { |a| sp[a] }
      lo = b[axis * 2]
      hi = b[axis * 2 + 1]
      planes = Slice(Int64).new(hi - lo + 1)
      each_bin(b) { |k| planes[coords(k)[axis] - lo] += @counts[k] }
      n = s = ss = 0_i64
      planes.each_with_index do |m, i|
        n += m
        s += m * i
        ss += m * i * i
      end
      at = lo
      least = Float64::INFINITY
      nl = sl = ssl = 0_i64
      (0...planes.size - 1).each do |i|
        m = planes[i]
        nl += m
        sl += m * i
        ssl += m * i * i
        nr = n - nl
        next if nl == 0 || nr == 0
        sr = s - sl
        err = ssl - sl.to_f * sl / nl + (ss - ssl) - sr.to_f * sr / nr
        if err < least
          least = err
          at = lo + i
        end
      end
      a = b.to_a
      c = b.to_a
      a[axis * 2 + 1] = at
      c[axis * 2] = at + 1
      {shrink(tuple(a)), shrink(tuple(c))}
    end

    private def tuple(a : Array(Int32)) : Box
      {a[0], a[1], a[2], a[3], a[4], a[5]}
    end

    # Writes *indices* LZW coded in sub-blocks, codes starting at *min* + 1
    # bits.
    private def lzw(indices : Bytes, min : Int32) : Nil
      @io.write_byte(min.to_u8)
      clear = 1 << min
      eoi = clear + 1
      @fill = 0
      @acc = 0_u32
      @nbits = 0
      bits = min + 1
      limit = 1 << bits
      code = eoi + 1
      @keys.fill(-1)
      bits, limit = put(clear, bits, limit, code)
      prefix = indices[0].to_i
      (1...indices.size).each do |i|
        c = indices[i].to_i
        key = prefix << 8 | c
        h = (c << 4) ^ prefix
        found = -1
        step = h == 0 ? 1 : HASH - h
        while (k = @keys[h]) >= 0
          if k == key
            found = @codes[h]
            break
          end
          h -= step
          h += HASH if h < 0
        end
        if found >= 0
          prefix = found
          next
        end
        bits, limit = put(prefix, bits, limit, code)
        prefix = c
        if code >= 4095
          bits, limit = put(clear, bits, limit, code)
          code = eoi + 1
          bits = min + 1
          limit = 1 << bits
          @keys.fill(-1)
        else
          @keys[h] = key
          @codes[h] = code
          code += 1
        end
      end
      bits, limit = put(prefix, bits, limit, code)
      put(eoi, bits, limit, code)
      if @nbits > 0
        byte((@acc & 0xff).to_u8)
      end
      if @fill > 0
        @io.write_byte(@fill.to_u8)
        @io.write(@block[0, @fill])
      end
      @io.write_byte(0_u8)
    end

    # Writes *value* in *bits* bits; returns the code width for the next
    # code, wider once *next_code* reaches *limit*.
    private def put(value : Int32, bits : Int32, limit : Int32, next_code : Int32) : {Int32, Int32}
      @acc |= value.to_u32 << @nbits
      @nbits += bits
      while @nbits >= 8
        byte((@acc & 0xff).to_u8)
        @acc >>= 8
        @nbits -= 8
      end
      if next_code >= limit && bits < 12
        bits += 1
        limit = 1 << bits
      end
      {bits, limit}
    end

    private def byte(b : UInt8) : Nil
      @block[@fill] = b
      @fill += 1
      return unless @fill == 255
      @io.write_byte(255_u8)
      @io.write(@block)
      @fill = 0
    end

    private def u16(v : Int32) : Nil
      @io.write_byte((v & 0xff).to_u8)
      @io.write_byte((v >> 8 & 0xff).to_u8)
    end
  end
end
