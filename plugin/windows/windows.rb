# frozen_string_literal: true

Plugin.create(:windows) do
  next unless Gem.win_platform?

  # ドライブレターを含むfileスキームのURIを、Windowsのファイルパスにする。
  # file:///V:/foo.png のほか、パスをそのまま繋げた file:V:/foo.png も受け付ける。
  filter_file_uri_to_path do |uri, path|
    path ||= Addressable::URI.parse(uri.to_s).path[%r{\A/?([A-Za-z]:/.*)\z}m, 1]
    [uri, path]
  end
end
