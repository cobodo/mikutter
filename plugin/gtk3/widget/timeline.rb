# frozen_string_literal: true

require 'mui/gtk_postbox'

module Plugin::Gtk3
  # 投稿ボックスとスクロール可能のリストビューを備えたウィジェット
  class Timeline < Gtk::Grid
    class << self
      attr_accessor :current

      def update_rows(model)
        @instances.each do |instance|
          instance.bulk_add([model]) if instance.include?(model)
        end
      end

      def remove_rows(models)
        @instances.each do |instance|
          instance.bulk_remove(models)
        end
      end

      # 破棄されたTimelineを、更新の対象から外す
      def forget(timeline)
        @instances&.delete(timeline)
      end

      def miracle_painters_of(message)
        Enumerator.new do |yielder|
          @instances.each do |instance|
            detect = instance.find_miracle_painter_by_message(message)
            yielder << detect if detect
          end
        end
      end

      def new(*)
        instance = super
        (@instances ||= []).push(instance)
        @current ||= instance
        instance
      end
    end

    type_register

    attr_reader :postbox, :order, :imaginary

    def initialize(imaginary=nil)
      super()

      self.name = 'timeline'
      self.orientation = :vertical

      @uri_mp_dict = {} # { String (model uri) => MiraclePainter }
      @imaginary = imaginary
      @order = ->(m) { m.modified.to_i }
      @postbox = Gtk::Grid.new.tap do |grid|
        grid.orientation = :vertical
      end
      @listbox = Gtk::ListBox.new.tap do |listbox|
        listbox.selection_mode = :multiple
        listbox.activate_on_single_click = false
        listbox.set_sort_func do |a, b|
          @order.(b.model) <=> @order.(a.model)
        end
      end
      ssc(:destroy) do
        self.class.forget(self)
        # リストを破棄しても、行は破棄されずに残る。
        # 行がリストと一緒にGCに回収されると、GCの最中に行のシグナルのハンドラが呼ばれて、Rubyが異常終了する
        @listbox.children.each(&:destroy)
        @uri_mp_dict.clear
        @imaginary.destroy
      end

      add @postbox
      @scrolled_window = Gtk::ScrolledWindow.new.tap do |sw|
        sw.set_policy :never, :automatic
        sw.overlay_scrolling = false
        sw.expand = true
        sw.add @listbox
      end
      add @scrolled_window

      @anchors = []
      @scrolled_window.vadjustment.ssc(:value_changed) { remember_anchors }
      # 配置し直された後、描画される前に呼ばれる
      @listbox.ssc(:size_allocate) do
        restore_anchor
        remember_anchors
        false
      end
    end

    def order=(order)
      @order = order
      @listbox.invalidate_sort
    end

    def include?(message)
      @uri_mp_dict.has_key?(message.uri.to_s)
    end

    def active
      @imaginary.active!(true, true)

      if self.class.current && self.class.current != self && !self.class.current.destroyed?
        self.class.current.unselect_all
      end
      self.class.current = self
    end

    def keypress(keyname)
      Plugin::GUI.keypress keyname, @imaginary
    end

    def bulk_add(models)
      update_ordinal = false
      filtered_models = Plugin.filtering(:show_filter, [*models]).first
      filtered_models.each do |message_or_share|
        message = message_or_share.retweet_source || message_or_share
        mp = find_miracle_painter_by_message(message)
        if mp&.content_changed?(message)
          replace_row(mp, message)
        elsif mp
          update_ordinal |= @order.(mp.model) != @order.(message)
          mp.message = message
        else
          add_row(message)
        end
      end
      @listbox.invalidate_sort if update_ordinal
      overflow = @listbox.children[1000..]
      bulk_remove(overflow.map(&:message)) if overflow
    end

    def bulk_remove(messages)
      messages.map { |message|
        @uri_mp_dict.delete(message.uri.to_s)
      }.compact.each(&@listbox.method(:remove))
    end

    def clear
      raise NotImplementedError
    end

    def size
      @uri_mp_dict.size
    end

    def select_row(row)
      @listbox.select_row(row) unless selected_rows.include?(row)
    end

    def select_row_at_index(index)
      unselect_all
      @listbox.select_row @listbox.get_row_at_index index
    end

    def unselect_all
      selected_rows.each do |row|
        @listbox.unselect_row row
      end
    end

    def jump_to(direction)
      case direction
      when :top
        @listbox.adjustment.value = @listbox.adjustment.lower
        select_row_at_index(0)
      when :up
        @listbox.adjustment.value -= @listbox.adjustment.page_increment
      when :down
        @listbox.adjustment.value += @listbox.adjustment.page_increment
      end
    end

    def selected_rows
      @listbox.selected_rows
    end

    def popup_menu(event)
      menu = Gtk::Menu.new
      menu.attach_to_widget self

      ev, menus = Plugin::GUI::Command.get_menu_items @imaginary
      Gtk::ContextMenu.new(*menus).build!(self, ev, menu)

      menu.show_all
      menu.popup_at_pointer event

      # TODO: gtk3 参照を保持しておかないとGCされてしまう
      @menu = menu
    end

    def add_postbox(i_postbox)
      # ずっと表示される（投稿しても消えない）PostBoxの処理
      # 既にprocっぽいものが入っているときはそのままにしておく
      options = i_postbox.options.dup
      if options[:delegate_other] && !options[:delegate_other].respond_to?(:to_proc)
        i_timeline = i_postbox.ancestor_of(Plugin::GUI::Timeline)
        options[:delegate_other] = postbox_delegation_generator(i_timeline)
        options[:postboxstorage] = postbox
      end
      create_postbox(options)
    end

    def find_miracle_painter_by_message(message)
      @uri_mp_dict[message.uri.to_s]
    end

    # スクロールしている間、画面上の位置を変えないようにするメッセージ。
    # offsetは、表示されている範囲の上端から、メッセージの上端までの距離
    Anchor = Data.define(:uri, :order, :offset)
    private_constant :Anchor

    private

    # 今見えているメッセージの位置を覚える。一番上までスクロールしていれば、新しいメッセージが見えるように、何も覚えない。
    # 基準にするのは上端が見えている最初のメッセージで、それがなくなったら次のものを使う
    def remember_anchors
      adjustment = @scrolled_window.vadjustment
      # 行が増減してから配置し直されるまでの間に、GTKがスクロール位置を調整することがある。そのときの位置は覚えない
      return unless adjustment.upper.to_i == @listbox.allocated_height
      top = adjustment.value
      return @anchors = [] if top <= adjustment.lower
      cut, whole = visible_rows(top, top + adjustment.page_size).partition { |row| row.allocation.y < top }
      @anchors = [*whole, *cut].map do |row|
        Anchor.new(uri: row.model.uri.to_s, order: @order.(row.model), offset: row.allocation.y - top)
      end
    end

    # 覚えておいたメッセージが元の位置に表示されるように、スクロール位置を変える
    def restore_anchor
      @anchors.each do |anchor|
        row = @uri_mp_dict[anchor.uri]
        # 並び順が変わったメッセージは、離れた場所に移動しているかもしれない
        next unless row && @order.(row.model) == anchor.order
        position = row.allocation.y - anchor.offset
        adjustment = @scrolled_window.vadjustment
        adjustment.value = position unless adjustment.value == position
        break
      end
    end

    def visible_rows(top, bottom)
      row = @listbox.get_row_at_y(top.to_i)
      rows = []
      while row && row.allocation.y < bottom
        # まだ配置されていない行は飛ばす
        rows << row if row.allocation.y + row.allocated_height > top
        row = @listbox.get_row_at_index(row.index + 1)
      end
      rows
    end

    def add_row(message)
      row = MiraclePainter.new(message)
      row.show_all
      @listbox.add(row)
      @uri_mp_dict[message.uri.to_s] = row
    end

    # 本文や引用が変わると、行の高さやSubPartsも作り直しになるので、行ごと差し替える
    def replace_row(old, message)
      selected = old.selected?
      focused = old.focus?
      bulk_remove([old.model])
      add_row(message).tap do |row|
        row.unfolded = old.unfolded
        @listbox.select_row(row) if selected
        if focused
          # まだ配置されていない行にフォーカスすると先頭までスクロールしてしまうので、元の位置に戻す
          position = @scrolled_window.vadjustment.value
          row.grab_focus
          @scrolled_window.vadjustment.value = position
        end
      end
    end

    def create_postbox(options, &block)
      options = options.dup
      options[:before_post_hook] = ->(_this) {
        get_ancestor(Gtk::Window).set_focus(self) unless destroyed?
      }
      pb = Gtk::PostBox.new(**options).show_all
      postbox << pb
      pb.on_delete(&block) if block
      get_ancestor(Gtk::Window).set_focus(pb.post)
      pb
    end

    def postbox_delegation_generator(i_timeline)
      ->(params) { i_timeline.create_postbox(params) }
    end
  end
end
