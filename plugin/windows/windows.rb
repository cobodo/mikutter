# frozen_string_literal: true

Plugin.create(:windows) do
  next unless Gem.win_platform?

  require_relative 'shell'

  filter_url_opener do |opener|
    [opener || Plugin::Windows::Shell.method(:open_url).to_proc]
  end

  # ドライブレターを含むfileスキームのURIを、Windowsのファイルパスにする。
  # file:///V:/foo.png のほか、パスをそのまま繋げた file:V:/foo.png も受け付ける。
  filter_file_uri_to_path do |uri, path|
    path ||= (uri.path || Addressable::URI.parse(uri.to_s).path)[%r{\A/?([A-Za-z]:/.*)\z}m, 1]
    [uri, path]
  end

  # ファイル選択ダイアログなどから得られる V:\foo.png のようなパスを、fileスキームのURIにする。
  filter_uri_filter do |uri|
    if uri.is_a?(String) && uri.match?(%r{\A[A-Za-z]:[\\/]})
      [Addressable::URI.new(scheme: 'file', host: '', path: "/#{uri.tr('\\', '/')}")]
    else
      [uri]
    end
  end
end
