# frozen_string_literal: true

Plugin.create(:windows) do
  next unless Gem.win_platform?

  require_relative 'notification'
  require_relative 'shell'
  require_relative 'sound'

  UserConfig[:windows_notification] = true if UserConfig[:windows_notification].nil?

  settings _('Windows') do
    notification = boolean(_('Windowsの通知を使う'), :windows_notification)
                   .tooltip(_('通知を出すために、アプリ名とアイコンをレジストリに登録します'))
    button = Gtk::Button.new(label: _('通知の登録を解除'))
    button.tooltip_text = _('レジストリへの登録を消し、Windowsの通知を使わないようにします')
    button.ssc(:clicked) do
      notification.native.active = false
      unregister_notification
      false
    end
    native button
  end

  filter_url_opener do |opener|
    [opener || Plugin::Windows::Shell.method(:open_url).to_proc]
  end

  on_popup_notify do |user, text, &stop|
    next unless UserConfig[:windows_notification]
    if text.is_a?(Diva::Model)
      text = text.respond_to?(:folded_description) ? text.folded_description : text.description
    end
    notification_icon(user).trap { |err|
      warn err
      nil
    }.next { |icon|
      popup(user.title, text.to_s, icon)
    }.trap { |err|
      error err
    }
    stop.call
  end

  # 通知を表示する。最初の1回だけ、アプリとしての登録もする
  def popup(title, body, icon)
    @registered ||= begin
      Plugin::Windows::Notification.register(Environment::ACRO, name: Environment::NAME, icon: File.expand_path(Skin.get_path('icon')))
      true
    end
    Plugin::Windows::Notification.show(Environment::ACRO, title, body, icon:, seconds: UserConfig[:notify_expire_time])
  end

  # popupで登録した内容を消す。次に通知を表示するときは、また登録される
  def unregister_notification
    Plugin::Windows::Notification.unregister(Environment::ACRO)
    @registered = false
    activity :system, _('Windowsの通知の登録を解除しました')
  rescue Plugin::Windows::Notification::Error => err
    error err
    activity :error, _('Windowsの通知の登録を解除できませんでした')
  end

  # _user_ のアイコンをファイルに保存し、そのパスを得るDeferredを返す
  def notification_icon(user)
    size = Plugin::Windows::Notification::ICON_SIZE
    Delayer::Deferred.new.next do
      path = File.expand_path(File.join(Environment::TMPDIR, 'windows', 'icon', "#{Digest::MD5.hexdigest(user.icon.uri.to_s)}.png"))
      next path if FileTest.exist?(path)
      user.icon.download_pixbuf(width: size, height: size).next do |pixbuf|
        FileUtils.mkdir_p(File.dirname(path))
        pixbuf.save(path, 'png')
        path
      end
    end
  end

  # 再生方法が設定されていなければ先頭のものが使われるので、defsoundを使わずに先頭へ加える
  filter_sound_servers do |servers|
    play = ->(filename) { Plugin::Windows::Sound.play(filename) if FileTest.exist?(filename) }
    [[::Sound.new(slug: :windows, name: 'Windows', play:), *servers]]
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
