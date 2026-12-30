# frozen_string_literal: true

require_relative '../helper'
require 'mui/gtk_apng'

Gtk.init

class TC_APNG < Test::Unit::TestCase
  RED = [255, 0, 0, 255].freeze
  BLUE = [0, 0, 255, 255].freeze
  GREEN = [0, 255, 0, 255].freeze
  NONE = [0, 0, 0, 0].freeze

  def chunk(type, body)
    [body.bytesize].pack('N') + type.b + body + [Zlib.crc32(type.b + body)].pack('N')
  end

  def image(width, height, color)
    Zlib.deflate(("\0".b + (color.pack('C4') * width)) * height)
  end

  # frames :: [色, x, y, 幅, 高さ, dispose, blend, 間隔の分子, 間隔の分母]
  def apng(frames, plays: 0, size: [4, 1], default_image: nil)
    sequence = -1
    body = frames.each_with_index.map { |(color, x, y, w, h, dispose, blend, num, den), i|
      control = chunk('fcTL', [sequence += 1, w, h, x, y, num || 100, den || 1000, dispose || 0, blend || 0].pack('NNNNNnnCC'))
      data = image(w, h, color)
      control + (i.zero? && !default_image ? chunk('IDAT', data) : chunk('fdAT', [sequence += 1].pack('N') + data))
    }.join
    "\x89PNG\r\n\x1a\n".b + chunk('IHDR', [*size, 8, 6, 0, 0, 0].pack('NNC5')) + chunk('acTL', [frames.size, plays].pack('NN')) +
      (default_image ? chunk('IDAT', image(*size, default_image)) : '') + body + chunk('IEND', '')
  end

  def play(blob)
    @now = 0.0
    test = self
    Gdk::APNG::Iter.any_instance.stubs(:now).returns(0.0)
    Gdk::APNG.parse(blob).get_iter(nil).tap { |iter| iter.define_singleton_method(:now) { test.instance_variable_get(:@now) } }
  end

  def pixels(iter)
    iter.pixbuf.pixels.each_slice(4).to_a
  end

  # 時刻を進めて、表示されている内容を返す
  def at(iter, time)
    @now = time
    iter.advance
    pixels(iter)
  end

  must '差分のコマを、前のコマに重ねる' do
    iter = play(apng([[RED, 0, 0, 4, 1], [BLUE, 1, 0, 2, 1]]))
    assert_equal [RED] * 4, pixels(iter)
    assert_equal [RED] * 4, at(iter, 0.09)
    assert_equal [RED, BLUE, BLUE, RED], at(iter, 0.11)
    assert_equal [RED] * 4, at(iter, 0.21)
  end

  must '次のコマの前に、範囲を消すか元に戻す' do
    iter = play(apng([[RED, 0, 0, 4, 1], [BLUE, 0, 0, 2, 1, 1], [GREEN, 3, 0, 1, 1, 2], [BLUE, 2, 0, 1, 1]]))
    assert_equal [BLUE, BLUE, RED, RED], at(iter, 0.11)
    assert_equal [NONE, NONE, RED, GREEN], at(iter, 0.21)
    assert_equal [NONE, NONE, BLUE, RED], at(iter, 0.31)
  end

  must '最初のコマを元に戻すときは、消す' do
    assert_equal [NONE, BLUE, NONE, NONE], at(play(apng([[RED, 0, 0, 4, 1, 2], [BLUE, 1, 0, 1, 1]])), 0.11)
  end

  must '透明な部分は、指定に従って重ねるか置き換える' do
    assert_equal [NONE, NONE, RED, RED], at(play(apng([[RED, 0, 0, 4, 1], [NONE, 0, 0, 2, 1, 0, 0]])), 0.11)
    assert_equal [RED] * 4, at(play(apng([[RED, 0, 0, 4, 1], [NONE, 0, 0, 2, 1, 0, 1]])), 0.11)
  end

  must '決められた回数だけ再生して、最後のコマで止まる' do
    iter = play(apng([[RED, 0, 0, 4, 1], [BLUE, 0, 0, 4, 1]], plays: 2))
    assert_equal [BLUE] * 4, at(iter, 0.11)
    assert_equal 100, iter.delay_time
    assert_equal [RED] * 4, at(iter, 0.21)
    assert_equal [BLUE] * 4, at(iter, 0.31)
    assert_equal(-1, iter.delay_time)
    assert_equal [BLUE] * 4, at(iter, 100)
    assert_equal [BLUE] * 4, at(play(apng([[RED, 0, 0, 4, 1], [BLUE, 0, 0, 4, 1]], plays: 3)), 100)
  end

  must '長い間表示されていなくても、現在の時刻のコマを表示する' do
    iter = play(apng([[RED, 0, 0, 4, 1], [BLUE, 0, 0, 4, 1], [GREEN, 0, 0, 4, 1]]))
    assert_equal [BLUE] * 4, at(iter, 3000.15)
    assert_equal [GREEN] * 4, at(iter, 3000.25)
    assert_equal [RED] * 4, at(iter, 3000.35)
  end

  must '間隔の指定を解釈する' do
    delays = ->(*delay) { Gdk::APNG.parse(apng([[RED, 0, 0, 4, 1, 0, 0, *delay]] * 2)).frames.first.delay }
    assert_equal 500, delays.(1, 2)
    assert_equal 50, delays.(5, 0)
    assert_equal 100, delays.(0, 100)
  end

  must 'アニメーションに対応していない環境のための画像は表示しない' do
    assert_equal [RED] * 4, pixels(play(apng([[RED, 0, 0, 4, 1], [BLUE, 0, 0, 4, 1]], default_image: GREEN)))
  end

  must 'APNGではないか壊れていれば、nilを返す' do
    good = apng([[RED, 0, 0, 4, 1], [BLUE, 0, 0, 4, 1]])
    assert_nil Gdk::APNG.parse('GIF89a')
    assert_nil Gdk::APNG.parse(apng([[RED, 0, 0, 4, 1]]))
    assert_nil Gdk::APNG.parse(good.byteslice(0, 60))
    assert_nil Gdk::APNG.parse(good.sub('acTL', 'teSt'))
    assert_nil Gdk::APNG.parse(apng([[RED, 0, 0, 4, 1], [BLUE, 3, 0, 4, 1]]))
  end
end
