# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

task default: :spec

desc "Check that typical uses of several hundred real gems are recognized"
task(:usage) { ruby "-Ilib", "test/usage/check.rb" }
