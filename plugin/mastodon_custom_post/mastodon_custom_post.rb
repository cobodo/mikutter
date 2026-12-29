# -*- coding: utf-8 -*-

Plugin.create(:mastodon_custom_post) do
  @visibilities = %w[direct private unlisted public].freeze

  command(
    :mastodon_custom_post,
    name: _('カスタム投稿'),
    condition: ->(opt) do
      mastodon?(opt.world) && opt.widget.editable?
    end,
    visible: true,
    icon: Skin[:post],
    role: :postbox
  ) do |opt|
    i_postbox = opt.widget
    postbox, = Plugin.filtering(:gui_get_gtk_widget, i_postbox)
    body = postbox.widget_post.buffer.text
    reply_to = postbox.mastodon_get_reply_to
    quote = postbox.mastodon_get_quote

    dialog(_('カスタム投稿')) {
      # オプションを並べる
      multitext _('CW警告文'), :spoiler_text
      self[:body] = body
      multitext _('本文'), :body
      self[:sensitive] = opt.world.account.source.sensitive
      boolean _('閲覧注意'), :sensitive

      self[:visibility] = Plugin::Mastodon::Util.visibility2select(
        visibility_default(opt.world.account.source.privacy, quote&.visibility == 'private' ? quote : reply_to)
      )
      select _('公開範囲'), :visibility do
        option :'1public', _('公開')
        option :'2unlisted', _('未収載')
        option :'3private', _('非公開')
        option :'4direct', _('ダイレクト')
      end

      # Mastodonは、引用と添付メディアや投票を同時に投稿できない
      next if quote

      settings _('添付メディア') do
        # mikutter-uwm-hommageの設定を勝手に持ってくる
        dirs = 10.times.map { |i|
          UserConfig[:"galary_dir#{i + 1}"]
        }.compact.reject(&:empty?)

        fileselect '', :media1, shortcuts: dirs, use_preview: true
        fileselect '', :media2, shortcuts: dirs, use_preview: true
        fileselect '', :media3, shortcuts: dirs, use_preview: true
        fileselect '', :media4, shortcuts: dirs, use_preview: true
      end

      settings _('投票を受付ける') do
        input '1', :poll_options1
        input '2', :poll_options2
        input '3', :poll_options3
        input '4', :poll_options4
        select _('投票受付期間'), :poll_expires_in do
          option :min5, _('5分')
          option :hour, _('1時間')
          option :day, _('1日')
          option :week, _('1週間')
          option :month, _('1ヶ月')
        end
        boolean _('複数選択可にする'), :poll_multiple
        boolean _('終了するまで結果を表示しない'), :poll_hide_totals
      end
    }.next do |result|
      # 投稿
      # まず画像をアップロード
      media_ids = []
      media_urls = []
      (1..4).each do |i|
        if result[:"media#{i}"]
          path = Pathname(result[:"media#{i}"])
          hash = +Plugin::Mastodon::API.call(:post, opt.world.domain, '/api/v1/media', opt.world.access_token, file: path) # TODO: Deferred.whenを使えば複数枚同時アップロードできる
          media_ids << hash[:id].to_i
          media_urls << hash[:text_url]
        end
      end
      # 画像がアップロードできたらcompose spellを起動
      opts = {
        body: result[:body]
      }
      opts[:quote] = quote if quote
      unless media_ids.empty?
        opts[:media_ids] = media_ids
      end
      unless result[:spoiler_text].empty?
        opts[:spoiler_text] = result[:spoiler_text]
      end
      opts[:sensitive] = result[:sensitive]
      opts[:visibility] = Plugin::Mastodon::Util.select2visibility(result[:visibility])

      if (1..4).any? { |i| result[:"poll_options#{i}"] }
        opts[:poll] = {}
        opts[:poll][:expires_in] = case result[:poll_expires_in]
                                   when :min5
                                     5 * 60 + 1 # validation error回避のための+1
                                   when :hour
                                     60 * 60
                                   when :day
                                     24 * 60 * 60
                                   when :week
                                     7 * 24 * 60 * 60
                                   when :month
                                     (Date.today.next_month - Date.today).to_i * 24 * 60 * 60 - 1 # validation error回避のための-1
                                   end
        opts[:poll][:multiple] = !!result[:poll_multiple]
        opts[:poll][:hide_totals] = !!result[:poll_hide_totals]
        opts[:poll][:options] = (1..4).map { |i| result[:"poll_options#{i}"] }.compact
      end

      compose(opt.world, reply_to, **opts)

      if Gtk::PostBox.list[0] == postbox
        postbox.widget_post.buffer.text = ''
      else
        postbox.destroy
      end
    end
  end

  def visibility_default(default, reply_to)
    if reply_to.is_a?(Plugin::Mastodon::Status)
      @visibilities[
        [
          @visibilities.index(default),
          @visibilities.index(reply_to.visibility),
          @visibilities.size - 1
        ].compact.min
      ]
    else
      default
    end
  end
end
