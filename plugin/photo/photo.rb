# -*- coding: utf-8 -*-
require_relative 'model/photo'
Plugin.create :photo do
  # 第一引数のpermalinkを指すModelを全て取得するフィルタ。
  # このフィルタでは、画像を指すModelしか返ってこない
  defevent :photo_filter,
           prototype: [Object, Pluggaloid::COLLECT]

  # fileスキームのURIと、uri_filterでそれに変換されるファイルパスは、file_pathプラグインが担当する。
  filter_photo_filter do |permalink, photos|
    if permalink.is_a?(Diva::Model) || !Plugin.filtering(:uri_filter, permalink.to_s).first.to_s.start_with?('file:')
      photos << Plugin::Photo::Photo[permalink]
    end
    [permalink, photos]
  end
end

