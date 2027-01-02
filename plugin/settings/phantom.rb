 # -*- coding: utf-8 -*-

module Plugin::Settings
  DSL_METHODS = [
    :label,
    :settings,
    :create_inner_setting,
    :multitext,
    :fileselect,
    :photoselect,
    :commandselect,
    :font,
    :fontfamily,
    :select,
    :dirselect,
    :inputpass,
    :multi,
    :about,
    :listview,
    :fontcolor,
    :multiselect,
    :adjustment,
    :keybind,
    :color,
    :link,
    :input,
    :boolean
  ]

  # Setting DSLの、作った部品を設定画面に置くメソッド
  PLACE_METHODS = [
    :add,
    :attach,
    :attach_next_to,
    :native,
    :<<
  ]

  # Setting DSLの、入れ子になったsettingsだけを抜き出すためのクラス。
  class Phantom
    attr_reader :title, :plugin, :dsl_procedure

    def initialize(title:, plugin:, &block)
      raise ArgumentError, 'Block requred.' unless block
      @title = -title
      @plugin = plugin
      @dsl_procedure = block
      @children = nil
    end

    def children
      return @children if @children
      @children = []
      instance_eval(&@dsl_procedure)
      @children.freeze
    rescue
      @children = [].freeze
    end

    DSL_METHODS.each do |name|
      define_method(name) do |*|
        MOCK
      end
    end

    # Phantomには部品を置く場所が無いので、ここで設定ブロックの実行を打ち切る。
    # 渡された部品は画面に出ることが無く、放っておくと後始末がされないので、破棄しておく
    PLACE_METHODS.each do |name|
      define_method(name) do |widget, *|
        widget.destroy if widget.respond_to?(:destroy)
        raise NoMethodError, "`#{name}' is not available in #{self.class}"
      end
    end

    def settings(name, &block)
      @children << Phantom.new(
        title: name,
        plugin: @plugin,
        &block
      )
      nil
    end

    def method_missing(name, *rest, &block)
      case name.to_sym
      when *DSL_METHODS
        MOCK
      else
        @plugin.__send__(name, *rest, &block)
      end
    end

    class Mock
      def method_missing(name, *rest, **kwrest, &block)
        MOCK
      end
    end

    MOCK = Mock.new

  end

end
