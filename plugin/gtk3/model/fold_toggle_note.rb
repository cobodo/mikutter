# frozen_string_literal: true

module Plugin::Gtk3
  # MiraclePainterの本文の折りたたみを開閉するために、本文の末尾に表示する文字列
  class FoldToggleNote < Diva::Model
    register :gtk3_fold_toggle, name: 'Fold toggle'

    field.string :description, required: true
  end
end
