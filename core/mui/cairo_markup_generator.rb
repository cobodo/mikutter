# -*- coding: utf-8 -*-
# frozen_string_literal: true

require 'gtk3'
require 'lib/diva_hacks'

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
  def description_attr_list(attr_list=Pango::AttrList.new, emoji_height: 24, pango_context: nil)
    descent = 0
    if pango_context
      metrics = pango_context.get_metrics(pango_context.font_description, pango_context.language)
      descent = metrics.descent
    end
    height = emoji_height * Pango::SCALE
    y = -height + descent
    score.inject(0){|start_index, note|
      end_index = start_index + note.description.bytesize
      if UserConfig[:miraclepainter_expand_custom_emoji] && note.respond_to?(:inline_photo)
        end_index += -note.description.bytesize + 1
        rect = Pango::Rectangle.new(0, y, height, height)
        shape = Pango::AttrShape.new(rect, rect, note.inline_photo)
        shape.start_index = start_index
        shape.end_index = end_index
        attr_list.insert(shape)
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
      h[expand_emoji] = score.map{|note|
        if expand_emoji && note.respond_to?(:inline_photo)
          '.'
        else
          note.description
        end
      }.to_a.join
    end
  end

end
