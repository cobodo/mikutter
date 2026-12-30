# frozen_string_literal: true

require_relative 'connection'
require_relative 'handler/conversation'
require_relative 'handler/favorite'
require_relative 'handler/follow'
require_relative 'handler/mention'
require_relative 'handler/modify'
require_relative 'handler/poll'
require_relative 'handler/quote'
require_relative 'handler/reblog'
require_relative 'handler/update'

Plugin.create(:mastodon_sse_streaming) do
  # TODO: UserConfig[:mastodon_enable_streaming] の設定をできるようにする

  @generators = {} # world_hash => [Pluggaloid::StreamGenerator]
  @connection_pool = {} # world_hash => { connection_type_uri => Connection }

  subscribe(:mastodon_worlds__add).each do |new_world|
    generators = @generators[new_world.hash] = []
    [new_world.sse.user,
     new_world.sse.public,
     new_world.sse.public_local,
     new_world.sse.public(only_media: true),
     new_world.sse.public_local(only_media: true)].each { |stream| generators << generate_stream(stream) }
    new_world.get_lists.next { |lists|
      # リストを取得している間に、アカウントが削除されることがある
      next unless @generators[new_world.hash].equal?(generators)
      lists.each do |l|
        generators << generate_stream(new_world.sse.list(list_id: l[:id].to_i, title: l[:title]))
      end
    }.terminate(_('Mastodon: リスト取得時にエラーが発生しました'))
    add_notification_handlers(new_world.sse.user)
    generators << generate_mention_stream(new_world.sse.mention)
    generators << generate_direct_stream(new_world.sse.direct)
  end

  subscribe(:mastodon_worlds__delete).each do |lost_world|
    stop_streams(lost_world)
  end

  subscribe(:mastodon_servers__add).each do |server|
    @generators[server.hash] = [
      server.sse.public,
      server.sse.public_local,
      server.sse.public(only_media: true),
      server.sse.public_local(only_media: true)
    ].map { |stream| generate_stream(stream) }
  end

  subscribe(:mastodon_servers__delete).each do |lost_server|
    stop_streams(lost_server)
  end

  def generate_stream(connection_type)
    generate(:extract_receive_message, connection_type.datasource_slug) do |stream_input|
      connection_pool(connection_type).add_handler(
        Plugin::MastodonSseStreaming::Handler::Update.new(
          connection_type,
          &stream_input.method(:<<)
        )
      )
    end
  end

  def generate_mention_stream(connection_type)
    generate(:extract_receive_message, connection_type.datasource_slug) do |stream_input|
      connection_pool(connection_type).add_handler(
        Plugin::MastodonSseStreaming::Handler::Mention.new(
          connection_type,
          &stream_input.method(:<<)
        )
      )
    end
  end

  def generate_direct_stream(connection_type)
    generate(:extract_receive_message, connection_type.datasource_slug) do |stream_input|
      connection_pool(connection_type).add_handler(
        Plugin::MastodonSseStreaming::Handler::Conversation.new(
          connection_type,
          &stream_input.method(:<<)
        )
      )
    end
  end

  # 抽出タブで使われているかどうかに関わらず、通知を受信する
  def add_notification_handlers(connection_type)
    connection_pool(connection_type).add_handler(
      Plugin::MastodonSseStreaming::Handler::Mention.new(
        connection_type
      ) do |message|
        Plugin.call(:mention, connection_type.world, [message])
      end
    ).add_handler(
      Plugin::MastodonSseStreaming::Handler::Reblog.new(
        connection_type,
        &Plugin.method(:call).curry(3).(:share)
      )
    ).add_handler(
      Plugin::MastodonSseStreaming::Handler::Favorite.new(
        connection_type,
        &Plugin.method(:call).curry(4).(:favorite, connection_type.world)
      )
    ).add_handler(
      Plugin::MastodonSseStreaming::Handler::Follow.new(
        connection_type
      ) do |user|
        Plugin.call(:followers_created, connection_type.world, [user])
      end
    ).add_handler(
      Plugin::MastodonSseStreaming::Handler::Poll.new(
        connection_type
      ) do |message|
        activity(:poll, _('投票が終了しました'), description: message.uri.to_s)
      end
    ).add_handler(
      Plugin::MastodonSseStreaming::Handler::Quote.new(
        connection_type
      ) do |message|
        Plugin.call(:quoted, connection_type.world, [message])
      end
    ).add_handler(
      Plugin::MastodonSseStreaming::Handler::Modify.new(connection_type)
    )
  end

  def connection_pool(connection_type)
    pool = @connection_pool[owner_of(connection_type).hash] ||= {}
    pool[connection_type.uri] ||= Plugin::MastodonSseStreaming::Connection.new(connection_type)
  end

  def owner_of(connection_type)
    case connection_type
    when Plugin::Mastodon::SSEAuthorizedType then connection_type.world
    when Plugin::Mastodon::SSEPublicType     then connection_type.server
    end
  end

  # StreamGeneratorは、tagsを付けて作ってもdetach(tag)では止まらないので、直接止める
  def stop_streams(world_or_server)
    @generators.delete(world_or_server.hash)&.each(&:detach)
    @connection_pool.delete(world_or_server.hash)&.each_value(&:disconnect)
  end
end
