# frozen_string_literal: true

require 'cgi' # unescapeHTML

module Plugin::Mastodon
  # MastodonのAPIが返すHTMLを、装飾の情報が付いた文字列の並びに変換する。
  # 対応するタグは https://docs.joinmastodon.org/spec/activitypub/#sanitization を参照。
  # それ以外のタグは無視して、内容の文字列だけを取り出す。
  class HTML
    # [text] 文字列（文字参照は展開済み）
    # [decorations] 適用する装飾の配列。種類は Plugin::Score::TextNote を参照
    # [link] リンクならaタグの属性、そうでなければnil
    Segment = Struct.new(:text, :decorations, :link)

    TOKEN = %r{<!--.*?-->|<(?<close>/)?(?<name>[a-z][a-z0-9]*)(?<attrs>(?:[^>"']|"[^"]*"|'[^']*')*)>}mi
    ATTRIBUTE = /([^\s=\/"']+)\s*=\s*(?:"([^"]*)"|'([^']*)')/

    DECORATIONS = {
      'strong' => 'bold', 'b' => 'bold',
      'h1' => 'bold', 'h2' => 'bold', 'h3' => 'bold', 'h4' => 'bold', 'h5' => 'bold', 'h6' => 'bold',
      'em' => 'italic', 'i' => 'italic',
      'u' => 'underline',
      'del' => 'strike', 's' => 'strike',
      'code' => 'code', 'pre' => 'code',
      'blockquote' => 'quote',
    }.freeze
    LISTS = %w[ul ol].freeze
    BLOCKS = %w[p pre blockquote ul ol h1 h2 h3 h4 h5 h6].freeze
    INDENT = '  '

    Element = Struct.new(:name, :decoration, :hidden, :ellipsis, :link, :ordered, :number, :step)

    # ==== Args
    # [html] String
    # ==== Return
    # [Array<Segment>] 先頭から順番に並べたもの。隣り合うSegmentの装飾とリンクは異なる
    def self.parse(html)
      new.parse(html)
    end

    def initialize
      @segments = []
      @stack = []
      @breaks = 0           # 次に文字を出力するまでに必要な改行の数
      @trailing_breaks = 0  # 出力の末尾にある改行の数
      @line_start = true
      @marker = nil         # 次の行頭に付ける、リストの記号
    end

    def parse(html)
      pos = 0
      while (m = TOKEN.match(html, pos))
        text(html[pos...m.begin(0)])
        if m[:close]
          close_tag(m[:name].downcase)
        elsif m[:name]
          open_tag(m[:name].downcase, attributes(m[:attrs]))
        end
        pos = m.end(0)
      end
      text(html[pos..])
      @segments
    end

    private

    def attributes(source)
      source.scan(ATTRIBUTE).to_h do |name, double_quoted, single_quoted|
        [name.downcase, CGI.unescapeHTML(double_quoted || single_quoted)]
      end
    end

    def open_tag(name, attrs)
      return line_break if name == 'br'
      element = Element.new(name, DECORATIONS[name])
      case name
      when 'span'
        classes = attrs['class'].to_s.split
        element.hidden = classes.include?('invisible')
        element.ellipsis = classes.include?('ellipsis')
      when 'rp'
        element.hidden = true
      when 'rt'
        write('（')
      when 'a'
        element.link = attrs if attrs['href']
      when 'ol'
        element.ordered = true
        element.step = attrs.key?('reversed') ? -1 : 1
        element.number = (attrs['start'] || 1).to_i
      when 'li'
        open_list_item(attrs)
      end
      require_block_margin(name)
      @stack << element
    end

    def close_tag(name)
      index = @stack.rindex { |element| element.name == name }
      return unless index
      write('...') if @stack[index].ellipsis
      write('）') if name == 'rt'
      @stack.slice!(index..)
      @marker = nil if name == 'li'
      require_block_margin(name)
    end

    def open_list_item(attrs)
      require_breaks(1)
      list = @stack.reverse_each.find { |element| LISTS.include?(element.name) }
      if list&.ordered
        list.number = attrs['value'].to_i if attrs['value']
        @marker = "#{list.number}. "
        list.number += list.step
      else
        @marker = '• '
      end
    end

    def require_block_margin(name)
      return unless BLOCKS.include?(name)
      require_breaks(@stack.any? { |element| element.name == 'li' } ? 1 : 2)
    end

    def require_breaks(count)
      @breaks = [@breaks, count].max
    end

    def line_break
      return if hidden?
      flush_breaks
      append("\n", nil)
    end

    # 必要な改行を出力する。まだ何も出力していなければ、改行は不要
    def flush_breaks
      (@breaks - @trailing_breaks).times { append("\n", nil) } unless @segments.empty?
      @breaks = 0
    end

    def text(source)
      return if source.empty? || hidden?
      # タグの間を読みやすくするための改行は、内容ではない
      if @breaks > 0 || LISTS.include?(@stack.last&.name)
        source = preformatted? ? source.sub(/\A\r?\n/, '') : source.sub(/\A[ \t]*(?:\r?\n\s*|\z)/, '')
      end
      write(CGI.unescapeHTML(source.gsub('&apos;', "'").gsub('&nbsp;', "\u00A0")))
    end

    def write(string)
      return if string.empty? || hidden?
      flush_breaks
      link = @stack.reverse_each.find(&:link)&.link
      string.each_line do |line|
        append(line_prefix, nil) if @line_start && line != "\n"
        append(line, link)
      end
    end

    # 引用やリストの中で、行頭に付ける文字列
    def line_prefix
      quote = '> ' * @stack.count { |element| element.name == 'blockquote' }
      depth = @stack.count { |element| element.name == 'li' }
      indent = @marker ? INDENT * (depth - 1).clamp(0..) + @marker : INDENT * depth
      @marker = nil
      quote + indent
    end

    def append(string, link)
      return if string.empty?
      last = @segments.last
      decorations = @stack.filter_map(&:decoration).uniq.sort
      if last && (link ? last.link.equal?(link) : !last.link && last.decorations == decorations)
        last.text += string
      else
        @segments << Segment.new(string, decorations, link)
      end
      breaks = string[/\n*\z/].size
      @trailing_breaks = breaks == string.size ? @trailing_breaks + breaks : breaks
      @line_start = breaks > 0
    end

    def hidden?
      @stack.any?(&:hidden)
    end

    def preformatted?
      @stack.any? { |element| element.name == 'pre' }
    end
  end
end
