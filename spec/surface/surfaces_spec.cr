require "../spec_helper"

include Fenestra

# Runs in the nested sway; skipped when sway is missing.
SURFACES_NESTED = SESSION

private def with_parent(&)
  unless SURFACES_NESTED
    pending!("sway is not installed")
    return
  end
  window = Window.new("spec", 400, 300)
  window.screenshot_key = nil
  window.record_key = nil
  window.blit(Bytes.new(400 * 300 * 4, 128_u8), 400, 300)
  settle(window, 100)
  begin
    yield window
  ensure
    window.close
  end
end

private def fill(surface : Surface) : Nil
  surface.blit(Bytes.new(surface.pixel_width * surface.pixel_height * 4, 255_u8), surface.pixel_width, surface.pixel_height)
end

# Clicks (*x*, *y*) once sway has the window on screen: entering it from
# outside its buffer gives a fresh `MouseEnterEvent`.
private def click_on(window : Window, x : Int32, y : Int32) : Nil
  pointer = SURFACES_NESTED.not_nil!.pointer
  pointer.move_to(700, 500)
  pointer.move_to(x, y)
  next_event(window, MouseEnterEvent)
  pointer.click
  next_event(window, MousePressEvent)
end

describe Output do
  it "lists the screens with their mode" do
    next pending!("sway is not installed") unless SURFACES_NESTED
    output = Fenestra.outputs.first
    output.name.should eq "HEADLESS-1"
    {output.width, output.height}.should eq({800, 600})
    output.scale.should eq 1
  end
end

describe Window do
  it "starts without decorations and switches them on" do
    with_parent do |window|
      window.decorated?.should be_true
      # sway honors the mode a window asks for only when it floats, as
      # dialogs do.
      undecorated = Window.new("plain", 200, 100, decorated: false, parent: window)
      begin
        undecorated.decorated?.should be_false
        undecorated.decorated = true
        until next_event(undecorated, StateEvent).decorated?
        end
        undecorated.decorated?.should be_true
      ensure
        undecorated.close
      end
    end
  end

  it "goes fullscreen on an output and back" do
    with_parent do |window|
      window.fullscreen(Fenestra.outputs.first)
      next_event(window, StateEvent).fullscreen?.should be_true
      window.fullscreen?.should be_true
      window.fullscreen = false
      next_event(window, StateEvent).fullscreen?.should be_false
    end
  end

  it "opens a dialog on a parent" do
    with_parent do |window|
      dialog = Window.new("dialog", 200, 100, parent: window, modal: true)
      begin
        dialog.parent.should be window
        dialog.modal?.should be_true
        dialog.width.should be > 0
      ensure
        dialog.close
      end
    end
  end

  it "opens a modal dialog with .dialog" do
    with_parent do |window|
      dialog = Window.dialog(window, "dialog", 200, 100)
      other = Window.dialog(window, "other", 200, 100, modal: false)
      begin
        dialog.parent.should be window
        dialog.title.should eq "dialog"
        dialog.modal?.should be_true
        other.parent.should be window
        other.modal?.should be_false
      ensure
        other.close
        dialog.close
      end
    end
  end
end

describe Popup do
  it "opens on a window at its anchor and closes with it" do
    with_parent do |window|
      popup = Popup.new(window, 100, 50, anchor_rect: {10, 20, 1, 1})
      fill(popup)
      {popup.x, popup.y}.should eq({10, 21})
      {popup.width, popup.height}.should eq({100, 50})
      nested = Popup.new(popup, 40, 40)
      window.close
      popup.closed?.should be_true
      nested.closed?.should be_true
    end
  end

  it "moves and resizes on reposition" do
    with_parent do |window|
      popup = Popup.new(window, 100, 50)
      fill(popup)
      settle(popup)
      popup.reposition({30, 30, 1, 1}, width: 120)
      event = next_event(popup, ResizeEvent)
      event.width.should eq 120
      {popup.x, popup.y}.should eq({30, 31})
    end
  end

  it "sends a FrameEvent only after a drawn frame" do
    with_parent do |window|
      popup = Popup.new(window, 100, 50)
      fill(popup)
      next_event(popup, FrameEvent)
      settle(popup)
      popup.reposition({30, 30, 1, 1}, width: 120)
      events = settle(popup, 300)
      events.any?(ResizeEvent).should be_true
      events.any?(FrameEvent).should be_false
      fill(popup)
      next_event(popup, FrameEvent)
    end
  end

  it "flips to stay on screen" do
    with_parent do |window|
      # The tiled window fills the screen, so its bottom is the screen's.
      until window.height == 600
        next_event(window, ResizeEvent)
      end
      popup = Popup.new(window, 100, 100, anchor_rect: {10, window.height - 10, 1, 1})
      (popup.y + popup.height).should be <= window.height
    end
  end
end

describe "Popup presets" do
  it "opens a menu that a click on the parent dismisses" do
    with_parent do |window|
      click_on(window, 100, 100)
      menu = Popup.menu(window, 100, 50, at: {10, 20, 30, 10})
      fill(menu)
      {menu.x, menu.y}.should eq({10, 30})
      submenu = Popup.menu(menu, 40, 40, at: {0, 10, 100, 10}, anchor: :top_right)
      {submenu.x, submenu.y}.should eq({100, 10})
      submenu.close
      settle(menu)
      menu.should_close?.should be_false
      pointer = SURFACES_NESTED.not_nil!.pointer
      pointer.move_to(300, 250)
      pointer.click
      next_event(menu, CloseEvent)
    end
  end

  it "opens a tooltip that a click on the parent leaves open" do
    with_parent do |window|
      tip = Popup.tooltip(window, 100, 20, at: {10, 20, 30, 10}, offset: {0, 4})
      fill(tip)
      {tip.x, tip.y}.should eq({10, 34})
      settle(tip)
      click_on(window, 300, 250)
      settle(tip, 200)
      tip.should_close?.should be_false
    end
  end
end

describe Subsurface do
  it "sits on its parent and moves" do
    with_parent do |window|
      sub = Subsurface.new(window, 50, 40, x: 5, y: 6)
      fill(sub)
      {sub.width, sub.height, sub.x, sub.y}.should eq({50, 40, 5, 6})
      next_event(sub, ResizeEvent).width.should eq 50
      sub.position(20, 30)
      {sub.x, sub.y}.should eq({20, 30})
      sub.resize(60, 60)
      next_event(sub, ResizeEvent).height.should eq 60
      other = Subsurface.new(window, 10, 10)
      sub.place_above(other)
      expect_raises(ArgumentError) { sub.place_above(sub) }
      window.close
      sub.closed?.should be_true
    end
  end
end

describe LayerSurface do
  it "stretches along anchored edges" do
    next pending!("sway is not installed") unless SURFACES_NESTED
    LayerSurface.supported?.should be_true
    bar = LayerSurface.new(0, 30, anchor: Edges::Top | Edges::Left | Edges::Right, exclusive_zone: 30, namespace: "panel")
    begin
      fill(bar)
      {bar.width, bar.height}.should eq({800, 30})
      menu = Popup.new(bar, 80, 80, anchor_rect: {0, 0, 1, 30})
      fill(menu)
      menu.y.should eq 30
      bar.layer = LayerSurface::Layer::Overlay
      bar.layer.should eq LayerSurface::Layer::Overlay
      settle(bar)
      bar.resize(200, 30)
      bar.anchor = Edges::Top
      next_event(bar, ResizeEvent).width.should eq 200
    ensure
      bar.close
    end
  end

  it "hides and shows again, sized anew" do
    next pending!("sway is not installed") unless SURFACES_NESTED
    bar = LayerSurface.new(0, 30, anchor: Edges::Top | Edges::Left | Edges::Right, namespace: "drop-down")
    begin
      fill(bar)
      settle(bar)
      bar.hidden?.should be_false
      bar.hide
      bar.hidden?.should be_true
      fill(bar) # draws nothing while hidden
      bar.hide
      bar.show
      bar.hidden?.should be_false
      next_event(bar, ResizeEvent).width.should eq 800
      fill(bar)
      settle(bar)
      {bar.width, bar.height}.should eq({800, 30})
    ensure
      bar.close
    end
  end

  it "needs both edges anchored for a zero size" do
    next pending!("sway is not installed") unless SURFACES_NESTED
    expect_raises(ArgumentError) { LayerSurface.new(0, 30, anchor: Edges::Top) }
  end

  it "opens a panel along an edge" do
    next pending!("sway is not installed") unless SURFACES_NESTED
    bar = LayerSurface.panel(:top, 30)
    # sway reserves the space once the bar has a frame.
    fill(bar)
    settle(bar)
    dock = LayerSurface.panel(:left, 40, reserve: false)
    begin
      fill(dock)
      {bar.width, bar.height, bar.exclusive_zone}.should eq({800, 30, 30})
      bar.anchor.should eq Edges[Top, Left, Right]
      # The dock starts below the space the bar reserves.
      {dock.width, dock.height, dock.exclusive_zone}.should eq({40, 570, 0})
      dock.anchor.should eq Edges[Left, Top, Bottom]
    ensure
      dock.close
      bar.close
    end
  end

  it "needs a single edge and a thickness for a panel" do
    expect_raises(ArgumentError) { LayerSurface.panel(Edges[Top, Left], 30) }
    expect_raises(ArgumentError) { LayerSurface.panel(Edges::None, 30) }
    expect_raises(ArgumentError) { LayerSurface.panel(:top, 0) }
  end

  it "covers the whole screen with a wallpaper, under panels too" do
    next pending!("sway is not installed") unless SURFACES_NESTED
    bar = LayerSurface.panel(:top, 30)
    output = Fenestra.outputs.first
    wallpaper = LayerSurface.wallpaper(output)
    begin
      fill(bar)
      fill(wallpaper)
      settle(wallpaper)
      {wallpaper.width, wallpaper.height}.should eq({800, 600})
      wallpaper.layer.should eq LayerSurface::Layer::Background
      wallpaper.output.should be output
    ensure
      wallpaper.close
      bar.close
    end
  end

  it "opens an overlay" do
    next pending!("sway is not installed") unless SURFACES_NESTED
    overlay = LayerSurface.overlay(200, 100, keyboard: :exclusive)
    begin
      fill(overlay)
      {overlay.width, overlay.height}.should eq({200, 100})
      overlay.layer.should eq LayerSurface::Layer::Overlay
      overlay.anchor.should eq Edges::None
      settle(overlay)
      overlay.focused?.should be_true
    ensure
      overlay.close
    end
  end
end

describe SessionLock do
  it "locks with a surface per output and unlocks" do
    next pending!("sway is not installed") unless SURFACES_NESTED
    SessionLock.supported?.should be_true
    lock = SessionLock.new
    lock.locked?.should be_true
    output = Fenestra.outputs.first
    surface = lock.surface(output)
    fill(surface)
    {surface.width, surface.height}.should eq({800, 600})
    expect_raises(Error) { lock.surface(output) }
    lock.unlock
    surface.closed?.should be_true
    lock.finished?.should be_true
  end
end
