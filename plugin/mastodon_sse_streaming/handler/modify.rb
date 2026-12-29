# frozen_string_literal: true

module Plugin::MastodonSseStreaming::Handler
  # 既に受信したTootの編集と削除を反映する。
  # 画面の更新などは、それぞれmessage_modifiedイベントとdestroyedイベントを通じて行われる。
  class Modify
    # @param [Plugin::Mastodon::SSEAuthorizedType|Plugin::Mastodon::SSEPublicType] connection_type
    def initialize(connection_type)
      @connection_type = connection_type
    end

    # @params [String] event
    # @params [Hash|Integer|String] payload
    def call(event, payload)
      case event
      when 'status.update'
        Plugin::Mastodon::Status.update_known(@connection_type.server, payload)
      when 'delete'
        # payloadは削除されたTootのID
        Plugin::Mastodon::Status.destroy_known(@connection_type.server, payload.to_s)
      end
    end
  end
end
