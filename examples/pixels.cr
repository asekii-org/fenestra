# Draws pixels on the CPU: a gradient, a square under the pointer, and
# every event printed. Drop files on the window to list them.
#
#   crystal run examples/pixels.cr
require "../src/fenestra"

window = Fenestra::Window.new("fenestra pixels", 640, 400, app_id: "fenestra.pixels")

window.on(Fenestra::DropEvent) do |drop|
  drop.paths.each { |path| puts "dropped #{path}" }
  puts "dropped text #{drop.text.inspect}" if drop.text
end

pixels = Bytes.new(0)
dirty = true
frame_pending = false

until window.should_close?
  window.wait_events
  window.each_event do |event|
    case event
    when Fenestra::KeyEvent
      window.close_requested if event.key.escape?
      window.fullscreen = !window.fullscreen? if event.key.f11? && event.action.press?
      p event
    when Fenestra::FrameEvent
      frame_pending = false
    when Fenestra::MouseMotionEvent, Fenestra::ResizeEvent, Fenestra::MouseEnterEvent,
         Fenestra::MouseLeaveEvent
      dirty = true
    else
      p event
    end
  end
  next unless dirty && !frame_pending

  width, height = window.pixel_width, window.pixel_height
  pixels = Bytes.new(width * height * 4) if pixels.size != width * height * 4
  mx, my = window.mouse_position
  mx *= window.scale
  my *= window.scale
  size = 40 * window.scale
  height.times do |y|
    row = y * width * 4
    width.times do |x|
      i = row + x * 4
      inside = window.mouse_inside? && (x - mx).abs < size && (y - my).abs < size
      pixels[i] = inside ? 255_u8 : (x * 255 // width).to_u8
      pixels[i + 1] = inside ? 255_u8 : (y * 255 // height).to_u8
      pixels[i + 2] = inside ? 255_u8 : 96_u8
      pixels[i + 3] = 255_u8
    end
  end
  window.blit(pixels, width, height)
  dirty = false
  frame_pending = true
end
window.close
