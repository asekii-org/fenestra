require "./fenestra/lib/wayland"
require "./fenestra/lib/xkb"
require "./fenestra/lib/egl"
require "./fenestra/wayland/proxy"
require "./fenestra/wayland/protocols"
require "./fenestra/key"
require "./fenestra/event"
require "./fenestra/keyboard"
require "./fenestra/gl"
require "./fenestra/shm"
require "./fenestra/dmabuf"
require "./fenestra/connection"
require "./fenestra/output"
require "./fenestra/window"
require "./fenestra/popup"
require "./fenestra/layer_surface"
require "./fenestra/subsurface"
require "./fenestra/session_lock"

# Desktop windows on Wayland with no toolkit.
#
# A `Window` shows pixels (`Window#blit`), GPU buffers (`Window#present`)
# or OpenGL drawing (`Window#create_gl_context`), and hands out keyboard,
# mouse and window events as `Event`s.
module Fenestra
  VERSION = {{ `shards version #{__DIR__}`.chomp.stringify }}

  # Raised when the compositor or the graphics driver cannot do what was
  # asked.
  class Error < Exception
  end

  # :nodoc:
  def self.now_ms : Float64
    LibC.clock_gettime(LibC::CLOCK_MONOTONIC, out ts)
    ts.tv_sec.to_f64 * 1000.0 + ts.tv_nsec.to_f64 / 1.0e6
  end
end
