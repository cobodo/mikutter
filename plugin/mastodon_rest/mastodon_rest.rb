Plugin.create(:mastodon_rest) do
  @generators = {} # world_hash => [Pluggaloid::StreamGenerator]
  # Mastodonの通知の種類 => past_notificationsイベントに渡すkind
  @notification_kinds = {
    'favourite' => :favorite,
    'reblog' => :share,
    'mention' => :mention,
    'quote' => :quoted,
    'follow' => :followers_created
  }.freeze

  subscribe(:mastodon_worlds__add).each do |new_world|
    generators = @generators[new_world.hash] = []
    [ new_world.rest.user,
      new_world.rest.mention,
      new_world.rest.direct,
      new_world.rest.bookmarks,
      new_world.rest.public,
      new_world.rest.public_local,
      new_world.rest.public(only_media: true),
      new_world.rest.public_local(only_media: true)
    ].each { |stream| generators << generate_stream(stream) }
    new_world.get_lists.next { |lists|
      # リストを取得している間に、アカウントが削除されることがある
      next unless @generators[new_world.hash].equal?(generators)
      lists.each do |l|
        generators << generate_stream(new_world.rest.list(list_id: l[:id].to_i, title: l[:title]))
      end
    }.terminate(_('Mastodon: リスト取得時にエラーが発生しました'))
    watch_notifications(new_world, generators)
  end

  subscribe(:mastodon_worlds__delete).each do |lost_world|
    stop_streams(lost_world)
  end

  subscribe(:mastodon_servers__add).each do |server|
    @generators[server.hash] = [
      server.rest.public,
      server.rest.public_local,
      server.rest.public(only_media: true),
      server.rest.public_local(only_media: true)
    ].map { |stream| generate_stream(stream) }
  end

  subscribe(:mastodon_servers__delete).each do |lost_server|
    stop_streams(lost_server)
  end

  def generate_stream(connection_type)
    generate(:extract_receive_message, connection_type.datasource_slug) do |stream_input|
      Delayer::Deferred.next do
        wait_count = Float::INFINITY
        until stream_input.die?
          wait_count += 1
          if wait_count >= UserConfig[:mastodon_rest_interval]
            wait_count = 0
            (+query(connection_type))&.yield_self(&stream_input.method(:bulk_add))
          end
          +Delayer::Deferred.sleep(60)
        end
      rescue Pluggaloid::NoReceiverError
        # ignore
      end.trap do |err|
        Delayer.new { raise err }
      end
    end
  end

  # 最近の通知を取得して、アクティビティに記録する。
  # 新しい通知はストリーミングで届くが、起動する前や、接続が切れている間の通知はここで補う。
  # _generators_ は、アカウントが削除されたことを知るために使う
  def watch_notifications(world, generators)
    Delayer::Deferred.next do
      latest_id = nil
      while @generators[world.hash].equal?(generators)
        notifications = +fetch_notifications(world, latest_id)
        break unless @generators[world.hash].equal?(generators)
        unless notifications.empty?
          latest_id = notifications.first[:id]
          past = notifications.filter_map { |notification| past_notification(world, notification) }
          Plugin.call(:past_notifications, world, past) unless past.empty?
        end
        +Delayer::Deferred.sleep(60 * UserConfig[:mastodon_rest_interval])
      end
    end.trap do |err|
      Delayer.new { raise err }
    end
  end

  # _latest_id_ より後に届いた通知を、新しい順に返す。取得できなければ空の配列
  def fetch_notifications(world, latest_id)
    Plugin::Mastodon::API.call(:get, world.domain, '/api/v1/notifications', world.access_token,
                               limit: 40, **{ since_id: latest_id }.compact)
      .next(&:value)
      .terminate(_('Mastodon: 通知を取得できませんでした'))
      .trap { [] }
  end

  # APIのレスポンスを、past_notificationsイベントに渡す形式に変換する
  # ==== Return
  # [Hash] past_notificationsイベントに渡す値
  # [nil] アクティビティに記録しない通知
  def past_notification(world, notification)
    kind = @notification_kinds[notification[:type]]
    return unless kind && notification[:account]
    if kind != :followers_created
      # 削除された投稿や、ミュートしているユーザの投稿はnilになる
      message = notification[:status] && Plugin::Mastodon::Status.build(world.server, notification[:status])
      return unless message
    end
    { kind:, user: Plugin::Mastodon::Account.new(notification[:account]), message:,
      date: Time.iso8601(notification[:created_at]).localtime }
  end

  def query(connection_type)
    Plugin::Mastodon::API.call(:get, connection_type.uri.host, connection_type.uri.path, connection_type.token, limit: 200, **connection_type.params).next { |api_response|
      case connection_type.response_entities
      when :status
        Plugin::Mastodon::Status.bulk_build(connection_type.server, api_response.value)
      when :notification
        # 投稿を伴わない通知にはstatusがない
        Plugin::Mastodon::Status.bulk_build(connection_type.server, api_response.value.filter_map { |h| h[:status] }).compact
      when :conversation
        # 投稿がすべて削除された会話はlast_statusがnullになる
        Plugin::Mastodon::Status.bulk_build(connection_type.server, api_response.value.filter_map { |h| h[:last_status] }).compact
      end
    }.terminate(_('Mastodon: %{title}取得時にエラーが発生しました') % {title: connection_type.title})
      .trap{ nil }
  end

  # StreamGeneratorは、tagsを付けて作ってもdetach(tag)では止まらないので、直接止める
  def stop_streams(world_or_server)
    @generators.delete(world_or_server.hash)&.each(&:detach)
  end
end
