# frozen_string_literal: true

module Plugin::Mastodon
  class SSEPublicType < Diva::Model
    field.has :server, Plugin::Mastodon::Instance, required: true

    attr_reader :datasource_slug
    attr_reader :title

    def uri
      URI::Generic.build({ scheme: 'plugin',
                           host: 'public.sse.mastodon',
                           path: "/#{@datasource_slug}" })
    end

    # Mastodon 4.2以降は公開タイムラインのストリーミングにも認証が必要なので、
    # 同じサーバのWorldがあればそのトークンを使う。
    def token
      Plugin.collect(:mastodon_worlds).find { |world| world.domain == server.domain }&.access_token
    end

    def public(only_media: false)
      params[:only_media] = only_media
      if only_media
        @datasource_slug = "mastodon-#{server.domain}-federated-media".to_sym
        @title = Plugin[:mastodon]._("Mastodon/%{domain}/連合タイムライン（メディアのみ）") % {domain: server.domain}
      else
        @datasource_slug = "mastodon-#{server.domain}-federated".to_sym
        @title = Plugin[:mastodon]._("Mastodon/%{domain}/連合タイムライン（全て）") % {domain: server.domain}
      end
      set_endpoint('public')
    end

    def public_local(only_media: false)
      params[:only_media] = only_media
      if only_media
        @datasource_slug = "mastodon-#{server.domain}-local-media".to_sym
        @title = Plugin[:mastodon]._("Mastodon/%{domain}/ローカルタイムライン（メディアのみ）") % {domain: server.domain}
      else
        @datasource_slug = "mastodon-#{server.domain}-local".to_sym
        @title = Plugin[:mastodon]._("Mastodon/%{domain}/ローカルタイムライン（全て）") % {domain: server.domain}
      end
      set_endpoint('public/local')
    end

    def set_endpoint(endpoint)
      @endpoint = endpoint
      self
    end

    # ストリーミングAPIのホストはあとから判明することがあるので、接続するたびに呼び出すこと
    def perma_link
      Diva::URI.new('https://%{host}/api/v1/streaming/%{endpoint}?%{query}' % {
                      host:     server.streaming_host,
                      endpoint: @endpoint,
                      query:,
                    })
    end

    def params
      @params ||= {}
    end

    def query
      params.map { |pair| pair.join('=') }.join('&')
    end

    def inspect
      "#<#{self.class}: #{@datasource_slug} #{perma_link}>"
    end
  end
end
