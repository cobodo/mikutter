# frozen_string_literal: true

module Plugin::Score
  # ハイパーリンクの文字列の中にある絵文字。
  # HyperLinkNoteと同じように開くことができ、EmojiNoteと同じように画像として表示される。
  class HyperLinkEmojiNote < Diva::Model
    register :score_hyperlink_emoji, name: "Hyperlink Emoji Note"

    field.has :emoji, Diva::Model, required: true # inline_photoメソッドを持つModel
    field.uri :uri, required: true
    field.has :reference, Diva::Model, required: false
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
      "hyperlink emoji note(#{description}, #{uri})"
    end
  end
end
