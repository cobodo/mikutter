# -*- coding: utf-8 -*-

module Plugin::Score
  class TextNote < Diva::Model
    register :score_text, name: "Text Note"

    field.string :description, required: true
    # 適用する装飾。次の文字列の配列で、知らない種類のものは無視してよい。
    # bold, italic, underline, strike, code（等幅）, quote（引用）
    field.has :decorations, [:string]

    def inspect
      "text note(#{description})"
    end
  end
end
