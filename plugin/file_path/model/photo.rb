# frozen_string_literal: true

module Plugin::FilePath
  # ローカルファイルシステム上の画像。
  # Plugin::Photo::Photo のoriginalとして使う。
  class Photo < Plugin::Photo::InnerPhoto
    def path
      Plugin.filtering(:file_uri_to_path, uri, nil)[1] || uri.path
    end

    def pixbuf(width:, height:)
      pixbuf_cache[[width, height].hash] ||
        pixbuf_cache_set(GdkPixbuf::Pixbuf.new(file: path, width: width, height: height), width: width, height: height)
    end

    private

    def download_routine
      File.open(path, 'rb', &method(:download_mainloop))
    rescue EOFError
      true
    end
  end
end
