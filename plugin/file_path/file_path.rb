# -*- coding: utf-8 -*-

require_relative 'model/photo'

Plugin.create(:file_path) do
  # fileスキームのURIが指すファイルの、ローカルファイルシステム上のパスを得る。
  # URIのpathをそのままファイルパスとして使えない環境では、このフィルタでパスを返す。
  defevent :file_uri_to_path,
           prototype: [Diva::URI, tcor(String, nil)]

  filter_photo_filter do |permalink, photos|
    if !permalink.is_a?(Diva::Model) && permalink.to_s.start_with?('file:')
      uri = Diva::URI(permalink)
      photos << Plugin::Photo::Photo.generate(
        [{ policy: :original, photo: Plugin::FilePath::Photo[uri] }],
        perma_link: uri
      )
    end
    [permalink, photos]
  end

  # Unix local file path
  filter_uri_filter do |uri|
    if uri.is_a?(String) && uri.start_with?('/')
      [Addressable::URI.new(scheme: 'file', path: uri)]
    else
      [uri]
    end
  end

end
