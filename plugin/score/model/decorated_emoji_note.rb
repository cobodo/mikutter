# frozen_string_literal: true

module Plugin::Score
  # 装飾された文字列の中にある絵文字。大きさなどを、周りの文字列に合わせるために使う。
  class DecoratedEmojiNote < Diva::Model
    register :score_decorated_emoji, name: "Decorated Emoji Note"

    field.has :emoji, Diva::Model, required: true # inline_photoメソッドを持つModel
    field.has :decorations, [:string] # TextNoteのdecorationsと同じ

    def description
      emoji.description
    end

    def inline_photo
      emoji.inline_photo
    end

    # アニメーションする画像。アニメーションしない絵文字ならnil
    def animated_photo
      emoji.animated_photo if emoji.respond_to?(:animated_photo)
    end

    def inspect
      "decorated emoji note(#{description})"
    end
  end
end
