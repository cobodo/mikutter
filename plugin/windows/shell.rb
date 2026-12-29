# frozen_string_literal: true

require 'fiddle/import'

module Plugin::Windows
  module Shell
    extend Fiddle::Importer
    dlload 'shell32.dll'
    extern 'void* ShellExecuteW(void*, void*, void*, void*, void*, int)'

    SW_SHOWNORMAL = 1
    MAX_ERROR_CODE = 32 # ShellExecuteの戻り値がこれ以下ならエラー

    # _url_ を _command_ で開く。 _command_ がnilなら、デフォルトブラウザで開く。開けなければ例外を投げる。
    # spawnだと、 _command_ がバッチファイルの場合にURLの&以降がコマンドとして実行されてしまうので使わない。
    # ShellExecuteはURLの代わりにプログラムを渡すと実行してしまうので、httpとhttps以外は受け付けない。
    # ==== Args
    # [url] 開くURL。空白や引用符は、パーセントエンコードされていること
    # [command] プログラムのパスか名前
    def self.open_url(url, command = nil)
      raise ArgumentError, "not a web url: #{url}" unless url.match?(%r{\Ahttps?://[^\s"]*\z}i)
      raise ArgumentError, 'command is empty' if command&.empty?
      if command
        execute(command, %("#{url}"))
      else
        execute(url)
      end
    end

    def self.execute(file, parameters = nil)
      result = ShellExecuteW(nil, wide('open'), wide(file), parameters && wide(parameters), nil, SW_SHOWNORMAL).to_i
      raise "ShellExecute failed (code #{result}): #{file}" if result <= MAX_ERROR_CODE
    end
    private_class_method :execute

    def self.wide(string)
      "#{string}\0".encode(Encoding::UTF_16LE)
    end
    private_class_method :wide
  end
end
