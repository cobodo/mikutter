# coding: utf-8

module Plugin::Mastodon
  # https://github.com/tootsuite/documentation/blob/master/Using-the-API/API.md#status
  # 必ずStatus.buildメソッドを通して生成すること
  class Status < Diva::Model
    extend Gem::Deprecate
    include Diva::Model::MessageMixin

    register :mastodon_status, name: Plugin[:mastodon]._('トゥート'), timeline: true, reply: true, myself: true

    field.string :id, required: true
    field.string :original_uri, required: true # APIから取得するfediverse uniqueなURI文字列
    field.uri :url, required: true
    field.has :account, Account, required: true
    field.string :in_reply_to_id
    field.string :in_reply_to_account_id
    field.has :reblog, Status
    field.string :content, required: true
    field.time :created_at, required: true
    field.time :edited_at # 最後に編集された日時。編集されていなければnil
    field.time :modified
    field.time :created
    field.int :reblogs_count
    field.int :favourites_count
    field.bool :reblogged
    field.bool :favourited
    field.bool :muted
    field.bool :sensitive
    field.string :spoiler_text
    field.string :visibility
    field.has :application, Application
    field.string :language
    field.bool :pinned
    field.bool :bookmarked

    field.string :domain, required: true # APIには無い追加フィールド

    field.has :emojis, [Emoji]
    field.has :media_attachments, [Attachment]
    field.has :mentions, [Mention]
    field.has :tags, [Tag]
    field.has :card, Card
    field.has :poll, Poll

    # APIのquoteフィールドの内容
    field.string :quote_state # 引用の状態。引用していなければnil
    field.has :quoted_status, Status # 引用元。表示できない場合や、情報が省略されている場合はnil

    attr_accessor :reblog_status_uris # :: [String] APIには無い追加フィールド
      # ブーストしたStatusのuri（これらはreblogフィールドの値としてこのオブジェクトを持つ）と、acctを保持する。
    attr_accessor :favorite_accts # :: [String] APIには無い追加フィールド
    attr_accessor :description
    attr_accessor :score

    alias :uri :url # mikutter側の都合で、URI.parse可能である必要がある（API仕様上のuriフィールドとは異なる）。
    alias :perma_link :url
    alias :muted? :muted
    alias :pinned? :pinned
    alias :bookmarked? :bookmarked
    alias :retweet_ancestor :reblog
    alias :sensitive? :sensitive # NSFW系プラグイン用

    @@mute_mutex = Thread::Mutex.new

    VALID_URL_PRECEDING_CHARS = /(?:[^A-Z0-9@＠$#＃]|^)/io
    VALID_URL_QUERY_CHARS = /[a-z0-9!?\*'\(\);:&=\+\$\/%#\[\]\-_\.,~|@]/i
    VALID_URL_QUERY_ENDING_CHARS = /[a-z0-9_&=#\/\-]/i
    URL_PATTERN = %r{
      (#{VALID_URL_PRECEDING_CHARS})
      (
        (https?:\/\/)
        ((?:(?!-)[a-z0-9-]{1,63}(?<!-)\.)*(?:xn--)?[a-z]{2,})
        (?::(\d{1,5}))?
        (\/
          [^\s#?!$&'\*,;=]*
          (?:\#[^\s#?!$&'\*,;=]*)?
        )?
        (\?#{VALID_URL_QUERY_CHARS}*#{VALID_URL_QUERY_ENDING_CHARS})?
      )
    }iox
    TOOT_URI_RE = %r!\Ahttps://([^/]+)/@\w{1,30}/(\d+)\z!.freeze
    TOOT_ACTIVITY_URI_RE = %r!\Ahttps://(?<domain>[^/]*)/users/(?<acct>[^/]*)/statuses/(?<status_id>[^/]*)/activity\z!.freeze
    USERNAME_RE = /[a-z0-9_]+([a-z0-9_\.-]+[a-z0-9_]+)?/i
    MENTION_RE = /(?<=^|[^\/[:word:]])@((#{USERNAME_RE})(?:@[[:word:]\.\-]+[[:word:]]+)?)/i

    handle TOOT_URI_RE do |uri|
      Status.findbyuri(uri) || Status.fetch(uri)
    end

    class << self
      @@status_storage = WeakStorage.new(String, Status, name: 'toot')
      @@status_id_storage = WeakStorage.new(String, Status, name: 'toot-id')

      def add_status_storage(toot)
        raise "uri must not nil. but given #{toot.uri.inspect}" unless toot.uri
        if @@status_storage.has_key?("#{toot.domain}:#{toot.uri}")
          warn "key already exists: #{toot.domain}:#{toot.uri}"
        end
        @@status_storage["#{toot.domain}:#{toot.uri}"] = toot
        @@status_id_storage["#{toot.domain}:#{toot.id}"] = toot
      end

      # urlで検索する。
      # 但しブーストの場合はfediverse uri
      def findbyuri(uri, domain: nil)
        domain ||= Diva::URI(uri).host
        @@status_storage["#{domain}:#{uri}"]
      end

      def add_mutes(account_hashes)
        @@mute_mutex.synchronize {
          @@mutes ||= []
          @@mutes += account_hashes.map do |hash|
            hash = Account.regularize_acct hash
            hash[:acct]
          end
          @@mutes = @@mutes.uniq
        }
      end

      def clear_mutes
        @@mute_mutex.synchronize {
          @@mutes = []
        }
      end

      def muted?(acct)
        @@mute_mutex.synchronize {
          @@mutes.any? { |a| a == acct }
        }
      end

      # Mastodon APIレスポンスのJSONをパースした結果のHashを受け取り、それに対応する
      # インスタンスを返す。
      # ==== Args
      # [server] Mastodonサーバ (Plugin::Mastodon::Instance)
      # [record] APIレスポンスのstatusオブジェクト (Hash)
      # ==== Return
      # Plugin::Mastodon::Status
      def build(server, record)
        json2status(server.domain, record)
      end

      # buildと似ているが、配列を受け取って複数のインスタンスを同時に取得できる。
      # ==== Args
      # [server] Mastodonサーバ (Plugin::Mastodon::Instance)
      # [json] APIレスポンスのstatusオブジェクトの配列 (Array)
      # ==== Return
      # Plugin::Mastodon::Status の配列
      def bulk_build(server, json)
        json.map do |record|
          build(server, record)
        end.to_a
      end

      # 既に受信しているTootが編集されたとき、その内容を反映する。
      # 受信していないTootの場合は何もしない。
      # ==== Args
      # [server] Mastodonサーバ (Plugin::Mastodon::Instance)
      # [record] APIレスポンスのstatusオブジェクト (Hash)
      def update_known(server, record)
        build(server, record) if findbyuri(record[:url], domain: server.domain)
      end

      # 既に受信しているTootが削除されたことを、destroyedイベントで通知する。
      # 受信していないTootの場合は何もしない。
      # ==== Args
      # [server] Mastodonサーバ (Plugin::Mastodon::Instance)
      # [id] _server_ におけるTootのID (String)
      def destroy_known(server, id)
        status = @@status_id_storage.delete("#{server.domain}:#{id}")
        return unless status
        if status.reblog
          # ブーストが取り消されただけなので、ブースト元は残る
          status.reblog.reblog_status_uris.delete_if { |pair| pair[:uri] == status.uri.to_s }
          Plugin.call(:message_modified, status.reblog)
        end
        Plugin.call(:destroyed, [status])
      end

      def json2status(domain_name, record)
        record[:domain] = domain_name
        is_boost = false

        if record[:reblog]
          is_boost = true

          boost_record = Plugin::Mastodon::Util.deep_dup(record)
          boost_record[:reblog] = nil

          record = record[:reblog]
          record[:domain] = domain_name
        end
        uri = record[:url] # quoting_messages等のために@@status_storageには:urlで入れておく

        status = merge_or_create(domain_name, uri, record)
        return nil unless status

        # ブーストの処理
        if !is_boost
          status
            # ブーストではないので、普通にstatusを返す。
        else
          boost_uri = boost_record[:uri] # reblogには:urlが無いので:uriで入れておく
          boost = merge_or_create(domain_name, boost_uri, {**boost_record, url: boost_uri})
          return nil unless boost
          status.reblog_status_uris << { uri: boost_uri, acct: boost_record[:account][:acct] }
          status.reblog_status_uris.uniq!

          # ageなどの対応
          status.set_modified(boost.modified) if UserConfig[:retweeted_by_anyone_age] and (UserConfig[:retweeted_by_myself_age] or !boost.account.me?)

          boost[:retweet] = boost.reblog = status
            # わかりづらいが「ブーストした」statusの'reblog'プロパティにブースト元のstatusを入れている
          boost
            # 「ブーストした」statusを返す（appearしたのはそれに間違いないので。ブースト元はdon't care。
            # Gtk::TimeLine#block_addではmessage.retweet?ならmessage.retweet_sourceを取り出して追加する。
        end
      end

      def merge_or_create(domain_name, uri, new_hash)
        @@mutes ||= []
        if new_hash[:account] && new_hash[:account][:acct]
          account_hash = Account.regularize_acct(new_hash[:account])
          if @@mutes.index(account_hash[:acct])
            return nil
          end
        end

        expand_quote(domain_name, new_hash)
        status = findbyuri(uri, domain: domain_name)
        if status
          status = status.merge(domain_name, new_hash)
        else
          status = Status.new(new_hash)
        end
        status
      end

      # APIのquoteフィールドを、quote_stateとquoted_statusに展開する
      def expand_quote(domain_name, hash)
        quote = hash.delete(:quote)
        return unless quote
        hash[:quote_state] = quote[:state]
        if quote[:state] == 'accepted' && quote[:quoted_status]
          hash[:quoted_status] = json2status(domain_name, quote[:quoted_status])
          hash[:quote_state] = 'muted_account' unless hash[:quoted_status]
        end
      end

      def fetch(uri)
        if m = TOOT_URI_RE.match(uri.to_s)
          domain_name = m[1]
          id = m[2]
          Plugin::Mastodon::API.status(domain_name, id).next{ |resp|
            Status.json2status(domain_name, resp.value)
          }
        else
          Delayer::Deferred.new(true).tap{|d| d.fail(nil) }
        end
      end
    end

    def initialize(hash)
      @reblog_status_uris = []
      @favorite_accts = []

      if hash[:created_at].is_a? String
        # タイムゾーン考慮
        hash[:created_at] = Time.parse(hash[:created_at]).localtime
      end
      # cairo_sub_parts_message_base用
      hash[:created] = hash[:created_at]
      hash[:modified] = hash[:created_at] unless hash[:modified]

      # mikutterはuriをURI型であるとみなす
      hash[:original_uri] = hash[:uri]
      hash.delete :uri

      # sub_parts_client用
      if hash[:application] && hash[:application][:name]
        hash[:source] = hash[:application][:name]
      end

      regularize_mentions(hash[:domain], hash[:mentions])

      # notification用
      hash[:retweet] = hash[:reblog]

      super hash

      self[:user] = self[:account]
      if self.reblog.is_a?(Status) && self.reblog.account.is_a?(Account)
        self.reblog[:user] = self.reblog.account
      end

      @emoji_score = Hash.new

      update_score

      self.class.add_status_storage(self)
      Plugin.call(:mastodon_appear_toots, [self])
    end

    # CWが設定されていれば、その警告文だけを表示する
    def folded_score
      return if UserConfig[:mastodon_expand_spoiler] || actual_status.spoiler_text.to_s.empty?
      @folded_score ||= Plugin::Mastodon::Parser.dictate_score(CGI.escapeHTML(actual_status.spoiler_text), emojis: actual_status.emojis).last
    end

    # Mentionのacctにドメイン付加
    private def regularize_mentions(domain_name, mentions)
      mentions&.each do |mention|
        mention[:acct] = Account.regularize_acct_by_domain(domain_name, mention[:acct])
      end
    end

    private def update_score
      @folded_score = nil
      content = actual_status.content
      # 引用元を表示できない場合も、リンクを残すとそこから引用元が展開されてしまうので取り除く
      content = Plugin::Mastodon::Parser.strip_quote_inline(content) if quoting? || quote_unavailable_reason
      unless spoiler_text.empty?
        # spoiler_textはHTMLではない
        content = CGI.escapeHTML(spoiler_text) + "<br>----<br>" + content
      end
      @description, @score = Plugin::Mastodon::Parser.dictate_score(content, mentions: mentions, emojis: emojis, media_attachments: media_attachments, poll: poll)
      if quote_unavailable_reason
        note = Plugin::Score::TextNote.new(description: "\n[#{quote_unavailable_reason}]")
        @description += note.description
        @score += [note]
      end
    end

    # 引用元を表示できない場合、その理由を返す。
    # 引用していない場合や、引用元を表示できる場合はnilを返す。
    private def quote_unavailable_reason
      case actual_status.quote_state
      when nil, 'accepted'
        nil
      when 'pending'
        Plugin[:mastodon]._('引用元の投稿者の承認を待っています')
      when 'rejected', 'revoked'
        Plugin[:mastodon]._('引用元の投稿者が引用を許可していません')
      when 'deleted'
        Plugin[:mastodon]._('引用元の投稿は削除されました')
      when 'blocked_account', 'blocked_domain'
        Plugin[:mastodon]._('ブロックしているユーザの投稿を引用しています')
      when 'muted_account'
        Plugin[:mastodon]._('ミュートしているユーザの投稿を引用しています')
      else
        Plugin[:mastodon]._('引用元の投稿は表示できません')
      end
    end

    # この投稿が引用している投稿を返す
    def quoting_messages(force_retrieve=false)
      [actual_status.quoted_status].compact
    end

    def inspect
      "mastodon-status(#{uri} #{description})"
    end

    def merge(domain_name, new_hash)
      # 取得元が発言者の所属サーバーであれば優先する
      account_domain = account&.domain
      account_domain2 = Account.domain(new_hash[:account][:url])
      if !domain || domain != account_domain && domain_name == account_domain2
        self.id = new_hash[:id]
        self.domain = domain_name
        if !(application && self[:source]) && new_hash[:application]
          self.application = Application.new(new_hash[:application])
          self[:source] = application.name
        end
      end
      self.pinned = new_hash[:pinned] unless new_hash[:pinned].nil? # ストリーミングや他人のTootには含まれない
      self[:quote_approval] = new_hash[:quote_approval] if new_hash[:quote_approval]
      # 全て反映してから通知するため、短絡評価しない
      if [merge_counts(new_hash), merge_edit(domain_name, new_hash), merge_quote(new_hash)].any?
        Plugin.call(:message_modified, self)
      end
      self
    end

    # ブーストとお気に入りの件数を反映する。変化があれば真を返す
    private def merge_counts(new_hash)
      before = [reblogs_count, favourites_count]
      self.reblogs_count = new_hash[:reblogs_count] if new_hash[:reblogs_count]
      self.favourites_count = new_hash[:favourites_count] if new_hash[:favourites_count]
      before != [reblogs_count, favourites_count]
    end

    # 投稿者による編集を反映する。変化があれば真を返す。
    # 編集前の内容を後から受信することもあるので、手元の内容より新しい場合だけ反映する。
    private def merge_edit(domain_name, new_hash)
      return false unless new_hash[:edited_at]
      new_edited_at = Time.parse(new_hash[:edited_at].to_s).localtime
      return false if edited_at && new_edited_at <= edited_at
      self.edited_at = new_edited_at
      regularize_mentions(domain_name, new_hash[:mentions])
      self.content = new_hash[:content]
      self.spoiler_text = new_hash[:spoiler_text]
      self.sensitive = new_hash[:sensitive]
      self.language = new_hash[:language]
      self.media_attachments = new_hash[:media_attachments]
      self.mentions = new_hash[:mentions]
      self.tags = new_hash[:tags]
      self.emojis = new_hash[:emojis]
      self.card = new_hash[:card]
      self.poll = new_hash[:poll]
      update_score
      true
    end

    # 引用の承認や取り消しなど、引用の状態の変化を反映する。
    # 引用元の情報が省略されたレスポンスもあるので、その場合は既に持っている情報を維持する。
    # 変化があれば真を返す。
    private def merge_quote(new_hash)
      return false unless new_hash[:quote_state]
      quoted = new_hash[:quoted_status]
      quoted ||= quoted_status if new_hash[:quote_state] == 'accepted'
      return false if quote_state == new_hash[:quote_state] && quoted_status == quoted
      self.quote_state = new_hash[:quote_state]
      self.quoted_status = quoted
      update_score
      true
    end

    def actual_status
      reblog || self
    end

    # _world_ で、この投稿を引用できる可能性があるかどうかを、手元の情報だけで即座に返す。
    # 真を返しても、サーバに問い合わせると引用できないことがある。 World#quotable_status_id を参照。
    # ==== Args
    # [world] 引用するWorld
    # ==== Return
    # [true] 引用できる可能性がある
    # [false] 確実に引用できない
    def quotable?(world)
      status = actual_status
      return false if status.visibility == 'direct'
      return true if status.from_me?(world)
      approval = status[:quote_approval]
      return true unless approval
      # current_userは、認証せずに取得した投稿や他のアカウントで取得した投稿では、
      # _world_ が引用できる場合でもdeniedになるので、許可されている範囲だけで判断する
      [*approval[:automatic], *approval[:manual]].any?
    end

    def icon
      actual_status.account.icon
    end

    def user
      account
    end

    def server
      @server ||= Plugin::Mastodon::Instance.load(domain)
    end

    def retweet_count
      [actual_status.reblog_status_uris.size, actual_status.reblogs_count].compact.max
    end

    def favorite_count
      [@favorite_accts.size, actual_status.favourites_count].compact.max
    end

    def retweet?
      reblog.is_a? Status
    end

    def retweeted_by
      actual_status
        .reblog_status_uris
        .lazy
        .filter_map { |v| v[:acct] }
        .filter_map(&Account.method(:findbyacct))
        .uniq
        .to_a
    end

    def shared?(counterpart=nil)
      counterpart ||= Plugin.filtering(:world_current, nil).first
      if counterpart.respond_to?(:user_obj)
        counterpart = counterpart.user_obj
      end
      if counterpart.is_a?(Account)
        actual_status.retweeted_by.include?(counterpart)
      end
    end

    alias :retweeted? :shared?

    def favorited_by
      @favorite_accts.lazy.filter_map(&Account.method(:findbyacct)).uniq.to_a
    end

    def favorite?(counterpart = nil)
      counterpart ||= Plugin.filtering(:world_current, nil).first
      if counterpart.respond_to?(:user_obj)
        counterpart = counterpart.user_obj
      end

      if counterpart.is_a?(Account)
        @favorite_accts.include?(counterpart.idname)
      end
    end

    # sub_parts_client用
    def source
      actual_status.application&.name
    end

    def add_attachments(text)
      if media_attachments && !media_attachments.empty?
        media_attachments.each do |attachment|
          url = attachment.text_url || attachment.url
          if !text.include?(url.to_s)
            text += " <a href=\"#{url}\">#{url}</a>"
          end
        end
      end
      text
    end

    # 自分が _self_ にリプライを返していればtrue
    def mentioned_by_me?
      children.any?(&:from_me?)
    end

    # _self_ を宛先としたStatusのリストを返す
    def children
      @children ||= Set.new(retweeted_statuses)
    end

    protected def add_child(child)
      children << child
    end

    # この投稿の投稿主のアカウントの全権限を所有していればtrueを返す
    def from_me?(world = Plugin.collect(:worlds))
      account.me?(world)
    end

    # 通知用
    # 自分へのmention
    def mention_to_me?(world)
      return false if mentions.empty?
      return false if (!world.respond_to?(:account) || !world.account.respond_to?(:acct))
      mentions.map{|mention| mention.acct }.include?(world.account.acct)
    end

    # 自分へのreblog
    def reblog_to_me?(world)
      return false unless reblog
      reblog.from_me?(world)
    end

    def to_me_world
      world = Plugin.filtering(:world_current, nil).first
      return nil if (!mention_to_me?(world) && !reblog_to_me?(world))
      world
    end

    def to_me?(world = nil)
      if world
        if world.is_a? Plugin::Mastodon::World
          return mention_to_me?(world) || reblog_to_me?(world)
        else
          return false
        end
      end
      !!to_me_world
    end

    # activity用
    def to_s
      description
    end

    # ふぁぼ
    def favorite(do_fav)
      world, = Plugin.filtering(:world_current, nil)
      if do_fav
        Plugin[:mastodon].favorite(world, self)
      else
        Plugin[:mastodon].unfavorite(world, self)
      end
    end

    def retweeted_statuses
      reblog_status_uris.map{|pair| self.class.findbyuri(pair[:uri]) }.compact
    end

    alias :retweeted_sources :retweeted_statuses

    # Message#.introducer
    # 本当はreblogがあればreblogをreblogした最後のStatusを返す
    # reblogがなければselfを返す
    def introducer(world = nil)
      self
    end

    # 返信スレッド用
    def around(force_retrieve=false)
      if force_retrieve
        resp = Plugin::Mastodon::API.call!(:get, domain, '/api/v1/statuses/' + id + '/context')
        return [self] unless resp
        @around = [*resp[:ancestors].map { |record| Status.json2status(domain, record) },
                   self,
                   *resp[:descendants].map { |record| Status.json2status(domain, record) }]
      else
        @around || [self]
      end
    end

    # tootのリプライ先を再帰的に遡って、見つかった順に列挙する。
    # 最初に列挙する要素は常に _self_ で、ある要素は次の要素へのリプライとなっている。
    # ==== Args
    # [force_retrieve] サーバへの問い合わせを許可するフラグ
    # ==== Return
    # Enumerator :: リプライツリーを祖先方向に辿って列挙する (Plugin::Mastodon::Status)
    def ancestors(force_retrieve=false)
      if force_retrieve
        @ancestors ||= ancestors_force.freeze
      else
        [self, *replyto_source&.ancestors].freeze
      end
    end

    private def ancestors_force
      resp = Plugin::Mastodon::API.call!(:get, domain, '/api/v1/statuses/' + id + '/context')
      if resp
        [self, *resp[:ancestors].map { |record| Status.json2status(domain, record) }.reverse]
      else
        [self]
      end
    end

    # 返信表示用
    def has_receive_message?
      !!in_reply_to_id
    end

    def repliable?(counterpart=nil)
      true
    end

    # 返信表示用
    def replyto_source(force_retrieve=false)
      # TODO: サーバ+IDでStatusを保存するWeakStoreを使ってキャッシュしたいわね
      @replyto_source ||=
        force_retrieve ? replyto_source_force : nil
    end

    private def replyto_source_force
      unless domain
        # 何故かreplyviewerに渡されたStatusからdomainが消失することがあるので復元を試みる
        world, = Plugin.filtering(:mastodon_current, nil)
        if world
          # 見つかったworldでstatusを取得し、id, domain, in_reply_to_idを上書きする。
          status = Plugin::Mastodon::API.status_by_url!(world.domain, world.access_token, url)
          if status
            self[:id] = status[:id]
            self[:domain] = world.domain
            self[:in_reply_to_id] = status[:in_reply_to_id]
            if status[:reblog]
              self.reblog[:id] = status[:reblog][:id]
              self.reblog[:domain] = world.domain
              self.reblog[:in_reply_to_id] = status[:reblog][:in_reply_to_id]
            end
          end
        end
      end
      Plugin::Mastodon::API.status!(domain, in_reply_to_id)
        &.yield_self { |r| Status.json2status(domain, r.value) }
        &.tap { |parent| parent.add_child(self) }
    end

    # 返信表示用
    def replyto_source_d(force_retrieve=true)
      promise = Delayer::Deferred.new(true)
      Thread.new do
        result = replyto_source(force_retrieve)
        if result.is_a? Status
          promise.call(result)
        else
          promise.fail(result)
        end
      rescue Exception => e
        promise.fail(e)
      end
      promise
    end

    def retweet_source(force_retrieve=false)
      reblog
    end

    def retweet_source_d(force_retrieve=false)
      promise = Delayer::Deferred.new(true)
      Thread.new do
        if reblog.is_a? Status
          promise.call(reblog)
        else
          promise.fail(reblog)
        end
      rescue Exception => e
        promise.fail(e)
      end
      promise
    end

    def retweet_ancestors(force_retrieve=false)
      if reblog.is_a? Status
        [self, reblog]
      else
        [self]
      end
    end

    def rebloggable?(world = nil)
      !actual_status.shared?(world) && !['private', 'direct'].include?(actual_status.visibility)
    end

    # 最終更新日時を取得する
    def modified
      @value[:modified] ||= [created, *(@retweets || []).map{ |x| x.modified }].compact.max
    end
    # 最終更新日時を更新する
    def set_modified(time)
      if modified < time
        self[:modified] = time
        Plugin::call(:message_modified, self)
      end
      self
    end

    def post(message:, **kwrest)
      world, = Plugin.filtering(:world_current, nil)
      Plugin[:mastodon].compose(self, world, body: message, **kwrest)
    end
    deprecate :post, :none, 2018, 11

    def receive_user_idnames
      mentions.map(&:acct)
    end
  end
end
