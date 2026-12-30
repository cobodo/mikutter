# -*- coding: utf-8 -*-
# 通知管理プラグイン

require_relative 'model/activity'

Plugin.create(:activity) do

  # 新しいアクティビティの種類を定義する。設定に表示されるようになる
  # ==== Args
  # [kind] 種類
  # [name] 表示する名前
  defdsl :defactivity do |kind, name|
    kind, name = kind.to_sym, name.to_s
    filter_activity_kind do |data|
      data[kind] = name
      [data] end end

  on_favorite do |service, user, message|
    activity(:favorite, "#{message.user[:idname]}: #{message.to_s}",
             description:(_("@%{user} がふぁぼふぁぼしました") % {user: user[:idname]} + "\n" +
                          "@#{message.user[:idname]}: #{message.to_s}"),
             icon: user.icon,
             related: message.user.me? || user.me?,
             service: service,
             children: [user, message, message.user])
  end

  on_unfavorite do |service, user, message|
    activity(:unfavorite, "#{message.user[:idname]}: #{message.to_s}",
             description:(_("@%{user} があんふぁぼしました") % {user: user[:idname]} + "\n" +
                          "@#{message.user[:idname]}: #{message.to_s}"),
             icon: user.icon,
             related: message.user.me? || user.me?,
             service: service,
             children: [user, message, message.user])
  end

  on_retweet do |retweets|
    retweets.each { |retweet|
      retweet.retweet_source_d.next{ |source|
        activity(:retweet, retweet.to_s,
                 description:(_("@%{user} がリツイートしました") % {user: retweet.user[:idname]} + "\n" +
                              "@#{source.user[:idname]}: #{source.to_s}"),
                 icon: retweet.user.icon,
                 date: retweet[:created],
                 related: (retweet.user.me? || source && source.user.me?),
                 service: Service.primary,
                 children: [retweet.user, source, source.user]) }.terminate(_ 'リツイートソースが取得できませんでした') }
  end

  # 他人の投稿がシェアされたことは、タイムラインを見ればわかる。
  # 自分がシェアしたときは、過去の分もタイムラインを取得するたびにイベントが発生することがある。
  # そのため、自分の投稿が他人にシェアされたときだけ通知する
  on_share do |user, message|
    next if !message.from_me? || user.me?
    activity(:retweet, "#{message.user.idname}: #{message.to_s}",
             description:(_("@%{user} がリツイートしました") % {user: user.idname} + "\n" +
                          "@#{message.user.idname}: #{message.to_s}"),
             icon: user.icon,
             related: true,
             children: [user, message, message.user])
  end

  # _messages_ は、 _world_ への返信や、 _world_ が宛先に含まれている投稿。
  # シェアされたときもこのイベントが発生するが、on_shareで通知する
  on_mention do |world, messages|
    Plugin.filtering(:show_filter, messages.reject { |m| m.retweet? || m.from_me? }).first.each do |message|
      activity(:mention, "#{message.user.idname}: #{message.to_s}",
               description:(_("@%{user} からリプライが届きました") % {user: message.user.idname} + "\n" +
                            "@#{message.user.idname}: #{message.to_s}"),
               icon: message.user.icon,
               date: message.created,
               related: true,
               service: world,
               children: [message.user, message])
    end
  end

  # _users_ は、 _world_ を新しくフォローしたユーザ
  on_followers_created do |world, users|
    # 複数のアカウントを使っているときに、どのアカウントがフォローされたかわかるようにする
    followee = world.user_obj if world.respond_to?(:user_obj)
    users.each do |user|
      title = followee ? _("@%{user} が @%{followee} をフォローしました") % {user: user.idname, followee: followee.idname} : _("@%{user} にフォローされました") % {user: user.idname}
      activity(:follow, title,
               icon: user.icon,
               related: true,
               service: world,
               children: [user, followee].compact)
    end
  end

  # _messages_ は、 _world_ の投稿を引用している投稿
  on_quoted do |world, messages|
    Plugin.filtering(:show_filter, messages).first.each do |message|
      activity(:quoted, "#{message.user.idname}: #{message.to_s}",
               description:(_("@%{user} に引用されました") % {user: message.user.idname} + "\n" +
                            [message, *message.quoting_messages].map{ |m| "@#{m.user.idname}: #{m.to_s}" }.join("\n\n")),
               icon: message.user.icon,
               related: true,
               service: world,
               children: [message.user, message, *message.quoting_messages])
    end
  end

  defactivity :mention, _("リプライ")
  defactivity :retweet, _("リツイート")
  defactivity :quoted, _("引用")
  defactivity :favorite, _("ふぁぼ")
  defactivity :follow, _("フォロー")
  defactivity :list_member_added, _("リストに追加")
  defactivity :list_member_removed, _("リストから削除")
  defactivity :dm, _("ダイレクトメッセージ")
  defactivity :system, _("システムメッセージ")
  defactivity :error, _("エラー")

end
