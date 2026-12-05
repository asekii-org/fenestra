module Fenestra
  class Connection
    # Shows a window's cursor: its own image, a shape the compositor draws,
    # or an image from the user's cursor theme.
    private class CursorTheme
      @device : Wayland::WpCursorShapeDeviceV1?
      @theme = Pointer(Void).null
      @scale = 0
      @surface : Wayland::WlSurface?

      def initialize(@compositor : Wayland::WlCompositor, @shm : Wayland::WlShm,
                     @shapes : Wayland::WpCursorShapeManagerV1?)
      end

      def attach(pointer : Wayland::WlPointer) : Nil
        @device = @shapes.try &.get_pointer(pointer)
      end

      def detach : Nil
        @device.try &.destroy
        @device = nil
      end

      # Sets the cursor of *pointer*, which entered *window* at *serial*.
      def show(pointer : Wayland::WlPointer, serial : UInt32, window : Surface) : Nil
        if !window.cursor_visible?
          pointer.set_cursor(serial, nil, 0, 0)
        elsif image = window.cursor_image
          buffer, hot_x, hot_y = image
          surface = self.surface
          surface.set_buffer_scale(1)
          surface.attach(buffer.buffer, 0, 0)
          surface.damage_buffer(0, 0, buffer.width, buffer.height)
          surface.commit
          pointer.set_cursor(serial, surface, hot_x, hot_y)
        elsif device = @device
          device.set_shape(serial, window.cursor.value.to_u32 + 1)
        else
          themed(pointer, serial, window)
        end
      end

      private def surface : Wayland::WlSurface
        @surface ||= @compositor.create_surface
      end

      private def themed(pointer : Wayland::WlPointer, serial : UInt32, window : Surface) : Nil
        scale = Math.max(1, window.scale.ceil.to_i)
        if @theme.null? || @scale != scale
          LibWaylandCursor.wl_cursor_theme_destroy(@theme) unless @theme.null?
          size = ENV["XCURSOR_SIZE"]?.try(&.to_i?) || 24
          @theme = LibWaylandCursor.wl_cursor_theme_load(ENV["XCURSOR_THEME"]?.try(&.to_unsafe) || Pointer(UInt8).null, size * scale, @shm.to_unsafe)
          @scale = scale
          return if @theme.null?
        end
        name = window.cursor.to_s.underscore.tr("_", "-")
        cursor = LibWaylandCursor.wl_cursor_theme_get_cursor(@theme, name)
        cursor = LibWaylandCursor.wl_cursor_theme_get_cursor(@theme, "left_ptr") if cursor.null?
        return if cursor.null? || cursor.value.image_count == 0
        image = cursor.value.images[0]
        buffer = Wayland::WlBuffer.new(LibWaylandCursor.wl_cursor_image_get_buffer(image))
        surface = self.surface
        surface.set_buffer_scale(scale)
        surface.attach(buffer, 0, 0)
        surface.damage_buffer(0, 0, image.value.width.to_i, image.value.height.to_i)
        surface.commit
        pointer.set_cursor(serial, surface, image.value.hotspot_x.to_i // scale,
          image.value.hotspot_y.to_i // scale)
      end
    end
  end
end
