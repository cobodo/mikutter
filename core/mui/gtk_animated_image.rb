# frozen_string_literal: true

require 'gtk3'
require 'mui/gtk_apng'
require 'mui/gtk_photo_pixbuf'

# アニメーションする画像。現在の時刻に表示するべきコマを返す。
# 同じ画像を複数の場所に表示しても、同じコマになる
class Gdk::AnimatedImage
  # コマを切り替える間隔の下限（ミリ秒）。これより速い画像は、コマを飛ばして表示する
  MIN_INTERVAL = 50
  # GdkPixbufに一度に渡すバイト数。大きなGIFをまとめて渡すと、読み込みに何十倍も時間がかかる
  CHUNK_SIZE = 65_536

  class << self
    # ==== Args
    # [photo] 画像を示すPhoto Model
    # ==== Return
    # [Gdk::AnimatedImage]
    def of(photo)
      @images ||= TimeLimitedStorage.new(Integer, self)
      @images[photo.uri.to_s.hash] ||= new(photo)
    end
  end

  # 次のコマに切り替わるまでの時間（ミリ秒）。もう切り替わらないならnil
  attr_reader :interval

  def initialize(photo)
    @waiting = {}
    @scaled = {}
    @frames = []
    photo.download.next { |downloaded|
      load(downloaded.blob)
    }.trap { |err|
      # アニメーションしない画像が代わりに表示されるので、読み込めなくても問題ない
      notice err
    }.next do
      waiting, @waiting = @waiting, nil
      waiting.each_value(&:call)
    end
  end

  # 現在の時刻のコマを、指定した大きさに収まるように縮小して返す
  # ==== Return
  # [GdkPixbuf::Pixbuf] 現在のコマ
  # [nil] 読み込み中か、アニメーションしない画像だった
  def pixbuf(width:, height:)
    return unless @iter
    update
    @scaled[[width, height]] ||= scale_frame(width, height)
  end

  # 読み込み中なら、読み込みが終わったときに一度だけブロックを呼ぶ。
  # 同じ _owner_ から何度呼ばれても、ブロックが呼ばれるのは一度だけ
  def wait(owner, &callback)
    @waiting[owner] ||= callback if @waiting
  end

  private

  def load(blob)
    @iter = (Gdk::APNG.parse(blob) || load_animation(blob))&.get_iter(nil) or return
    frame_changed
  end

  # GdkPixbufで読み込む
  # ==== Return
  # [GdkPixbuf::PixbufAnimation]
  # [nil] アニメーションしない画像
  def load_animation(blob)
    loader = GdkPixbuf::PixbufLoader.new
    begin
      0.step(blob.bytesize - 1, CHUNK_SIZE) { |offset| loader.write(blob.byteslice(offset, CHUNK_SIZE)) }
    ensure
      loader.close
    end
    animation = loader.animation
    animation unless animation.static_image?
  end

  def scale_frame(width, height)
    frame = current_frame
    scale = [width.fdiv(frame.width), height.fdiv(frame.height)].min
    frame.scale_simple([(frame.width * scale).round, 1].max, [(frame.height * scale).round, 1].max, :bilinear)
  end

  # GdkPixbufは、一度返したPixbufを使い回す（GIFは全てのコマで、WebPは同じコマで）。
  # Rubyのオブジェクトだけが先にGCされると、次に取得したときに解放済みのオブジェクトが返ってきて
  # クラッシュすることがあるので、GdkPixbufが参照している間（ref_countが2以上の間）は保持しておく
  def current_frame
    @iter.pixbuf.tap do |frame|
      @frames.select! { |kept| kept.ref_count > 1 }
      @frames << frame unless @frames.any? { |kept| kept.equal?(frame) }
    end
  end

  def update
    frame_changed if @iter.advance(nil)
    @interval = @delay && [@delay - ((now - @changed_at) * 1000).ceil, MIN_INTERVAL].max
  end

  def frame_changed
    @scaled.clear
    @changed_at = now
    delay = @iter.delay_time
    @delay = delay.negative? ? nil : delay
  end

  def now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
