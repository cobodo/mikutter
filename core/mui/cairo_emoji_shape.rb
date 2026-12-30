# frozen_string_literal: true

require 'gtk3'
require 'mui/gtk_photo_pixbuf'

# 本文の中に描画するカスタム絵文字。
# 高さを行に合わせ、幅は画像の縦横比を保つように決める
class Gdk::EmojiShape
  # 高さに対する幅の上限。これより横長の画像は、収まるように縮小する
  MAX_RATIO = 10
  # 読み込めなかった画像を、もう一度読み込むまでの時間（秒）
  RETRY_INTERVAL = 300

  class << self
    # _note_ を描画するインスタンスを返す。
    # Pango::AttrShapeからの参照だけではGCされてしまうので、 _note_ に保持させておく
    # ==== Args
    # [note] inline_photoメソッドを持つModel
    # [height] 高さ（px）
    # [max_width] 行の幅（px）。制限しないなら負の数
    def of(note, height, max_width)
      shapes = note.instance_variable_get(:@emoji_shapes) || note.instance_variable_set(:@emoji_shapes, {})
      box_width = box_width(height, max_width)
      shapes[[height, box_width]] ||= new(note, height, box_width)
    end

    # 画像を読み込むときの枠の幅を返す。この幅を指定して読み込むと、高さに合わせて縮小された画像になる
    # ==== Args
    # [height] 高さ（px）
    # [max_width] 行の幅（px）。制限しないなら負の数
    def box_width(height, max_width = -1)
      width = height * MAX_RATIO
      max_width.negative? ? width : [width, max_width].min.clamp(1, nil)
    end

    # 画像を読み込む前から領域を確保できるように、一度読み込んだ画像の幅を覚えておく
    def widths
      @widths ||= {}
    end

    # 読み込めなかった画像 => 失敗した時刻。
    # 失敗したときにも再描画するので、記録しておかないと読み込みを繰り返してしまう
    def failures
      @failures ||= {}
    end
  end

  attr_reader :note, :height

  # ==== Args
  # [note] inline_photoメソッドを持つModel
  # [height] 高さ（px）
  # [box_width] 画像を読み込むときの枠の幅（px）
  def initialize(note, height, box_width)
    @note = note
    @photo = note.inline_photo
    @height = height
    @box_width = box_width
  end

  # 描画するのに必要な幅（px）。まだ画像を読み込んでいなければ、正方形とみなす
  def width
    loaded_pixbuf unless width_known?
    self.class.widths[key] || [height, @box_width].min
  end

  # 画像を読み込んで、幅がわかっているなら真
  def width_known?
    self.class.widths.key?(key)
  end

  # 画像を返す。まだ読み込んでいなければ、代わりの画像を返し、読み込みが終わったときにブロックを呼ぶ
  # ==== Return
  # [GdkPixbuf::Pixbuf]
  # [nil] 画像がない
  def pixbuf(&loaded)
    return unless @photo
    loaded_pixbuf || begin
      square = [height, @box_width].min
      notfound = Skin[:notfound].pixbuf(width: square, height: square)
      return notfound if failed_recently?
      @photo.load_pixbuf(width: @box_width, height:, ifnone: notfound) do |result|
        self.class.failures[key] = Process.clock_gettime(Process::CLOCK_MONOTONIC) if result.equal?(notfound)
        loaded&.call
      end
      Skin[:loading].pixbuf(width: square, height: square)
    end
  end

  # _pixbuf_ を、確保した領域の中央に描画する。領域の左上が _context_ の原点になっていること
  def self.draw(context, pixbuf, width, height)
    context.save do
      context.rectangle(0, 0, width, height)
      context.clip
      context.set_source_pixbuf(pixbuf, (width - pixbuf.width).fdiv(2).floor.clamp(0, nil), (height - pixbuf.height).fdiv(2).floor.clamp(0, nil))
      context.paint
    end
  end

  private

  def loaded_pixbuf
    pixbuf = @photo&.pixbuf(width: @box_width, height:) or return
    self.class.widths[key] = pixbuf.width
    pixbuf
  rescue GLib::Error => e
    # ローカルの画像が壊れている
    notice e
    nil
  end

  def failed_recently?
    failed_at = self.class.failures[key]
    failed_at && Process.clock_gettime(Process::CLOCK_MONOTONIC) - failed_at < RETRY_INTERVAL
  end

  def key
    @key ||= [@photo&.uri.to_s, @box_width, height].freeze
  end
end
