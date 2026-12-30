# frozen_string_literal: true

require 'gtk3'
require 'zlib'

# アニメーションするPNG(APNG)。GdkPixbufは最初のコマしか読み込めないので、コマごとに普通のPNGに組み直して読み込む。
# https://www.w3.org/TR/png-3/#apng-frame-based-animation
class Gdk::APNG
  SIGNATURE = "\x89PNG\r\n\x1a\n".b.freeze
  # これ以下の間隔（ミリ秒）が指定されていたら、Webブラウザと同じようにDEFAULT_DELAYで表示する
  MIN_DELAY = 10
  DEFAULT_DELAY = 100

  DISPOSE_BACKGROUND = 1
  DISPOSE_PREVIOUS = 2
  BLEND_SOURCE = 0

  # 1コマ。pngは、このコマの範囲だけの画像
  Frame = Data.define(:png, :x, :y, :width, :height, :delay, :dispose, :blend)

  attr_reader :width, :height, :frames, :plays

  # ==== Args
  # [blob] PNGファイルの内容
  # ==== Return
  # [Gdk::APNG]
  # [nil] APNGではないか、壊れている
  def self.parse(blob)
    blob = blob.b
    return unless blob.start_with?(SIGNATURE)
    apng = new(blob)
    apng if apng.frames.size > 1
  rescue ArgumentError => e
    notice e
    nil
  end

  def initialize(blob)
    @frames = []
    @plays = 0
    header = nil
    shared = +''.b # パレットなど、全てのコマで使う情報
    control = nil
    data = +''.b
    animated = false
    first_image = true
    each_chunk(blob) do |type, body|
      case type
      when 'IHDR'
        header = body
        @width, @height = body.unpack('NN')
      when 'acTL'
        animated = true
        @plays = body.unpack('NN')[1].to_i
      when 'fcTL'
        add_frame(header, shared, control, data)
        control = body
        data = +''.b
      when 'IDAT'
        first_image = false
        # fcTLより前にある画像は、アニメーションに対応していない環境のためのもの
        data << body if control
      when 'fdAT'
        data << body.byteslice(4..).to_s
      when 'IEND'
        break
      else
        shared << chunk(type, body) if first_image
      end
    end
    add_frame(header, shared, control, data)
    @frames.clear unless animated
  end

  # 再生を始める。GdkPixbuf::PixbufAnimationIterと同じメソッドを持つオブジェクトを返す
  def get_iter(_start_time = nil)
    Iter.new(self)
  end

  private

  def each_chunk(blob)
    position = SIGNATURE.bytesize
    while position + 8 <= blob.bytesize
      size, type = blob.byteslice(position, 8).unpack('Na4')
      raise ArgumentError, 'truncated PNG' if position + size + 12 > blob.bytesize
      yield type, blob.byteslice(position + 8, size)
      position += size + 12
    end
  end

  def add_frame(header, shared, control, data)
    return if !control || data.empty?
    raise ArgumentError, 'broken APNG' unless header&.bytesize == 13 && control.bytesize == 26
    _, width, height, x, y, numerator, denominator, dispose, blend = control.unpack('NNNNNnnCC')
    raise ArgumentError, 'frame is out of the image' if width.zero? || height.zero? || x + width > @width || y + height > @height
    delay = numerator * 1000 / (denominator.zero? ? 100 : denominator)
    png = SIGNATURE + chunk('IHDR', [width, height].pack('NN') + header.byteslice(8..)) + shared + chunk('IDAT', data) + chunk('IEND', '')
    @frames << Frame.new(png:, x:, y:, width:, height:, delay: delay > MIN_DELAY ? delay : DEFAULT_DELAY, dispose:, blend:)
  end

  def chunk(type, body)
    content = type.b + body
    [body.bytesize].pack('N') + content + [Zlib.crc32(content)].pack('N')
  end

  # 再生中のAPNG。
  # コマは前のコマに重ねる差分になっているので、順番に描画していく
  class Iter
    def initialize(apng)
      @apng = apng
      @surface = Cairo::ImageSurface.new(Cairo::FORMAT_ARGB32, apng.width, apng.height)
      @index = -1
      @played = 0
      @next_at = now
      show_next_frame
    end

    # 現在の時刻まで進める
    # ==== Return
    # コマが変わったなら真
    def advance(_current_time = nil)
      return false if finished? || now < @next_at
      skip_loops
      show_next_frame while !finished? && now >= @next_at
      true
    end

    def pixbuf
      @pixbuf ||= @surface.to_pixbuf
    end

    # 現在のコマを表示する時間（ミリ秒）。ずっと表示するなら-1
    def delay_time
      finished? ? -1 : @apng.frames[@index].delay
    end

    private

    # 決められた回数だけ再生して、最後のコマを表示している
    def finished?
      @index == @apng.frames.size - 1 && @apng.plays.positive? && @played + 1 >= @apng.plays
    end

    # 長い間表示されていなかったときに、その間のコマを全て描画しなくて済むように、1周以上の遅れをなくす
    def skip_loops
      total = @apng.frames.sum(&:delay) / 1000.0
      loops = ((now - @next_at) / total).floor
      loops = [loops, @apng.plays - @played - 1].min if @apng.plays.positive?
      @played += loops
      @next_at += loops * total
    end

    def show_next_frame
      dispose(@apng.frames[@index]) if @index >= 0
      @index += 1
      if @index == @apng.frames.size
        @index = 0
        @played += 1
        draw { |context| clear(context) }
      end
      render(@apng.frames[@index])
      @next_at += @apng.frames[@index].delay / 1000.0
      @pixbuf = nil
    end

    # 次のコマを描画する前に、 _frame_ の後始末をする
    def dispose(frame)
      if @backup
        draw do |context|
          context.set_operator(Cairo::OPERATOR_SOURCE)
          context.set_source(@backup, 0, 0)
          context.paint
        end
        @backup = nil
      elsif [DISPOSE_BACKGROUND, DISPOSE_PREVIOUS].include?(frame.dispose)
        draw(frame) { |context| clear(context) }
      end
    end

    def render(frame)
      # 最初のコマには前のコマがないので、消すのと同じになる
      @backup = copy_surface if frame.dispose == DISPOSE_PREVIOUS && @index.positive?
      loader = GdkPixbuf::PixbufLoader.new
      begin
        loader.write(frame.png)
      ensure
        loader.close
      end
      draw(frame) do |context|
        context.set_operator(Cairo::OPERATOR_SOURCE) if frame.blend == BLEND_SOURCE
        context.set_source_pixbuf(loader.pixbuf, frame.x, frame.y)
        context.paint
      end
    end

    def copy_surface
      Cairo::ImageSurface.new(Cairo::FORMAT_ARGB32, @apng.width, @apng.height).tap do |copy|
        context = Cairo::Context.new(copy)
        context.set_source(@surface, 0, 0)
        context.paint
      end
    end

    # _frame_ を渡すと、その範囲だけに描画する
    def draw(frame = nil)
      context = Cairo::Context.new(@surface)
      if frame
        context.rectangle(frame.x, frame.y, frame.width, frame.height)
        context.clip
      end
      yield context
      @surface.flush
    end

    def clear(context)
      context.set_operator(Cairo::OPERATOR_CLEAR)
      context.paint
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
