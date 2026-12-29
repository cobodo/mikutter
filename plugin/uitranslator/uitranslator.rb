# -*- coding: utf-8 -*-

require "gettext"

# Windowsでは、LANG等の環境変数がなければGetThreadLocaleで言語が判定される。
# これはコンソールのコードページに影響され、UTF-8（65001）だと日本語環境でも英語になるので、
# 代わりにWindowsの表示言語を使う。環境変数がある場合はそちらが優先される。
if Locale.driver_module.name == 'Locale::Driver::Win32'
  require 'fiddle/import'

  module Plugin::UITranslate
    module Kernel32
      extend Fiddle::Importer
      dlload 'kernel32.dll'
      extern 'unsigned short GetUserDefaultUILanguage()'
    end
  end

  Locale.driver_module.set_thread_locale_id(Plugin::UITranslate::Kernel32.GetUserDefaultUILanguage)

  # 環境変数で文字コードが指定されていないと、訳文がCP932等で返ってくる
  GetText::TextDomainManager.output_charset = 'UTF-8'
end

# 原文（msgid）が日本語なので、訳がない場合に英語ではなく原文を表示させる
Locale.default = "ja"

module Plugin::UITranslate
  LocaleDirectory = File.join(CHIConfig::CACHE, "uitranslator", "locale").freeze
  PODirectoryPrefix = 'po'.freeze
  LanguageMatcher = %r<#{PODirectoryPrefix}#{File::SEPARATOR}(\w+)#{File::SEPARATOR}.+?\.po\Z>.freeze
  LanguageFileInfo = Data.define(:po, :mo)
end

Plugin.create :uitranslator do
  FileUtils.mkdir_p Plugin::UITranslate::LocaleDirectory
end

class Plugin
  include GetText

  alias __spec_uitranslate__ spec=
  def spec=(spec)
	__spec_uitranslate__(spec)

    po_root = File.join spec[:path], Plugin::UITranslate::PODirectoryPrefix
    if FileTest.exist?(po_root)
      Dir.glob(File.join(po_root, '*/*.po'.freeze)).map{|po_path|
        lang = po_path.match(Plugin::UITranslate::LanguageMatcher)[1]
        mo_path = File.join(Plugin::UITranslate::LocaleDirectory, lang, 'LC_MESSAGES'.freeze, "#{spec[:slug]}.mo")
        Plugin::UITranslate::LanguageFileInfo.new(po_path, mo_path)
      }.select{|info|
        if File.exist?(info.mo)
          File.mtime(info.po) > File.mtime(info.mo)
        else
          true end
      }.each{|info|
        require 'gettext/tools'
        FileUtils.mkdir_p(File.dirname(info.mo))
        GetText::Tools::MsgFmt.run(info.po, '-o'.freeze, info.mo)
        notice "generated mo file #{info.po} => #{info.mo}"
      }
      bindtextdomain(to_s, path: Plugin::UITranslate::LocaleDirectory)
    end
    spec
  end
end
