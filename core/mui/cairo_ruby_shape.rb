# -*- coding: utf-8 -*-
# frozen_string_literal: true

require 'gtk3'

# ルビ付きの文字列を、Pango::Layoutの中で1文字分の図形として描画する。
# Pangoにはルビの機能がないので、カスタム絵文字と同じくPango::AttrShapeを使う。
class Gdk::RubyShape
  SCALE = 0.6 # 親文字に対する、ルビの文字の大きさ

  # _note_ を描画するインスタンスを返す。
  # Pango::AttrShapeからの参照だけではGCされてしまうので、 _note_ に保持させておく
  # ==== Args
  # [note] Plugin::Score::RubyNote
  # [font] Pango::FontDescription 親文字のフォント
  def self.of(note, font)
    note.rendering_cache[font.to_s] ||= new(note, font)
  end

  def initialize(note, font)
    annotation_size = (font.size * SCALE * Gdk::MarkupGenerator.scale_of(note)).round
    attr_list = Pango::AttrList.new
    Gdk::MarkupGenerator.insert_decorations(attr_list, note, 0, note.base.bytesize, font:)
    @base = layout(note.base, font, attr_list)
    @annotation = layout(note.annotation, font.dup.tap { |fd| fd.size = annotation_size })
    @width = [@base, @annotation].map { |l| l.pixel_size[0] }.max
    @base_y = @annotation.pixel_size[1]
    @height = @base_y + @base.pixel_size[1]
  end

  # 描画に必要な領域。ベースラインが原点になる
  # ==== Args
  # [max_width] これより広い場合は縮小する（Pango単位）。負なら制限なし
  # ==== Return
  # [Pango::Rectangle]
  def rectangle(max_width)
    width = @width * Pango::SCALE
    width = max_width if max_width.between?(1, width)
    Pango::Rectangle.new(0, -@base_y * Pango::SCALE - @base.baseline, width, @height * Pango::SCALE)
  end

  # 左上を原点として描画する
  # ==== Args
  # [context] Cairo::Context
  # [width] rectangleで確保した幅(px)
  def render(context, width)
    context.scale(width.fdiv(@width), 1) if width < @width
    render_center(context, @annotation, 0)
    render_center(context, @base, @base_y)
  end

  private

  def render_center(context, layout, y)
    context.move_to((@width - layout.pixel_size[0]) / 2, y)
    context.show_pango_layout(layout)
  end

  def layout(text, font, attr_list = nil)
    context = PangoCairo::FontMap.default.create_context
    # fontは、ルビ以外の文字に合わせて絞り込まれていることがある
    context.set_font_description(Pango::FontDescription.with_fallback(font.to_s).narrow_families(text))
    Pango::Layout.new(context).tap do |layout|
      layout.text = text
      layout.attributes = attr_list if attr_list
    end
  end
end
