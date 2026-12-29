alias __source_distinct__ source
def source(url)
  @loaded ||= {}
  unless @loaded[url]
    @loaded[url] = true
    __source_distinct__(url)
  end
end

source 'https://rubygems.org'
plugin "rubygems-requirements-system"

ruby '>= 3.2'

group :default do
  gem 'addressable'
  gem 'delayer'
  gem 'delayer-deferred'
  gem 'diva'
  gem 'memoist'
  gem 'observer'
  gem 'pluggaloid'
  gem 'typed-array'

  gem 'logger'
  gem 'benchmark'
end

group :test do
  gem 'mocha', '>= 1.13.0'
  gem 'rake', '>= 13.0.6'
  gem 'ruby-prof', '>= 1.4.3'
  gem 'test-unit', '>= 3.5.2', '< 4.0'
end

group :plugin do
  Dir.glob(File.expand_path(File.join(__dir__, 'plugin/*/Gemfile'))) do |path|
    eval File.read(path) # rubocop:disable Security/Eval
  end
  Dir.glob(File.join(File.expand_path(ENV.fetch('MIKUTTER_CONFROOT', '~/.mikutter')), 'plugin/*/Gemfile')) do |path|
    eval File.read(path), binding, path # rubocop:disable Security/Eval
  end
end
