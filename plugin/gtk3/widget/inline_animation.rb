# frozen_string_literal: true

require 'mui/gtk_animated_image'

# MiraclePainterの本文にある絵文字と、ユーザのアイコンをアニメーションさせる。
# 全体を描画するのは重いので、それら以外を描画した結果を残しておき、コマが変わったときは動く部分だけを描画する。
# 次のコマは描画したときに予約するので、画面に表示されていなければアニメーションも止まる
module Plugin::Gtk3::InlineAnimation
  # 残しておいた描画結果を使う期間（秒）。
  # GTKが自動的に再描画したときなど、内容が変わったことがわからない場合があるので、ときどき描画し直す
  STILL_LAYER_EXPIRE = 1

  # アニメーションする部分。renderは、Cairo::Contextを渡すと現在のコマを描画するProc
  Slot = Data.define(:image, :render)

  # アニメーションの描画にかかる時間を測り、長すぎるならコマの間隔を延ばす。
  # アニメーションするものがたくさん表示されていても、操作に影響しないようにする
  module Throttle
    # アニメーションの描画に使ってよい時間の割合
    MAX_LOAD = 0.25
    PERIOD = 0.5

    @slowdown = 1.0
    @spent = 0.0
    @started = 0.0

    class << self
      # コマの間隔を何倍に延ばすか
      attr_reader :slowdown

      def measure
        started = now
        yield
      ensure
        finished = now
        @spent += finished - started
        update(finished) if finished - @started >= PERIOD
      end

      private

      def update(time)
        load = @spent / (time - @started)
        @slowdown = [@slowdown * load / MAX_LOAD, 1.0].max
        @started = time
        @spent = 0.0
      end

      def now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end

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
      Throttle.measure do
        @still_layer = nil unless still_layer_available?
        @still_layer ||= render_still_layer(context, &render)
        context.set_source(@still_layer, 0, 0)
        context.paint
        @animation_slots.each { |slot| slot.render.call(context) }
      end
    else
      @still_layer = nil
      render.call(context)
    end
    reserve_next_frame
  end

  # 本文の図形を描画する。Pango::Context#set_shape_renderer のブロックから呼ぶこと
  def render_shape_with_animation(context, shape)
    image = animated_image_of(shape.data)
    return Gdk::MarkupGenerator.render_shape(context, shape) { redraw_loaded_image } unless image
    Gdk::MarkupGenerator.move_to_shape(context, shape) => { width:, height: }
    x, y = context.user_to_device(0, 0)
    # 残しておく描画結果には、絵文字を含めない
    render_emoji(context, image, shape.data, width, height) unless @rendering_still_layer
    @animation_slots << Slot.new(image:, render: lambda { |c|
      c.save do
        c.translate(x, y)
        render_emoji(c, image, shape.data, width, height)
      end
    })
  end

  # ユーザのアイコンを描画する。ブロックは、渡されたCairo::Contextにアイコンを描画すること。
  # アイコンの上に重ねるものがあれば、それもブロックで描画する。
  # アイコンの上にボタンが表示されている間は、操作しやすいようにアニメーションを止める
  def render_icon_with_animation(context, &render)
    animating = animated_icon && !current_icon_pos
    render.call(context) unless animating && @rendering_still_layer
    @animation_slots << Slot.new(image: animated_icon, render:) if animating
  end

  # アニメーションするアイコンの、現在のコマ
  # ==== Return
  # [GdkPixbuf::Pixbuf] 現在のコマ
  # [nil] 読み込み中か、アニメーションしないアイコンだった
  def animated_icon_pixbuf(width:, height:)
    return unless animated_icon
    animated_icon.wait(self) { redraw_loaded_image }
    # アニメーションを止めている間は、止めたときのコマを使い続ける
    @icon_frame = nil unless current_icon_pos
    @icon_frame ||= animated_icon.pixbuf(width:, height:)
  end

  def animated_icon
    return unless UserConfig[:miraclepainter_animate_icon] && model.user.respond_to?(:animated_icon)
    # コマが変わるたびに呼ばれるので、Photoを探すのは一度だけにする
    @animated_icon_photo = model.user.animated_icon unless defined?(@animated_icon_photo)
    Gdk::AnimatedImage.of(@animated_icon_photo) if @animated_icon_photo
  end

  def animated_image_of(shape)
    return unless UserConfig[:miraclepainter_animate_custom_emoji] && shape.is_a?(Gdk::EmojiShape) && shape.note.respond_to?(:animated_photo)
    photo = shape.note.animated_photo
    Gdk::AnimatedImage.of(photo) if photo
  end

  def render_emoji(context, image, shape, width, height)
    # 領域の幅は動かない画像から決めるので、先にそれを読み込む
    pixbuf = image.pixbuf(width:, height:) if shape.width_known?
    unless pixbuf
      image.wait(self) { redraw_loaded_image }
      pixbuf = shape.pixbuf { redraw_loaded_image } or return
    end
    Gdk::EmojiShape.draw(context, pixbuf, width, height)
  end

  def redraw_loaded_image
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
    @frame_timer = GLib::Timeout.add((interval * Throttle.slowdown).to_i) do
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
