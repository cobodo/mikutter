# frozen_string_literal: true

module Plugin::MastodonSseStreaming::Handler
  class Quote
    # @param [Plugin::Mastodon::SSEAuthorizedType|Plugin::Mastodon::SSEPublicType] connection_type
    # @yield [message] SSEで受信した引用の通知ひとつにつき一度呼ばれる
    # @yieldparam [Plugin::Mastodon::Status] message このWorldのTootを引用しているToot
    def initialize(connection_type, &receiver)
      @connection_type = connection_type
      @receiver = receiver
    end

    # @params [String] event
    # @params [Hash] payload
    def call(event, payload)
      return if event != 'notification'
      case payload
      in type: 'quote', status: Hash => status
        # ミュートしているユーザのTootはnilになる
        message = Plugin::Mastodon::Status.build(@connection_type.server, status)
        @receiver.(message) if message
      else
        # noop
      end
    end
  end
end
