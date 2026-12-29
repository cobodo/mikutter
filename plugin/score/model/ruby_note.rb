# -*- coding: utf-8 -*-

module Plugin::Score
  # ルビ（ふりがな）付きの文字列。
  # ルビを描画できない場面では、descriptionの「親文字（ルビ）」をそのまま表示すればよい。
  class RubyNote < Diva::Model
    register :score_ruby, name: "Ruby Note"

    field.string :base, required: true # 親文字
    field.string :annotation, required: true # ルビ
    field.has :decorations, [:string] # TextNoteのdecorationsと同じ

    def description
      "#{base}（#{annotation}）"
    end

    # 描画する側が、フォントごとに作ったオブジェクトを保持しておくためのHash
    def rendering_cache
      @rendering_cache ||= {}
    end

    def inspect
      "ruby note(#{base}, #{annotation})"
    end
  end
end
