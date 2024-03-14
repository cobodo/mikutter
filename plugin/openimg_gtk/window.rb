# -*- coding: utf-8 -*-

module Plugin::OpenimgGtk
  class Window < Gtk::Window
    attr_reader :photo

    def initialize(photo, next_opener)
      super()
      @photo = photo
      @image_surface = loading_surface
      @next_opener = next_opener
      window_settings
      ssc :key_release_event do |_, ev|
        destroy if ::Gtk.keyname([ev.keyval, ev.state]) == 'Escape'
      end
      ssc(:destroy, &:destroy)
    end

    def start_loading
      Thread.new {
        Plugin.filtering(:openimg_pixbuf_from_display_url, photo, nil, nil)
      }.next { |_, pixbufloader, complete_promise|
        if pixbufloader.is_a? GdkPixbuf::PixbufLoader
          rect = nil
          pixbufloader.ssc(:area_updated, self) do |_, x, y, width, height|
            atomic do
              if rect
                rect[:left] = [rect[:left], x].min
                rect[:top] = [rect[:top], y].min
                rect[:right] = [rect[:right], x + width].max
                rect[:bottom] = [rect[:bottom], y + height].max
              else
                rect = { left: x, top: y, right: x + width, bottom: y + height }
                Delayer.new do
                  atomic do
                    progress(pixbufloader.pixbuf,
                             x: rect[:left],
                             y: rect[:top],
                             width: rect[:right] - rect[:left],
                             height: rect[:bottom] - rect[:top])
                    rect = nil
                  end
                end
              end
            end
            true
          end

          complete_promise.next {
            progress(pixbufloader.pixbuf, paint: true)
          }.trap { |exception|
            error exception
            @image_surface = error_surface
            redraw(repaint: true)
          }.next do
            pixbufloader.close
          end
        else
          warn "cant open: #{photo}"
          @image_surface = error_surface
          redraw(repaint: true) end
      }.trap  do |exception|
        error exception
        @image_surface = error_surface
        redraw(repaint: true)
      end
      self
    end

    private

    def window_settings
      set_title(photo.perma_link.to_s)
      set_role('mikutter_image_preview'.freeze)
      set_type_hint(:dialog)
      set_default_size(*default_size)
      add(Gtk::Box.new(:vertical).pack_start(w_toolbar)
                                 .pack_start(w_wrap, fill: true, expand: true))
    end

    def redraw(repaint: true)
      return if w_wrap.destroyed?
      gdk_window = w_wrap.window
      return unless gdk_window
      ew, eh = gdk_window.geometry[2, 2]
      return if (ew == 0) || (eh == 0)
      context = gdk_window.create_cairo_context
      context.save do
        if repaint
          context.set_source_color(Cairo::Color::BLACK)
          context.paint end
        if (ew * @image_surface.height) > (eh * @image_surface.width)
          rate = eh.to_f / @image_surface.height
          context.translate((ew - @image_surface.width * rate) / 2, 0)
        else
          rate = ew.to_f / @image_surface.width
          context.translate(0, (eh - @image_surface.height * rate) / 2) end
        context.scale(rate, rate)
        context.set_source(Cairo::SurfacePattern.new(@image_surface))
        context.paint
      end
    rescue StandardError => _exception
      error _exception
    end

    def progress(pixbuf, x: 0, y: 0, width: 0, height: 0, paint: false)
      return unless pixbuf
      context = nil
      size_changed = false
      unless (@image_surface.width == pixbuf.width) && (@image_surface.height == pixbuf.height)
        size_changed = true
        @image_surface = Cairo::ImageSurface.new(pixbuf.width, pixbuf.height)
        context = Cairo::Context.new(@image_surface)
        context.save do
          context.set_source_color(Cairo::Color::BLACK)
          context.paint
        end end
      context ||= Cairo::Context.new(@image_surface)
      context.save do
        if paint
          context.set_source_color(Cairo::Color::BLACK)
          context.paint
          context.set_source_pixbuf(pixbuf)
          context.paint
        else
          context.set_source_pixbuf(pixbuf)
          context.rectangle(x, y, width, height)
          context.fill end
      end
      redraw(repaint: paint || size_changed)
    end

    #
    # === Widgetたち
    #

    def w_wrap
      @w_wrap ||= ::Gtk::DrawingArea.new.tap do |w|
        w.ssc(:size_allocate, &gen_wrap_size_allocate)
        w.ssc(:draw, &gen_wrap_expose_event)
      end
    end

    def w_toolbar
      @w_toolbar ||= ::Gtk::Toolbar.new.tap { |w| w.insert(w_browser, 0) }
    end

    def w_browser
      @w_browser ||= ::Gtk::ToolButton.new(
        icon_widget: Gtk::Image.new(pixbuf: Skin[:forward].pixbuf(width: 24, height: 24))
      ).tap do |w|
        w.ssc(:clicked, &gen_browser_clicked)
      end
    end

    #
    # === イベントハンドラ
    #

    def gen_browser_clicked
      proc do
        @next_opener.forward
        false
      end
    end

    def gen_wrap_expose_event
      proc do |_widget|
        redraw(repaint: true)
        true
      end
    end

    def gen_wrap_size_allocate
      last_size = nil
      proc do |widget|
        if widget.window && last_size != widget.window.geometry[2, 2]
          last_size = widget.window.geometry[2, 2]
          redraw(repaint: true)
        end
        false
      end
    end

    #
    # === その他
    #

    def default_size
      case UserConfig[:openimg_window_size_reference]
      when :full
        width = screen.width
        height = screen.height
      when :mainwindow
        mainwindow = Plugin[:gtk3].widgetof(Plugin::GUI::Window.instance(:default))
        geometry = screen.get_monitor_geometry(screen.get_monitor(mainwindow.window))
        width = geometry.width
        height = geometry.height
      when :manual
        monitor = UserConfig[:openimg_window_size_reference_manual_num]
        max_monitor = screen.n_monitors
        if monitor > max_monitor
          monitor = 0
        end

        geometry = screen.get_monitor_geometry(monitor)
        width = geometry.width
        height = geometry.height
      end

      @size || [width * (UserConfig[:openimg_window_size_width_percent] / 100.0),
                height * (UserConfig[:openimg_window_size_height_percent] / 100.0)]
    end

    def loading_surface
      Cairo::ImageSurface.from_png(Skin.get_path('loading.png'))
    end

    def error_surface
      Cairo::ImageSurface.from_png(Skin.get_path('notfound.png'))
    end
  end
end
