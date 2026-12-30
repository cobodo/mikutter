require_relative 'html'

module Plugin::Mastodon::Parser
  # 引用に対応していないクライアントのためにサーバが本文に付ける、引用元へのリンクを取り除く
  def self.strip_quote_inline(html)
    html.gsub(%r!<p class="quote-inline">.*?</p>!m, '')
  end

  def self.dictate_score(html, mentions: [], emojis: [], media_attachments: [], poll: nil)
    score = []
    appeared_urls = Set.new

    Plugin::Mastodon::HTML.parse(html).each do |segment|
      # カスタム絵文字を含む場合は、絵文字の表示を優先してルビにしない
      if segment.ruby && emojis.none? { |emoji| segment.text.include?(":#{emoji.shortcode}:") }
        base, annotation = segment.ruby
        score << Plugin::Score::RubyNote.new(base:, annotation:, decorations: segment.decorations)
        next
      end

      unless segment.link
        score << Plugin::Score::TextNote.new(description: segment.text, decorations: segment.decorations)
        next
      end

      url = Diva::URI.new(segment.link['href'])
      if segment.text[0] == '#' || (score.last.to_s[-1] == '#')
        score << Plugin::Mastodon::Tag.new(name: segment.text.sub(/\A#/, ''))
      else
        account = nil
        if mentions.any? { |mention| mention.url == url }
          mention = mentions.lazy.select { |mention| mention.url == url }.first
          acct = Plugin::Mastodon::Account.regularize_acct_by_domain(mention.url.host, mention.acct)
          account = Plugin::Mastodon::Account.findbyacct(acct)
        end
        if account
          score << account
        else
          attrs = segment.link.except('href').to_h do |name, value|
            [name.to_sym, %w[class rel].include?(name) ? value.split(' ') : value]
          end
          score << Plugin::Score::HyperLinkNote.new(
            description: segment.text,
            uri: url,
            decorations: segment.decorations,
            mastodon_link_attr: attrs
          )
        end
      end
      appeared_urls << url
    end

    # 添付ファイル用のwork around
    # TODO: mikutter本体側が添付ファイル用のNoteを用意したらそちらに移行する
    media_attachments.reject { |a|
      appeared_urls.include?(a.url.to_s) || appeared_urls.include?(a.text_url.to_s)
    }.each do |attachment|
      url = attachment.url
      score <<
        Plugin::Score::TextNote.new(description: "\n") <<
        Plugin::Score::HyperLinkNote.new(
          description: attachment.text_url || url,
          uri: url,
          reference: Plugin.collect(:photo_filter, url).first
        )
    end

    if poll
      y = []
      poll.options.each do |opt|
        y << '○ %{title}' % {title: opt.title}
      end
      y << '%{count}票' % {count: poll.votes_count}
      if poll.expires_at
        y << '%{expire}に終了' % {expire: poll.expires_at.strftime("%Y-%m-%d %H:%M:%S")}
      end
      score << Plugin::Score::TextNote.new(description: "\n" + y.join("\n"))
    end

    description = score.inject('') do |acc, note|
      desc = note.is_a?(Plugin::Score::HyperLinkNote) ? note.uri.to_s : note.description
      acc + desc
    end

    score = score.flat_map do |note|
      case note
      when Plugin::Score::TextNote, Plugin::Score::HyperLinkNote
        emoji_score = Enumerator.new{|y|
          dictate_emoji(note.description, emojis, y, decorations: note.decorations)
        }.first
        next [note] unless emoji_score
        note.is_a?(Plugin::Score::HyperLinkNote) ? link_score(note, emoji_score) : emoji_score
      else
        [note]
      end
    end

    [description, score]
  end

  # _link_ の文字列を分割した _score_ を、どこを選んでも _link_ と同じものが開くようにする
  def self.link_score(link, score)
    score.map do |note|
      if note.is_a?(Plugin::Score::TextNote)
        Plugin::Score::HyperLinkNote.new(**link.to_h, description: note.description, mastodon_link_attr: link[:mastodon_link_attr])
      else
        Plugin::Score::HyperLinkEmojiNote.new(emoji: note, uri: link.uri, reference: link.reference)
      end
    end
  end

  # 与えられたテキスト断片に対し、emojisでEmojiを置換するscoreを返します。
  def self.dictate_emoji(text, emojis, yielder, decorations: nil)
    score = emojis.inject(Array(text)){ |fragments, emoji|
      shortcode = ":#{emoji.shortcode}:"
      fragments.flat_map{|fragment|
        if fragment.is_a?(String)
          fragment.split(shortcode, -1).flat_map { |str| [str, emoji] }[0...-1].reject { |chunk| chunk == '' }
        else
          [fragment]
        end
      }
    }.map{|chunk|
      if chunk.is_a?(String)
        Plugin::Score::TextNote.new(description: chunk, decorations:)
      else
        chunk
      end
    }

    if (score.size > 1 || score.size == 1 && !score[0].is_a?(Plugin::Score::TextNote))
      yielder << score
    end
  end
end
