# Clears an OpenGL window to a color that follows the pointer, and locks
# the pointer while the left button is held. Esc quits.
#
#   crystal run examples/opengl.cr
require "../src/fenestra"

module GLFunctions
  alias ClearColor = Proc(Float32, Float32, Float32, Float32, Nil)
  alias Clear = Proc(UInt32, Nil)
  alias Viewport = Proc(Int32, Int32, Int32, Int32, Nil)

  def self.load(name : String, type : T.class) : T forall T
    pointer = Fenestra.gl_proc_address(name)
    raise "missing #{name}" if pointer.null?
    T.new(pointer, Pointer(Void).null)
  end
end

window = Fenestra::Window.new("fenestra opengl", 640, 400)
window.create_gl_context(Fenestra::GLHints.new(api: :open_gl, major: 3, minor: 3))
window.swap_interval = 1

clear_color = GLFunctions.load("glClearColor", GLFunctions::ClearColor)
clear = GLFunctions.load("glClear", GLFunctions::Clear)
viewport = GLFunctions.load("glViewport", GLFunctions::Viewport)

hue = {0.2, 0.4}
window.on(Fenestra::MouseMotionEvent) do |motion|
  hue = {motion.x / window.width, motion.y / window.height}
end
window.on(Fenestra::RelativeMotionEvent) do |motion|
  hue = {(hue[0] + motion.dx / 500).clamp(0.0, 1.0), (hue[1] + motion.dy / 500).clamp(0.0, 1.0)}
end
window.on(Fenestra::PointerLockEvent) { |lock| puts "pointer locked: #{lock.locked?}" }

until window.should_close?
  window.each_event do |event|
    case event
    when Fenestra::KeyEvent
      window.close_requested if event.key.escape?
    when Fenestra::MousePressEvent
      window.pointer_lock = true if event.button.left?
    when Fenestra::MouseReleaseEvent
      window.pointer_lock = false if event.button.left?
    end
  end
  viewport.call(0, 0, window.pixel_width, window.pixel_height)
  clear_color.call(hue[0].to_f32, hue[1].to_f32, 0.6_f32, 1.0_f32)
  clear.call(0x4000_u32)
  window.swap_buffers
end
window.close
