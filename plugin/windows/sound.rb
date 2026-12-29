# frozen_string_literal: true

require 'fiddle/import'

module Plugin::Windows
  # MCI（winmm.dll）を使って、音声ファイルを再生する
  module Sound
    extend Fiddle::Importer
    dlload 'winmm.dll'
    extern 'int mciSendStringW(void*, void*, int, void*)'
    extern 'int mciGetErrorStringW(int, void*, int)'

    ERROR_LENGTH = 256

    # _path_ の再生を始める。再生が終わるのを待たずに戻る。
    # ==== Args
    # [path] 音声ファイルのパス
    # ==== Return
    # [Thread] 再生が終わると終了するThread
    def self.play(path)
      # デバイスは、開いたスレッドからしか操作できない
      Thread.new do
        name = "mikutter#{Thread.current.object_id}"
        # typeを省略すると、長いパスのファイルを開けない
        send_command(%(open "#{path.tr('/', '\\')}" type mpegvideo alias #{name}))
        begin
          send_command("play #{name} wait")
        ensure
          send_command("close #{name}")
        end
      rescue => err
        error "#{path}: #{err}"
      end
    end

    def self.send_command(command)
      code = mciSendStringW(wide(command), nil, 0, nil)
      return if code == 0
      message = "\0".encode(Encoding::UTF_16LE) * ERROR_LENGTH
      mciGetErrorStringW(code, message, ERROR_LENGTH)
      raise "MCI error #{code}: #{message.encode(Encoding::UTF_8).delete("\0")}"
    end
    private_class_method :send_command

    def self.wide(string)
      "#{string}\0".encode(Encoding::UTF_16LE)
    end
    private_class_method :wide
  end
end
