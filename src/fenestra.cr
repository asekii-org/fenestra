require "wayland"
require "wayland/window"
require "./fenestra/lib/wayland"
require "./fenestra/lib/xkb"
require "gfxutil/gl"
require "./fenestra/input/key"
require "./fenestra/input/event"
require "./fenestra/input/keyboard"
require "./fenestra/graphics/gl"
require "./fenestra/graphics/shm"
require "./fenestra/graphics/dmabuf"
require "./fenestra/connection/connection"
require "./fenestra/platform/output"
require "./fenestra/surface/window"
require "./fenestra/surface/popup"
require "./fenestra/surface/layer_surface"
require "./fenestra/surface/subsurface"
require "./fenestra/surface/session_lock"
require "./fenestra/platform/portal"

# Desktop windows on Wayland with no toolkit.
#
# A `Window` shows pixels (`Window#blit`), GPU buffers (`Window#present`)
# or OpenGL drawing (`Window#create_gl_context`), and hands out keyboard,
# mouse and window events as `Event`s.
module Fenestra
  VERSION = {{ `shards version #{__DIR__}`.chomp.stringify }}

  # Raised when the compositor or the graphics driver cannot do what was
  # asked.
  alias Error = ::Wayland::Error

  # :nodoc:
  def self.now_ms : Float64
    LibC.clock_gettime(LibC::CLOCK_MONOTONIC, out ts)
    ts.tv_sec.to_f64 * 1000.0 + ts.tv_nsec.to_f64 / 1.0e6
  end
end
