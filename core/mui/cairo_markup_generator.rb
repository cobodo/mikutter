# -*- coding: utf-8 -*-
# frozen_string_literal: true

require 'gtk3'
require 'lib/diva_hacks'
require 'mui/cairo_emoji_shape'
require 'mui/cairo_ruby_shape'

module Pango
  ESCAPE_RULE = {'&' => '&amp;' ,'>' => '&gt;', '<' => '&lt;'}.freeze
  class << self

    # テキストをPango.parse_markupで安全にパースできるようにエスケープする。
    def escape(text)
      text.gsub(/[<>&]/){|m| ESCAPE_RULE[m] }
    end

    alias old_parse_markup parse_markup

    # パースエラーが発生した場合、その文字列をerrorで印字する。
    def parse_markup(str)
      old_parse_markup(str)
    rescue GLib::Error => e
      error str
      raise e
    end
  end
end

=begin rdoc
  本文の、描画するためのテキストを生成するモジュール。
=end

module Gdk::MarkupGenerator
  QUOTE_ALPHA = 0xffff * 6 / 10
  SCALE_RANGE = (0.3..6.0) # 文字の大きさの倍率として使える範囲
  MIN_CONTRAST = 3.0 # 文字色と背景色のコントラスト比がこれより小さければ、背景色を調整する
  READABLE_BACKGROUNDS = ['#ffffff', '#222222'].freeze # 調整するときに使う背景色
  PLACEHOLDER = '.' # 図形として描画するNoteの代わりに、Pango::Layoutへ渡す文字

  # _note_ を、文字列ではなく図形（絵文字やルビ）として描画するなら真を返す。
  # この場合、Pango::Layout上ではPLACEHOLDERの1文字に置き換えられる
  def self.shape?(note)
    note.respond_to?(:inline_photo) && UserConfig[:miraclepainter_expand_custom_emoji] || note.respond_to?(:annotation)
  end

  # _note_ のために、Pango::Layoutへ渡す文字列
  def self.text_of(note)
    shape?(note) ? PLACEHOLDER : note.description
  end

  # Pango::Layoutの中で、 _score_ の _index_ 文字目にあたるNoteを返す
  def self.note_at(score, index)
    score.find do |note|
      index -= text_of(note).size
      index < 0
    end
  end

  # 図形として描画するNoteのための領域を、 _attr_list_ に加える
  # ==== Args
  # [attr_list] Pango::AttrList
  # [note] Scoreの要素
  # [index] PLACEHOLDERの位置（バイト）
  # [emoji_rect] 正方形の絵文字の領域(Pango::Rectangle)。幅は画像の縦横比に合わせて変える
  # [font] ルビの親文字のフォント(Pango::FontDescription)
  # [max_width] ルビや絵文字の最大の幅（Pango単位）。制限しないなら負の数
  def self.insert_shape(attr_list, note, index, emoji_rect:, font:, max_width:)
    scale = scale_of(note)
    if note.respond_to?(:annotation)
      data = Gdk::RubyShape.of(note, font)
      rect = data.rectangle(max_width)
    else
      height = (emoji_rect.height * scale).round
      data = Gdk::EmojiShape.of(note, height / Pango::SCALE, max_width.negative? ? -1 : max_width / Pango::SCALE)
      rect = Pango::Rectangle.new(emoji_rect.x, (emoji_rect.y * scale).round, data.width * Pango::SCALE, height)
    end
    shape = Pango::AttrShape.new(rect, rect, data)
    shape.start_index = index
    shape.end_index = index + PLACEHOLDER.bytesize
    attr_list.insert(shape)
  end

  # insert_shape で確保した領域に、図形を描画する。Pango::Context#set_shape_renderer のブロックから呼ぶこと。
  # ブロックは、画像の読み込みが終わって再描画が必要になったときに呼ばれる
  def self.render_shape(context, shape, &redraw)
    return unless shape.data
    move_to_shape(context, shape) => { width:, height: }
    if shape.data.is_a?(Gdk::RubyShape)
      shape.data.render(context, width)
    elsif (pixbuf = shape.data.pixbuf(&redraw))
      Gdk::EmojiShape.draw(context, pixbuf, width, height)
    end
  end

  # insert_shape で確保した領域の左上に、 _context_ の原点を移動する
  # ==== Return
  # [Hash] 領域の寸法。キーは :width, :height (px)
  def self.move_to_shape(context, shape)
    rect = shape.logical_rect
    x, baseline = context.current_point
    context.translate(x.round, (baseline + rect.y.fdiv(Pango::SCALE)).round)
    { width: rect.width / Pango::SCALE, height: rect.height / Pango::SCALE }
  end

  # _note_ のdecorationsに対応する装飾オブジェクトを、 _attr_list_ に加える
  # ==== Args
  # [attr_list] Pango::AttrList
  # [note] Scoreの要素
  # [start_index] 装飾を開始する位置（バイト）
  # [end_index] 装飾を終了する位置（バイト）
  # [font] 周りの文字のフォント(Pango::FontDescription)。書体を変えたときに、足りない文字を補う
  # [background] 背景色。赤、緑、青（0.0..1.0）の配列。指定すると、見えにくい文字色のときに背景色を調整する
  def self.insert_decorations(attr_list, note, start_index, end_index, font: nil, background: nil)
    return unless note.respond_to?(:decorations)
    [*note.decorations, *readable_background(note, background)].each do |decoration|
      name, value = decoration.split(':', 2)
      attr = case name
             when 'bold' then Pango::AttrWeight.new(Pango::Weight::BOLD)
             when 'italic' then Pango::AttrStyle.new(Pango::Style::ITALIC)
             when 'underline' then Pango::AttrUnderline.new(Pango::Underline::SINGLE)
             when 'strike' then Pango::AttrStrikethrough.new(true)
             when 'code' then Pango::AttrFamily.new(font_family('monospace', font))
             when 'quote' then Pango::AttrForegroundAlpha.new(QUOTE_ALPHA)
             when 'alpha' then Pango::AttrForegroundAlpha.new((value.to_f.clamp(0.1, 1.0) * 0xffff).round)
             when 'color' then rgb(value)&.then { |color| Pango::AttrForeground.new(*color) }
             when 'background' then rgb(value)&.then { |color| Pango::AttrBackground.new(*color) }
             when 'scale' then Pango::AttrScale.new(scale_of(note))
             when 'font' then Pango::AttrFamily.new(font_family(value, font))
             end
      next unless attr
      attr.start_index = start_index
      attr.end_index = end_index
      attr_list.insert(attr)
    end
  end

  # _note_ の文字の大きさを、周りの文字に対する倍率で返す
  # ==== Return
  # [Float]
  def self.scale_of(note)
    return 1.0 unless note.respond_to?(:decorations)
    value = note.decorations.to_a.find { |decoration| decoration.start_with?('scale:') }&.delete_prefix('scale:').to_f
    value.positive? ? value.clamp(SCALE_RANGE) : 1.0
  end

  # 「#rrggbb」を、Pangoの色に変換する
  # ==== Return
  # [Array<Integer>] 赤、緑、青（0..65535）
  # [nil] 正しい形式ではない
  def self.rgb(color)
    color.delete_prefix('#').scan(/../).map { |c| c.hex * 0x101 } if color&.match?(/\A#\h{6}\z/)
  end

  # _note_ の文字色が _background_ の上では見えにくいとき、代わりに使う背景色の装飾を返す。
  # 背景色も指定されていれば、それを優先する
  # ==== Args
  # [note] Scoreの要素
  # [background] 背景色。赤、緑、青（0.0..1.0）の配列
  # ==== Return
  # [String] 「background:#rrggbb」
  # [nil] 調整する必要がない
  def self.readable_background(note, background)
    return unless background && note.respond_to?(:decorations)
    decorations = note.decorations.to_a
    return if decorations.any? { |decoration| decoration.start_with?('background:') }
    color = rgb(decorations.find { |decoration| decoration.start_with?('color:') }&.delete_prefix('color:'))&.map { |c| c.fdiv(0xffff) }
    return if !color || contrast(color, background) >= MIN_CONTRAST
    "background:#{READABLE_BACKGROUNDS.max_by { |candidate| contrast(color, rgb(candidate).map { |c| c.fdiv(0xffff) }) }}"
  end

  # 2つの色のコントラスト比（1.0..21.0）を、WCAGの計算方法で求める
  def self.contrast(*colors)
    dark, light = colors.map { |color|
      color.map { |c| c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055)**2.4 }.zip([0.2126, 0.7152, 0.0722]).sum { |c, weight| c * weight }
    }.sort
    (light + 0.05) / (dark + 0.05)
  end

  # 書体に対応するフォントの名前を返す。
  # フォントは、font_family_of_genericフィルタで変更できる
  # ==== Args
  # [generic] 書体。sans-serif, serif, monospace, cursive, fantasy, emoji, mathのいずれか
  # [font] 周りの文字のフォント(Pango::FontDescription)。含まれない文字を補うために使う
  # ==== Return
  # [String] カンマで区切られたフォントの名前
  def self.font_family(generic, font = nil)
    families = Plugin.filtering(:font_family_of_generic, generic, [generic.capitalize]).last
    base = font&.family&.split(',') || Plugin.filtering(:fallback_font_families, []).first
    (families | base).join(',')
  end

  # 表示する際に本文に適用すべき装飾オブジェクトを作成する
  # ==== Args
  # [background] 背景色。insert_decorationsを参照
  # ==== Return
  # Pango::AttrList 本文に適用する装飾
  def description_attr_list(attr_list=Pango::AttrList.new, emoji_height: 24, pango_context: nil, max_width: -1, background: nil)
    descent = 0
    if pango_context
      metrics = pango_context.get_metrics(pango_context.font_description, pango_context.language)
      descent = metrics.descent
    end
    height = emoji_height * Pango::SCALE
    y = -height + descent
    score.inject(0){|start_index, note|
      end_index = start_index + Gdk::MarkupGenerator.text_of(note).bytesize
      if Gdk::MarkupGenerator.shape?(note)
        Gdk::MarkupGenerator.insert_shape(
          attr_list, note, start_index,
          emoji_rect: Pango::Rectangle.new(0, y, height, height), font: pango_context&.font_description, max_width:
        )
      elsif clickable?(note)
        underline = Pango::AttrUnderline.new(Pango::Underline::SINGLE)
        underline.start_index = start_index
        underline.end_index = end_index
        attr_list.insert(underline)
      end
      Gdk::MarkupGenerator.insert_decorations(attr_list, note, start_index, end_index, font: pango_context&.font_description, background:)
      end_index
    }
    attr_list
  end

  # 描画するたびに呼ばれるが、多くのプラグインに問い合わせるので、結果を覚えておく
  def clickable?(model)
    @clickable ||= {}.compare_by_identity
    @clickable.fetch(model) { @clickable[model] = find_clickable(model) }
  end

  private def find_clickable(model)
    has_model_intent = Plugin.collect(:intent_select_by_model_slug, model.class.slug, Pluggaloid::COLLECT).first
    return true if has_model_intent
    Plugin.collect(:model_of_uri, model.uri).any? do |model_slug|
      Plugin.collect(:intent_select_by_model_slug, model_slug, Pluggaloid::COLLECT).first
    end
  end

  # Entityを適用したあとのプレーンテキストを返す。
  # Pangoの都合上、絵文字は1文字で表現する
  def plain_description
    _plain_description[UserConfig[:miraclepainter_expand_custom_emoji]]
  end

  private def _plain_description
    @_plain_description ||= Hash.new do |h, expand_emoji|
      h[expand_emoji] = score.map(&Gdk::MarkupGenerator.method(:text_of)).to_a.join
    end
  end

end
