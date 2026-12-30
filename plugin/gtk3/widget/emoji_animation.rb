# frozen_string_literal: true

require 'mui/gtk_animated_image'

# MiraclePainterの本文にある絵文字をアニメーションさせる。
# 全体を描画するのは重いので、絵文字以外を描画した結果を残しておき、コマが変わったときは絵文字だけを描画する。
# 次のコマは描画したときに予約するので、画面に表示されていなければアニメーションも止まる
module Plugin::Gtk3::EmojiAnimation
  # 残しておいた描画結果を使う期間（秒）。
  # GTKが自動的に再描画したときなど、内容が変わったことがわからない場合があるので、ときどき描画し直す
  STILL_LAYER_EXPIRE = 1

  Slot = Data.define(:image, :shape, :x, :y, :width, :height)

  # コマを切り替える以外の理由で再描画するので、残しておいた描画結果は使わない
  def queue_draw
    @still_layer = nil
    super
  end

  private

  # 全体を描画する。ブロックは、渡されたCairo::Contextに全体を描画すること
  def render_with_animation(context, &render)
    next_frame, @next_frame = @next_frame, false
    @animation_slots = [] unless next_frame && still_layer_available?
    if next_frame
      @still_layer = nil unless still_layer_available?
      @still_layer ||= render_still_layer(context, &render)
      context.set_source(@still_layer, 0, 0)
      context.paint
      @animation_slots.each { |slot| render_slot(context, slot) }
    else
      @still_layer = nil
      render.call(context)
    end
    reserve_next_frame
  end

  # 本文の図形を描画する。Pango::Context#set_shape_renderer のブロックから呼ぶこと
  def render_shape_with_animation(context, shape)
    image = animated_image_of(shape.data)
    return Gdk::MarkupGenerator.render_shape(context, shape) { redraw_loaded_emoji } unless image
    Gdk::MarkupGenerator.move_to_shape(context, shape) => { width:, height: }
    x, y = context.user_to_device(0, 0)
    slot = Slot.new(image:, shape: shape.data, x:, y:, width:, height:)
    @animation_slots << slot
    # 残しておく描画結果には、絵文字を含めない
    render_slot(context, slot.with(x: 0, y: 0)) unless @rendering_still_layer
  end

  def animated_image_of(shape)
    return unless UserConfig[:miraclepainter_animate_custom_emoji] && shape.is_a?(Gdk::EmojiShape) && shape.note.respond_to?(:animated_photo)
    photo = shape.note.animated_photo
    Gdk::AnimatedImage.of(photo) if photo
  end

  def render_slot(context, slot)
    slot => { image:, shape:, width:, height: }
    # 領域の幅は動かない画像から決めるので、先にそれを読み込む
    pixbuf = image.pixbuf(width:, height:) if shape.width_known?
    unless pixbuf
      image.wait(self) { redraw_loaded_emoji }
      pixbuf = shape.pixbuf { redraw_loaded_emoji } or return
    end
    context.save do
      context.translate(slot.x, slot.y)
      Gdk::EmojiShape.draw(context, pixbuf, width, height)
    end
  end

  def redraw_loaded_emoji
    queue_draw unless destroyed?
  end

  def render_still_layer(context, &render)
    @animation_slots = []
    @rendering_still_layer = true
    @still_layer_key = still_layer_key
    @still_layer_created = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    context.target.create_similar(Cairo::CONTENT_COLOR_ALPHA, allocation.width, allocation.height).tap do |surface|
      render.call(Cairo::Context.new(surface))
    end
  ensure
    @rendering_still_layer = false
  end

  def still_layer_available?
    @still_layer && @still_layer_key == still_layer_key &&
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - @still_layer_created < STILL_LAYER_EXPIRE
  end

  def still_layer_key
    [allocation.width, allocation.height, state_flags.to_i]
  end

  def reserve_next_frame
    return if @frame_timer
    interval = @animation_slots.filter_map { |slot| slot.image.interval }.min or return
    @frame_timer = GLib::Timeout.add(interval) do
      @frame_timer = nil
      unless destroyed?
        @next_frame = true
        # このモジュールのqueue_drawは、残しておいた描画結果を消してしまう
        method(:queue_draw).super_method.call
        release_still_layer
      end
      false
    end
  end

  # 画面に表示されなくなったら、残しておいた描画結果を解放する
  def release_still_layer
    @release_timer ||= GLib::Timeout.add(STILL_LAYER_EXPIRE * 1000) do
      @release_timer = nil
      @still_layer = nil if @next_frame
      false
    end
  end
end
