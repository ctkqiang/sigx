# frozen_string_literal: true

require "rake"
require "rake/testtask"
require "bundler/gem_tasks"

Rake::TestTask.new(:test) do |t|
  t.libs << "test" << "lib"
  t.pattern = "test/**/test_*.rb"
  t.warning = false
end

task :syntax do
  files = Dir["lib/**/*.rb"] + ["bin/sigx", "sigx.gemspec", "Gemfile", "Rakefile"]
  failed = []

  files.each do |file|
    next unless File.file?(file)

    sh "ruby -c #{file}" do |ok, _res|
      failed << file unless ok
    end
  end

  abort "语法检查失败：#{failed.join('、')}" unless failed.empty?
end

task default: [:syntax, :test]
