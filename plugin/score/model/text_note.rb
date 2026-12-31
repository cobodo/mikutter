# -*- coding: utf-8 -*-

module Plugin::Score
  class TextNote < Diva::Model
    register :score_text, name: "Text Note"

    field.string :description, required: true
    # 適用する装飾。次の文字列の配列で、知らない種類のものは無視してよい。
    # bold, italic, underline, strike, code（等幅）, quote（引用）
    # 次のものは、コロンに続けて値を指定する。
    # color:#rrggbb（文字色）, background:#rrggbb（背景色）, alpha:0.7（不透明度）, scale:2.0（周りの文字に対する大きさ）,
    # font:serif（書体。serif, monospace, cursive, fantasy, emoji, mathのいずれか）
    field.has :decorations, [:string]

    def inspect
      "text note(#{description})"
    end
  end
end
