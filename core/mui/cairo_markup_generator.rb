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
    if note.respond_to?(:annotation)
      data = Gdk::RubyShape.of(note, font)
      rect = data.rectangle(max_width)
    else
      data = Gdk::EmojiShape.of(note, emoji_rect.height / Pango::SCALE, max_width.negative? ? -1 : max_width / Pango::SCALE)
      rect = Pango::Rectangle.new(emoji_rect.x, emoji_rect.y, data.width * Pango::SCALE, emoji_rect.height)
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
  def self.insert_decorations(attr_list, note, start_index, end_index)
    return unless note.respond_to?(:decorations)
    note.decorations.to_a.each do |decoration|
      attr = case decoration
             when 'bold' then Pango::AttrWeight.new(Pango::Weight::BOLD)
             when 'italic' then Pango::AttrStyle.new(Pango::Style::ITALIC)
             when 'underline' then Pango::AttrUnderline.new(Pango::Underline::SINGLE)
             when 'strike' then Pango::AttrStrikethrough.new(true)
             when 'code' then Pango::AttrFamily.new('Monospace')
             when 'quote' then Pango::AttrForegroundAlpha.new(QUOTE_ALPHA)
             end
      next unless attr
      attr.start_index = start_index
      attr.end_index = end_index
      attr_list.insert(attr)
    end
  end

  # 表示する際に本文に適用すべき装飾オブジェクトを作成する
  # ==== Return
  # Pango::AttrList 本文に適用する装飾
  def description_attr_list(attr_list=Pango::AttrList.new, emoji_height: 24, pango_context: nil, max_width: -1)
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
      Gdk::MarkupGenerator.insert_decorations(attr_list, note, start_index, end_index)
      end_index
    }
    attr_list
  end

  def clickable?(model)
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
