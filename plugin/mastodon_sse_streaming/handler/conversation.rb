# frozen_string_literal: true

module Plugin::MastodonSseStreaming::Handler
  class Conversation
    # @param [Plugin::Mastodon::SSEAuthorizedType] connection_type
    # @yield [message] SSEで受信したconversationひとつにつき一度呼ばれる
    # @yieldparam [Plugin::Mastodon::Status] message 会話の最後のToot
    def initialize(connection_type, &receiver)
      @connection_type = connection_type
      @receiver = receiver
    end

    # @params [String] event
    # @params [Hash] payload
    def call(event, payload)
      return if event != 'conversation'
      case payload
      in last_status: Hash => status
        message = Plugin::Mastodon::Status.build(@connection_type.server, status)
        @receiver.(message) if message
      else
        # noop
      end
    end
  end
end
