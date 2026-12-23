module Fenestra
  abstract class Surface
    private getter capture : Capture { Capture.new(@connection) }

    # The directory screenshots and recordings go to when no path is given.
    def captures : String
      capture.dir
    end

    # :ditto:
    def captures=(dir : String) : String
      capture.dir = dir
    end

    # The key that saves a screenshot; nil turns it off.
    def screenshot_key : Combo?
      capture.screenshot_key
    end

    # :ditto:
    def screenshot_key=(combo : Combo?) : Combo?
      capture.screenshot_key = combo
    end

    # The key that starts and stops a recording; nil turns it off.
    def record_key : Combo?
      capture.record_key
    end

    # :ditto:
    def record_key=(combo : Combo?) : Combo?
      capture.record_key = combo
    end

    # Saves the window's picture as a PNG at *path*: the frame shown last,
    # or for an OpenGL window, the next one swapped. Without *path*, the
    # file goes to `#captures` under a timestamped name.
    def screenshot(path : String) : Nil
      capture.screenshot(path)
    end

    # :ditto:
    def screenshot : Nil
      capture.screenshot(capture.path("png"))
    end

    # Starts recording the frames shown into an animated GIF at *path*,
    # ending a recording in progress first. Without *path*, the file goes
    # to `#captures` under a timestamped name.
    def record(path : String) : Nil
      capture.record(path, pixel_width, pixel_height)
    end

    # :ditto:
    def record : Nil
      record(capture.path("gif"))
    end

    # Ends the recording in progress and writes the GIF out.
    def stop : Nil
      capture.stop
    end

    # Returns whether a recording is in progress.
    def recording? : Bool
      capture.recording?
    end
  end
end
