# -*- coding: utf-8 -*-
require 'mui/gtk_extension'
require 'mui/gtk_contextmenu'
require 'plugin'
require 'miku/miku'

require 'gtk3'
require 'uri'

class Gtk::IntelligentTextview < Gtk::TextView
  type_register

  extend Gem::Deprecate

  attr_accessor :fonts
  attr_writer :style_generator
  alias :get_background= :style_generator=
  deprecate :get_background=, "style_generator=", 2017, 02

  @@linkrule = MIKU::Cons.list([URI.regexp(['http','https']),
                                lambda{ |u, clicked| self.openurl(u) },
                                lambda{ |u, clicked|
                                  Gtk::ContextMenu.new(['リンクのURLをコピー', ret_nth, lambda{ |opt, w| Gtk::Clipboard.copy(u) }],
                                                       ['開く', ret_nth, lambda{ |opt, w| self.openurl(u) }]).
                                  popup(clicked, true)}])
  @@widgetrule = []

  def self.addlinkrule(reg, leftclick, rightclick=nil)
    @@linkrule = MIKU::Cons.new([reg, leftclick, rightclick].freeze, @@linkrule).freeze end

  def self.addwidgetrule(reg, widget = nil, &block)
    @@widgetrule = @@widgetrule.unshift([reg, (widget || block)]) end

  # URLを開く
  def self.openurl(url)
    Plugin.call(:open, url)
    false end

  def initialize(msg = nil, default_fonts = {}, *rest, style: nil)
    super(*rest)
    @fonts = default_fonts
    @style_generator = style
    self.editable = false
    self.cursor_visible = false
    self.wrap_mode = :char
    gen_body(msg) if msg
    style_context.add_class('intelligentTextView')
    Gtk::CssProvider.new.tap do |provider|
      provider.load_from_data(<<~CSS)
        .intelligentTextView, .intelligentTextView > text {
          background-color: transparent;
        }
      CSS
      style_context.add_provider(provider, Gtk::StyleProvider::PRIORITY_APPLICATION)
    end
  end

  # このウィジェットの背景色を返す
  # ==== Return
  # Gtk::Style
  def style_generator
    if @style_generator.respond_to? :to_proc
      @style_generator.to_proc.call
    elsif @style_generator
      @style_generator
    end
  end
  alias :get_background :style_generator
  deprecate :get_background, "style_generator", 2017, 02

  # override virtual function Gtk::Widget.get_preferred_width
  # Gtk::TextViewは、表示中の最も長い行の幅を最小幅とするので、一度広がると縮まず、ウィンドウまで広げてしまう。
  # 文字単位で折り返せるので、最小幅は要求しない。
  # ==== Return
  # [Array<Integer>] 最小幅と自然な幅
  def virtual_do_get_preferred_width
    natural, = create_pango_layout(buffer.text).pixel_size
    [1, [natural + left_margin + right_margin, 1].max]
  end

  # TODO プライベートにする
  def set_cursor(textview, cursor)
    # 同じカーソルを文字列とシンボルの両方で指定すると例外が発生することがあるので、文字列に統一する
    textview.get_window(:text).set_cursor(Gdk::Cursor.new(cursor.to_s))
  end

  def bg_modifier(color = style_generator)
    if color.is_a? Gtk::Style
      warn 'Gtk::IntelligentTextview#bg_modifier(Gtk::Style) is deprecated.'
      color = color.to_style_provider
    end
    if color.is_a? Gtk::StyleProvider
      style_context.remove_provider(@style_provider) if @style_provider
      style_context.add_provider(color, Gtk::StyleProvider::PRIORITY_APPLICATION)
      @style_provider = color
    elsif color && get_window(:text).respond_to?(:background=)
      get_window(:text).background = color
    end
    queue_draw
  end

  # 新しいテキスト _msg_ に内容を差し替える。
  # ==== Args
  # [msg] 表示する文字列
  # ==== Return
  # self
  def rewind(msg)
    set_buffer(Gtk::TextBuffer.new)
    gen_body(msg)
  end

  private

  def fonts2tags(fonts)
    tags = Hash.new
    tags['font'] = font_name(fonts) if fonts.has_key?('font')
    if fonts.has_key?('foreground')
      tags['foreground_gdk'] = Gdk::Color.new(*UserConfig[fonts['foreground']]) end
    tags
  end

  def font_name(fonts)
    Pango::FontDescription.with_fallback(UserConfig[fonts['font']]).to_s
  end

  def gen_body(msg, fonts={})
    tag_shell = buffer.create_tag('shell', fonts2tags(fonts))
    case msg
    when String
      type_strict fonts => Hash
      tags = fonts2tags(fonts)
      buffer.insert(buffer.start_iter, msg, { tags: %w[shell] })
      apply_links
      apply_inner_widget
    when Enumerable # score
      pos = buffer.end_iter
      msg.each_with_index do |note, index|
        case
        when UserConfig[:miraclepainter_expand_custom_emoji] && note.respond_to?(:inline_photo)
          photo = note.inline_photo
          font_size = (tag_shell.font_desc.forecast_font_size * Gdk::MarkupGenerator.scale_of(note)).round
          start = pos.offset
          pixbuf = photo.load_pixbuf(width: Gdk::EmojiShape.box_width(font_size), height: font_size) do |loaded_pixbuf|
            unless buffer.destroyed?
              insertion_start = buffer.get_iter_at(offset: start)
              buffer.delete(insertion_start, buffer.get_iter_at(offset: start+1))
              buffer.insert(insertion_start, loaded_pixbuf)
              apply_open_tag(note, index, start, start + 1)
            end
          end
          buffer.insert(pos, pixbuf)
          apply_open_tag(note, index, start, start + 1)
        when clickable?(note)
          start = pos.offset
          buffer.insert(pos, note.description)
          apply_open_tag(note, index, start, pos.offset)
          decoration_tags(note).each { |tag| buffer.apply_tag(tag, buffer.get_iter_at(offset: start), pos) }
        else
          buffer.insert(pos, note.description, { tags: ['shell', *decoration_tags(note)] })
        end
      end
    end
    set_events(tag_shell)
    self
  end

  # _note_ を開くことができるなら、 _first_ 文字目から _last_ 文字目の前までをクリックしたときに開くようにする
  def apply_open_tag(note, index, first, last)
    return unless clickable?(note)
    tagname = "tag#{index}"
    create_tag_ifnecessary(tagname, buffer,
                           ->(_tagname, _textview){
                             Plugin.call(:open, note)
                           }, nil)
    buffer.apply_tag(tagname, buffer.get_iter_at(offset: first), buffer.get_iter_at(offset: last))
  end

  DECORATION_TAGS = {
    'bold' => { 'weight' => Pango::Weight::BOLD },
    'italic' => { 'style' => Pango::Style::ITALIC },
    'underline' => { 'underline' => Pango::Underline::SINGLE },
    'strike' => { 'strikethrough' => true },
  }.freeze

  # _note_ のdecorationsに対応するTextTagの名前を返す。TextTagがなければ作る
  def decoration_tags(note)
    return [] unless note.respond_to?(:decorations)
    [*note.decorations, *Gdk::MarkupGenerator.readable_background(note, theme_background)].filter_map do |decoration|
      name = "decoration-#{decoration}"
      next name if buffer.tag_table.lookup(name)
      properties = decoration_properties(decoration, note) or next
      buffer.create_tag(name, properties)
      name
    end
  end

  # このウィジェットの後ろに見える背景色。背景は透明なので、GTKのテーマの色を返す
  # ==== Return
  # [Array<Float>] 赤、緑、青（0.0..1.0）
  def theme_background
    found, color = style_context.lookup_color('theme_bg_color')
    found ? [color.red, color.green, color.blue] : [1.0, 1.0, 1.0]
  end

  # ==== Return
  # [Hash] decorationに対応する、TextTagのプロパティ
  # [nil] 対応していない装飾
  def decoration_properties(decoration, note)
    name, value = decoration.split(':', 2)
    case name
    when 'code' then { 'family' => Gdk::MarkupGenerator.font_family('monospace') }
    when 'font' then { 'family' => Gdk::MarkupGenerator.font_family(value) }
    when 'scale' then { 'scale' => Gdk::MarkupGenerator.scale_of(note) }
    when 'color' then { 'foreground' => value } if Gdk::MarkupGenerator.rgb(value)
    when 'background' then { 'background' => value } if Gdk::MarkupGenerator.rgb(value)
    else DECORATION_TAGS[name]
    end
  end

  def set_events(tag_shell)
    self.signal_connect('realize'){ bg_modifier }
    self.signal_connect('visibility-notify-event'){
      if fonts['font'] and tag_shell.font != font_name(fonts)
        tag_shell.font = font_name(fonts) end
      if fonts['foreground'] and tag_shell.foreground_gdk.to_s != UserConfig[fonts['foreground']]
        tag_shell.foreground_gdk = Gdk::Color.new(*UserConfig[fonts['foreground']]) end
      false }
    self.signal_connect('event'){
      set_cursor(self, :xterm)
      false }
  end

  def create_tag_ifnecessary(tagname, buffer, leftclick, rightclick)
    existing = buffer.tag_table.lookup(tagname)
    return existing if existing
    tag = buffer.create_tag(tagname, "underline" => Pango::Underline::SINGLE)
    tag.signal_connect('event'){ |this, textview, event, iter|
      result = false
      if(event.is_a?(Gdk::EventButton)) and
          (event.event_type == Gdk::Event::BUTTON_RELEASE) and
          not(textview.buffer.selection_bounds)
        if (event.button == 1 and leftclick)
          leftclick.call(tagname, textview)
        elsif(event.button == 3 and rightclick)
          rightclick.call(tagname, textview)
          result = true end
      elsif(event.is_a?(Gdk::EventMotion))
        set_cursor(textview, :hand2)
      end
      result }
    tag end

  def apply_links
    @@linkrule.each{ |param|
      reg, left, right = param
      buffer.text.scan(reg) {
        match = Regexp.last_match
        index = buffer.text[0, match.begin(0)].size
        body = match.to_s.freeze
        create_tag_ifnecessary(body, buffer, left, right) if not buffer.tag_table.lookup(body)
        range = buffer.get_range(index, body.size)
        buffer.apply_tag(body, *range)
      } } end

  def apply_inner_widget
    offset = 0
    @@widgetrule.each{ |param|
      reg, widget_generator = param
      buffer.text.scan(reg) { |match|
        match = Regexp.last_match
        index = [buffer.text.size, match.begin(0)].min
        body = match.to_s.freeze
        range = buffer.get_range(index, body.size + offset)
        widget = widget_generator.call(body)
        if widget
          self.add_child_at_anchor(widget, buffer.create_child_anchor(range[1]))
          offset += 1 end } } end

  def clickable?(model)
    has_model_intent = Plugin.collect(:intent_select_by_model_slug, model.class.slug, Pluggaloid::COLLECT).first
    return true if has_model_intent
    Plugin.collect(:model_of_uri, model.uri).any? do |model_slug|
      Plugin.collect(:intent_select_by_model_slug, model_slug, Pluggaloid::COLLECT).first
    end
  end
end
