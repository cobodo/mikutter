# frozen_string_literal: true

require 'cgi'
require 'fiddle/import'

module Plugin::Windows
  # Windowsのトースト通知を出す。通知は、消えた後も通知センターに残る。
  # WinRTのAPIを、COMのインターフェイスとして直接呼び出す。
  module Notification
    module ComBase
      extend Fiddle::Importer
      dlload 'combase.dll'
      extern 'int RoInitialize(int)'
      extern 'int RoGetActivationFactory(void*, void*, void*)'
      extern 'int RoActivateInstance(void*, void*)'
      extern 'int WindowsCreateString(void*, int, void*)'
      extern 'int WindowsDeleteString(void*)'
    end

    module AdvApi32
      extend Fiddle::Importer
      dlload 'advapi32.dll'
      extern 'int RegSetKeyValueW(void*, void*, void*, int, void*, int)'
      extern 'int RegDeleteTreeW(void*, void*)'
    end

    # WindowsのAPIがエラーを返したときの例外
    class Error < StandardError; end

    # COMオブジェクトへの参照。releaseを呼ぶまで有効
    class ComObject
      def initialize(address)
        @address = address
      end

      def to_i
        @address
      end

      # 仮想関数テーブルの _index_ 番目の関数を呼び出す。引数は全てポインタとみなす
      def call(index, *args)
        table = Fiddle::Pointer.new(@address)[0, Fiddle::SIZEOF_VOIDP].unpack1('J')
        function = Fiddle::Pointer.new(table + index * Fiddle::SIZEOF_VOIDP)[0, Fiddle::SIZEOF_VOIDP].unpack1('J')
        Notification.check(
          Fiddle::Function.new(function, [Fiddle::TYPE_VOIDP] * (args.size + 1), Fiddle::TYPE_INT).call(@address, *args)
        )
      end

      # callと同じだが、最後の引数で受け取ったCOMオブジェクトをブロックに渡し、ブロックが終わったら解放する
      def fetch(index, *args, &)
        Notification.receive(->(out) { call(index, *args, out) }, &)
      end

      def query(iid, &)
        fetch(0, iid, &)
      end

      def release
        table = Fiddle::Pointer.new(@address)[0, Fiddle::SIZEOF_VOIDP].unpack1('J')
        function = Fiddle::Pointer.new(table + 2 * Fiddle::SIZEOF_VOIDP)[0, Fiddle::SIZEOF_VOIDP].unpack1('J')
        Fiddle::Function.new(function, [Fiddle::TYPE_VOIDP], Fiddle::TYPE_INT).call(@address)
      end
    end

    def self.guid(string)
      a, b, c, d, e = string.split('-')
      [a.hex, b.hex, c.hex, d + e].pack('L S S H16')
    end

    IID_TOAST_MANAGER = guid('50AC103F-D235-4598-BBEF-98FE4D1A3AD4') # IToastNotificationManagerStatics
    IID_TOAST_FACTORY = guid('04124B20-82C6-4229-B109-FD9ED4662B53') # IToastNotificationFactory
    IID_XML_DOCUMENT = guid('F7F3A506-1E87-42D6-BCFB-B8C809FA5494') # IXmlDocument
    IID_XML_DOCUMENT_IO = guid('6CD0E74E-EE65-4489-9EBF-CA43E87BA637') # IXmlDocumentIO

    # 仮想関数テーブルでの位置。0から5までは、IUnknownとIInspectableの関数
    CREATE_TOAST_NOTIFIER_WITH_ID = 7 # IToastNotificationManagerStatics
    CREATE_TOAST_NOTIFICATION = 6 # IToastNotificationFactory
    SHOW = 6 # IToastNotifier
    LOAD_XML = 6 # IXmlDocumentIO

    HKEY_CURRENT_USER = 0xffffffff80000001
    REG_SZ = 1
    ERROR_FILE_NOT_FOUND = 2

    # アプリの登録先。この下に、アプリを識別する文字列のキーを作る
    REGISTRATION_KEY = 'Software\\Classes\\AppUserModelId'
    # アプリごとの通知の設定。通知を出すとWindowsが作る
    SETTINGS_KEY = 'Software\\Microsoft\\Windows\\CurrentVersion\\Notifications\\Settings'

    # 通知には4行までしか表示されないので、これより長い文字列は渡さない
    MAX_LENGTH = 500
    # 表示時間は2種類しか選べない。設定がこの秒数以上なら長いほうにする
    LONG_DURATION = 25

    # アイコンの大きさ(px)
    ICON_SIZE = 96

    XML_INVALID_CHARS = /[^\t\n\r\u{20}-\u{D7FF}\u{E000}-\u{FFFD}\u{10000}-\u{10FFFF}]/

    class << self
      # 通知に表示されるアプリ名とアイコンを、レジストリに登録する。登録されていないアプリの通知は表示されない
      # ==== Args
      # [id] アプリを識別する文字列。showにも同じものを渡す
      # [name] アプリ名
      # [icon] アイコンのファイルパス
      def register(id, name:, icon:)
        key = "#{REGISTRATION_KEY}\\#{id}"
        { 'DisplayName' => name, 'IconUri' => icon.tr('/', '\\') }.each do |value_name, value|
          data = wide(value)
          code = AdvApi32.RegSetKeyValueW(HKEY_CURRENT_USER, wide(key), wide(value_name), REG_SZ, data, data.bytesize)
          raise Error, "RegSetKeyValue failed (code #{code})" unless code == 0
        end
      end

      # registerで登録した内容と、Windowsが作ったこのアプリの通知の設定を、レジストリから消す
      def unregister(id)
        raise ArgumentError, 'id is empty' if id.empty? # 他のアプリの登録まで消えてしまう
        [REGISTRATION_KEY, SETTINGS_KEY].each do |parent|
          code = AdvApi32.RegDeleteTreeW(HKEY_CURRENT_USER, wide("#{parent}\\#{id}"))
          raise Error, "RegDeleteTree failed (code #{code})" unless [0, ERROR_FILE_NOT_FOUND].include?(code)
        end
      end

      # 通知を表示する
      # ==== Args
      # [id] registerで登録した、アプリを識別する文字列
      # [title] 見出し
      # [body] 本文
      # [icon] アイコンのファイルパス。nilなら表示しない
      # [seconds] 表示する秒数の目安
      def show(id, title, body, icon: nil, seconds: 0)
        ComBase.RoInitialize(0) # 初期化済みならエラーになるが、問題ない
        activate('Windows.Data.Xml.Dom.XmlDocument') do |document|
          document.query(IID_XML_DOCUMENT_IO) do |io|
            hstring(toast_xml(title, body, icon:, seconds:)) { |xml| io.call(LOAD_XML, xml) }
          end
          document.query(IID_XML_DOCUMENT) do |xml|
            factory('Windows.UI.Notifications.ToastNotification', IID_TOAST_FACTORY) do |toast_factory|
              toast_factory.fetch(CREATE_TOAST_NOTIFICATION, xml.to_i) do |toast|
                notifier(id) { |n| n.call(SHOW, toast.to_i) }
              end
            end
          end
        end
      end

      # 投稿の内容など、外部から来た文字列は全てここでエスケープする
      def toast_xml(title, body, icon: nil, seconds: 0)
        image = %(<image placement="appLogoOverride" src="#{escape(file_uri(icon))}"/>) if icon
        <<~XML
          <toast duration="#{seconds >= LONG_DURATION ? 'long' : 'short'}">
            <visual>
              <binding template="ToastGeneric">
                <text>#{escape(title)}</text>
                <text>#{escape(body)}</text>
                #{image}
              </binding>
            </visual>
            <audio silent="true"/>
          </toast>
        XML
      end

      # :nodoc:
      def check(hresult)
        raise Error, format('HRESULT 0x%08X', hresult & 0xffffffff) if hresult < 0
        hresult
      end

      # :nodoc:
      def receive(function)
        out = "\0".b * Fiddle::SIZEOF_VOIDP
        check(function.call(out))
        object = ComObject.new(out.unpack1('J'))
        begin
          yield object
        ensure
          object.release
        end
      end

      private

      def notifier(id, &)
        factory('Windows.UI.Notifications.ToastNotificationManager', IID_TOAST_MANAGER) do |manager|
          hstring(id) { |app_id| manager.fetch(CREATE_TOAST_NOTIFIER_WITH_ID, app_id, &) }
        end
      end

      def factory(class_name, iid, &)
        hstring(class_name) do |name|
          receive(->(out) { ComBase.RoGetActivationFactory(name, iid, out) }, &)
        end
      end

      def activate(class_name, &)
        hstring(class_name) do |name|
          receive(->(out) { ComBase.RoActivateInstance(name, out) }, &)
        end
      end

      # WinRTの文字列を作ってブロックに渡し、ブロックが終わったら解放する
      def hstring(string)
        data = wide(string)
        out = "\0".b * Fiddle::SIZEOF_VOIDP
        check(ComBase.WindowsCreateString(data, data.bytesize / 2 - 1, out))
        handle = out.unpack1('J')
        begin
          yield handle
        ensure
          ComBase.WindowsDeleteString(handle)
        end
      end

      def escape(string)
        CGI.escapeHTML(string.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).scrub.gsub(XML_INVALID_CHARS, '')[0, MAX_LENGTH])
      end

      def file_uri(path)
        Addressable::URI.new(scheme: 'file', host: '', path: "/#{path.tr('\\', '/')}").normalize.to_s
      end

      def wide(string)
        "#{string}\0".encode(Encoding::UTF_16LE).b
      end
    end
  end
end
