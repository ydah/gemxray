# frozen_string_literal: true

RSpec.describe GemXray::CodeScanner do
  describe "#scan" do
    it "extracts require statements from Ruby files" do
      with_project(
        "Gemfile" => 'source "https://rubygems.org"',
        "app/models/user.rb" => <<~RUBY
          require "json"
          require 'yaml'
          require("csv")
        RUBY
      ) do |dir|
        config = build_config(dir)
        snapshot = described_class.new(config).scan

        expect(snapshot.requires).to include("json", "yaml", "csv")
      end
    end

    it "does not mistake require_relative for a gem" do
      with_project(
        "Gemfile" => 'source "https://rubygems.org"',
        "lib/foo.rb" => 'require_relative "bar"'
      ) do |dir|
        config = build_config(dir)
        snapshot = described_class.new(config).scan

        expect(snapshot.requires).to be_empty
      end
    end

    it "finds the same in several processes, even when one of them fails", if: Process.respond_to?(:fork) do
      files = (1..6).to_h { |number| ["lib/file#{number}.rb", %(require "gem#{number}"\nGem#{number}::Client.new\n)] }

      with_project(files.merge("Gemfile" => "")) do |dir|
        expected = described_class.new(build_config(dir)).scan
        stub_const("GemXray::CodeScanner::MIN_FILES_PER_PROCESS", 2)
        allow(Etc).to receive(:nprocessors).and_return(3)
        parent = Process.pid
        scanner = described_class.new(build_config(dir))
        allow(scanner).to receive(:fork_scan).and_wrap_original { |original, slice| original.call(slice) }
        allow(scanner).to receive(:scan_file).and_wrap_original do |original, path|
          raise "broken" if Process.pid != parent && path.end_with?("file3.rb")

          original.call(path)
        end
        snapshot = nil

        expect { snapshot = scanner.scan }.not_to output.to_stdout_from_any_process
        expect(scanner).to have_received(:fork_scan).exactly(3).times
        expect(snapshot).to have_attributes(requires: expected.requires, constants: expected.constants, files: expected.files)
      end
    end

    it "scans the whole project except for generated, hidden, and vendored directories" do
      files = %w[
        plugins/a/plugin.rb core/lib/b.rb app/public/c.rb
        public/d.rb app/node_modules/e.rb .hidden/f.rb vendor/g.rb vendor/engines/h.rb
        app/controllers/vendor/i.rb api/vendor/j.rb api/app/vendor/bundle/k.rb
      ].to_h { |path| [path, %(require "#{File.basename(path, '.rb')}"\n)] }

      with_project(files.merge("Gemfile" => "")) do |dir|
        scanned = ->(**options) { described_class.new(build_config(dir, **options)).scan.requires }

        expect(scanned.call).to contain_exactly("plugin", "b", "c", "i")
        expect(scanned.call(scan_dirs: ["vendor/engines"])).to contain_exactly("plugin", "b", "c", "i", "h")
      end
    end

    it "finds libraries that are required from a list" do
      with_project(
        "Gemfile" => "",
        "lib/a.rb" => "%w[jwt json].each { |name| require name }\n",
        "lib/b.rb" => %(["rqrcode", 'net/ldap'].each do |name|\n  require(name)\nend\n),
        "lib/c.rb" => "LIBS = %w(\n  crack\n  ox\n).freeze\nLIBS.each(&method(:require))\n",
        "lib/e.rb" => %(["uri", # addresses\n "date" # days\n].each { |name| Kernel.require name }\n%w|time|.each { |name| require "\#{name}" }\n),
        "lib/d.rb" => %(NAMES = %w[rack].freeze\nparams.require :user\nrequire "set"\n# require name\n)
      ) do |dir|
        # The last one is what the pattern for a single library makes of require "\#{name}".
        expected = ["jwt", "json", "rqrcode", "net/ldap", "crack", "ox", "set", "uri", "date", "time", "\#{name}"]
        expect(described_class.new(build_config(dir)).scan.requires).to match_array(expected)
      end
    end

    it "tells code that requires a list from words about it" do
      with_project(
        "Gemfile" => %(gem "rack" # do not require it at boot\nrequire File.expand_path("a", __dir__)\n),
        "a.rb" => %(LABELS = { kind: "crack" }\nraise ArgumentError, "we require a value" # require it\n),
        "b.rb" => %([:jwt].each { |name| require name.to_s }\nautoload "Parser",\n         "ox"\n)
      ) do |dir|
        expect(described_class.new(build_config(dir)).scan.requires).to contain_exactly("jwt", "ox", "Parser")
      end
    end

    it "sees every way to require a name from a list" do
      seen = lambda do |code|
        with_project("Gemfile" => "", "a.rb" => code) { |dir| described_class.new(build_config(dir)).scan.requires.include?("jwt") }
      end

      [
        "%w[jwt].each { |name| require feature_for name }", "%w[jwt].reject { |name| not require name }", "%w[jwt].each { |name| puts require name }",
        "def initialize; @name = 'jwt'; end\nrequire @name", "%w!jwt!.each { |name| Object.send(:require, name) }", "%W[jwt].each { |name| self.require name }",
        "NAMES = %w[jwt]\nrequire case x when 1 then NAMES[0] end", "autoload(\n  :JWT , 'jwt')",
        "require %(jwt)", "require :jwt.to_s", "require \\\n  'jwt'", "%w/ox jwt/.each { |name| require name }", "'ox, jwt'.split(', ').each { |name| require name }",
        %(puts "not yet 100%!"\nNAMES = ["jwt"]\nNAMES.each { |name| require name }), %(sh %(ruby -e '["jwt"].each { |name| require name }')),
        %(Time.now.strftime("%W/%Y")\nNAMES = ["jwt"]\nNAMES.each { |name| require name }\nputs "lib/"), "%w[save! ox jwt].each { |name| require name }",
        %(a = "%w["\nb = '%{'\n["ox", "jwt"].each { |name| require name }), %(=begin\ndon't\n=end\nc = ?"\n["ox", 'jwt'].each { |name| require name }),
        %(a = "%w["\n[:jwt].each { |name| require name.to_s }), %(a = "%w["\n{ jwt: 1 }.each_key { |name| require name.to_s }),
        "[:jwt].each { |name| require [name].join }", "<<~NAMES.split.each { |name| require name }\n  ox\n  jwt\nNAMES"
      ].each { |code| expect(seen.call(code)).to be(true), code }
      expect(seen.call(%(LABELS = %w[jwt]\nraise "we require a value"))).to be(false)
    end

    it "tells comments from lines of a string that start with the same character" do
      with_project("Gemfile" => "", "a.rb" => %(# "\#{Crack}"\nputs <<~TEXT\n  # Made by \#{Prawn::VERSION}\nTEXT\n  # \#{Ox}\nRack\n)) do |dir|
        expect(described_class.new(build_config(dir)).scan.constants).to include("Prawn::VERSION", "Rack").and(satisfy { |names| (names & %w[Crack Ox]).empty? })
      end
    end

    it "reads files that are not Ruby and seem to name an encoding" do
      with_project("Gemfile" => "", "config/a.yml" => "# coding: is set below\na: jwt\n# ox \#{x}\n") do |dir|
        expect(described_class.new(build_config(dir)).scan.mentions).to include("jwt").and(satisfy { |names| !names.include?("ox") })
      end
    end

    it "reads a project that lies in a directory of installed gems" do
      with_project("ruby/3.4.0/gems/x/Gemfile" => "", "ruby/3.4.0/gems/x/lib/a.rb" => "Rack") do |dir|
        expect(described_class.new(build_config(File.join(dir, "ruby/3.4.0/gems/x"))).scan.constants).to include("Rack")
        FileUtils.mkdir_p(File.join(dir, "ruby/3.4.0/gems/x/test/dummy"))
        FileUtils.mkdir_p(File.join(dir, "ruby/3.4.0/gems/x/lib/deep"))
        File.write(File.join(dir, "ruby/3.4.0/gems/x/lib/deep/b.rb"), "Crack")
        dummy = build_config(File.join(dir, "ruby/3.4.0/gems/x/test/dummy"), scan_dirs: ["../../lib"])
        expect(described_class.new(dummy).scan.constants).to include("Crack")
        outside = build_config(FileUtils.mkdir_p(File.join(dir, "app")).first, scan_dirs: ["../ruby"])
        expect(described_class.new(outside).scan.constants).to be_empty
      end
    end

    it "reads directories with the name of a file, but not installed gems behind a link" do
      with_project("Gemfile" => "", "app/x.rb/a.rb" => "Rack", "b.mjml/a.rb" => "Crack", "vendor/ruby/3.4.0/gems/x/a.rb" => "Ox") do |dir|
        File.symlink("vendor/ruby/3.4.0/gems", File.join(dir, "gems"))

        expect(described_class.new(build_config(dir)).scan.constants).to contain_exactly("Rack", "Crack")
      end
    end

    it "tells ruby -r from the same option of other commands" do
      with_project("Gemfile" => "", "Makefile" => "x:\n\tcp -r crack y; grep -n -r ox .\n\truby -w -rnet/ftp/list -r jwt a.rb\n") do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(%w[crack ox net-ftp-list jwt].select { |name| snapshot.mentioned?(name) }).to eq(%w[net-ftp-list jwt])
      end

      ["x:\n\tapt-get install git zip\n\truby -rjwt a.rb\n", "x:\n\tgit diff $(ruby -rjwt a.rb)\n"].each do |makefile|
        with_project("Gemfile" => "", "Makefile" => makefile) { |dir| expect(described_class.new(build_config(dir)).scan).to be_mentioned("jwt") }
      end
    end

    it "expects a library unless the code asks for the version of Ruby" do
      expected = lambda do |code, directory = "."|
        with_project("#{directory}/Gemfile" => "", "#{directory}/a.rb" => code) do |dir|
          described_class.new(build_config(File.expand_path(directory, dir))).scan.required_feature(["csv"])&.first
        end
      end

      expect(expected.call(%(require "csv" # not in RUBY_VERSION 3.4))).to eq("csv")
      expect(expected.call(%(require "csv"\nAGENT = "ruby/\#{RUBY_VERSION}"))).to eq("csv")
      expect(expected.call(%(require "csv"), "generators/x/templates/app")).to eq("csv")
      expect(expected.call(%(require "csv" if RUBY_VERSION < "3.4"))).to be_nil
    end

    it "reads scripts for CI services, but does not expect the bundle there" do
      with_project("Gemfile" => "", ".github/scripts/release.rb" => %(require "octokit"\n), ".bundle/ruby/a.rb" => %(require "rack"\n)) do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(snapshot.requires).to contain_exactly("octokit")
        expect(snapshot.required_feature(["octokit"])).to be_nil
      end
    end

    it "finds constants in the Ruby code of settings and fixtures" do
      with_project(
        "Gemfile" => "",
        "config/settings/production.yml" => "# Redis\nname: Sidekiq\nparser: RRule::Rule\nstart: <%= Chronic.parse('now') %>\nold: <%# Rack::Utils %>\n",
        "config/a.json" => %({"parser": "Crack::JSON", "title": "Rack::Utils is great"}), "config/b/c.toml" => %(parsers = ["Ox::Doc", "Jwt"]\n),
        "config/locales/en.yml" => "a: <%= Ox %>\n",
        "test/fixtures/admin/users.yml" => "one:\n  password: <%= SCrypt::Password.create('x') %>\n"
      ) do |dir|
        expect(described_class.new(build_config(dir)).scan.constants).to contain_exactly("Chronic", "Crack::JSON", "Ox::Doc", "RRule::Rule", "SCrypt::Password")
      end
    end

    it "notes directories that are only linked to the project" do
      with_project("shared/a.rb" => "", ".hidden/a.rb" => "Hidden", "app/Gemfile" => "", "app/lib/b.rb" => "") do |dir|
        links = [["#{dir}/shared", "#{dir}/app/shared"], ["#{dir}/.hidden", "#{dir}/app/hidden"], ["#{dir}/app/lib", "#{dir}/app/same"]]
        links.each { |target, link| File.symlink(target, link) }
        snapshot = described_class.new(build_config("#{dir}/app")).scan

        expect(snapshot.unreadable).to contain_exactly("#{dir}/app/shared", "#{dir}/app/hidden")
        expect(snapshot.constants).to be_empty
      rescue NotImplementedError, Errno::EACCES
        skip "Windows needs a permission for links"
      end
    end

    it "finds libraries that are loaded in other ways than with a plain require" do
      with_project(
        "Gemfile" => "", "lib/a.rb" => "autoload :A, 'in_autoload'\nload 'in_load/b.rb'\nsh 'ruby -rin_command x.rb'\nGem.loaded_specs['in-lookup']\n",
        "lib/b.rb" => "name = x ? 'in_variable' : 'other'\nrequire name\n", "lib/c.rb" => "x = 'in_string'\n", "docker-compose.yml" => "command: bundle exec in-compose\n"
      ) do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(%w[in_autoload in_load in_variable in_string].select { |name| snapshot.require_used?(name) }).to eq(%w[in_autoload in_load in_variable])
        expect(%w[in_command in-lookup in-compose in_string].select { |name| snapshot.mentioned?(name) }).to eq(%w[in_command in-lookup in-compose])
        expect(snapshot.required_feature(%w[in_variable])).to be_nil
      end
    end

    it "reads Ruby in files with other names" do
      files = {
        "lib/capistrano/tasks/a.cap" => "InCap", "app/views/a.html.ruby" => "InRuby", "app/views/a.mjml" => "<%= InMjml %>",
        "app/views/a.html.herb" => "<%= InHerb %>", "Schemafile" => "InSchemafile", "fastlane/Matchfile" => "InMatchfile", ".ci/a.rb" => "InCi"
      }
      with_project(files) do |dir|
        expect(described_class.new(build_config(dir)).scan.constants).to include(*%w[InCap InRuby InMjml InHerb InSchemafile InMatchfile InCi])
      end
    end

    it "follows links to directories that it does not read otherwise" do
      with_project("vendor/shared/a.rb" => "Linked", "vendor/other/b.rb" => "Other", "lib/c.rb" => "Own", "vendor/bundle/d.rb" => "Bundled") do |dir|
        links = { "vendor/shared" => "lib/shared", "vendor/shared/." => "vendor/shared/again", "." => "all", "vendor/bundle" => "lib/gems" }
        links.each { |target, link| File.symlink("#{dir}/#{target}", "#{dir}/#{link}") }
        snapshot = described_class.new(build_config(dir)).scan

        expect(snapshot.constants).to include("Linked", "Own")
        expect(snapshot.constants).not_to include("Other")
        expect(snapshot.constants).not_to include("Bundled")
        expect(snapshot.unreadable).to be_empty
      rescue NotImplementedError, Errno::EACCES
        skip "Windows needs a permission for links"
      end
    end

    it "extracts send(:require, ...) patterns" do
      with_project(
        "Gemfile" => 'source "https://rubygems.org"',
        "lib/foo.rb" => 'send(:require, "dynamic_gem")'
      ) do |dir|
        config = build_config(dir)
        snapshot = described_class.new(config).scan

        expect(snapshot.requires).to include("dynamic_gem")
      end
    end

    it "extracts constants from Ruby files" do
      with_project(
        "Gemfile" => 'source "https://rubygems.org"',
        "app/services/worker.rb" => <<~RUBY
          Sidekiq::Worker
          ActiveRecord::Base
          JSON
        RUBY
      ) do |dir|
        config = build_config(dir)
        snapshot = described_class.new(config).scan

        expect(snapshot.constants).to include("Sidekiq::Worker", "ActiveRecord::Base", "JSON")
      end
    end

    it "extracts gemspec dependency names" do
      with_project(
        "Gemfile" => 'source "https://rubygems.org"',
        "foo.gemspec" => <<~RUBY
          Gem::Specification.new do |spec|
            spec.add_runtime_dependency "bar"
            spec.add_dependency "baz"
            describe "#add_dependency" do
              it "works" do
              end
            end
          end
        RUBY
      ) do |dir|
        config = build_config(dir)
        snapshot = described_class.new(config).scan

        expect(snapshot.dependency_names).to contain_exactly("bar", "baz")
      end
    end

    it "scans files with various extensions" do
      with_project(
        "Gemfile" => 'source "https://rubygems.org"',
        "app/views/index.erb" => '<%= require "erb_gem" %>',
        "lib/tasks/deploy.rake" => 'require "rake_gem"'
      ) do |dir|
        config = build_config(dir)
        snapshot = described_class.new(config).scan

        expect(snapshot.requires).to include("erb_gem", "rake_gem")
      end
    end

    it "includes Gemfile and Rakefile in scanned files" do
      with_project(
        "Gemfile" => 'source "https://rubygems.org"',
        "Rakefile" => 'require "bundler/gem_tasks"'
      ) do |dir|
        config = build_config(dir)
        snapshot = described_class.new(config).scan

        expect(snapshot.files.map { |f| File.basename(f) }).to include("Gemfile", "Rakefile")
      end
    end

    it "skips non-scannable file extensions" do
      with_project(
        "Gemfile" => 'source "https://rubygems.org"',
        "app/assets/image.png" => "binary content"
      ) do |dir|
        config = build_config(dir)
        snapshot = described_class.new(config).scan

        png_files = snapshot.files.select { |f| f.end_with?(".png") }
        expect(png_files).to be_empty
      end
    end

    it "reads Ruby scripts without an extension" do
      with_project(
        "Gemfile" => "",
        "script/monitor" => %(#!/usr/bin/env ruby\nrequire "librato/metrics"\n# require "disabled"\n),
        "tools/db/sync" => "#!/usr/local/bin/ruby -w\nSequel.connect(ENV.fetch('DB'))\n",
        "script/deploy" => %(#!/bin/sh\nrequire "shell"\n),
        "LICENSE" => %(require "license"\n)
      ) do |dir|
        File.mkfifo(File.join(dir, "pipe")) unless Gem.win_platform?
        snapshot = described_class.new(build_config(dir)).scan

        expect(snapshot.requires).to contain_exactly("librato/metrics")
        expect(snapshot.constants).to include("Sequel")
      end
    end

    it "ignores constants and requires that only appear in comment lines" do
      with_project(
        "Gemfile" => "# Use Puma as the app server\n",
        "lib/foo.rb" => <<~'RUBY'
          # require "redis"
          text = <<~TEXT
            #{Sidekiq::VERSION}
          TEXT
        RUBY
      ) do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(snapshot.constant_used?(["Puma"])).to be(false)
        expect(snapshot.require_used?(["redis"])).to be(false)
        expect(snapshot.constant_used?(["Sidekiq"])).to be(true)
      end
    end

    it "still reads files that contain invalid UTF-8" do
      with_project("Gemfile" => "", "lib/foo.rb" => "NAME = \"\xE9\"\nSidekiq.logger\n".b) do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(snapshot.constant_used?(["Sidekiq"])).to be(true)
      end
    end

    it "reads gemspec dependencies written with parentheses" do
      with_project(
        "Gemfile" => "gemspec",
        "foo.gemspec" => %(spec.add_dependency("bar")\nspec.add_development_dependency "baz")
      ) do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(snapshot.dependency_names).to include("bar", "baz")
      end
    end

    it "does not descend into vendored directories" do
      with_project(
        "Gemfile" => "",
        "packages/web/node_modules/tool/index.rb" => "Sidekiq",
        "packages/web/app.rb" => "Redis"
      ) do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(snapshot.constant_used?(["Sidekiq"])).to be(false)
        expect(snapshot.constant_used?(["Redis"])).to be(true)
      end
    end

    it "treats gems configured or launched by name as mentioned" do
      with_project(
        "Gemfile" => "",
        "config/database.yml" => "default:\n  adapter: postgresql\n  # adapter: mysql2\n",
        "config/puma.rb" => "threads 1, 5\n",
        "Procfile" => "worker: bundle exec sidekiq\n",
        "docker_start.sh" => "exec bundle exec good_job start\n",
        "Containerfile" => "CMD bundle exec unicorn\n",
        ".dockerdev/Dockerfile" => "CMD bundle exec foreman start\n",
        "services/other/Dockerfile" => "CMD bundle exec passenger start\n",
        "bin/thrust" => %(load Gem.bin_path("thruster", "thrust")\n),
        "app/models/user.rb" => "has_secure_password\n",
        "app/views/index.html.haml" => "%p\n"
      ) do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(%w[pg puma sidekiq good_job thruster bcrypt haml unicorn foreman]).to all(satisfy { |name| snapshot.mentioned?(name) })
        expect(%w[mysql2 passenger].select { |name| snapshot.mentioned?(name) }).to eq([])
      end
    end

    it "recognizes gems by their declarations, their asset files, and commands run through Bundler" do
      with_project(
        "Gemfile" => "",
        "app/models/user.rb" => "class User\n  acts_as_paranoid\nend\n",
        "app/controllers/users_controller.rb" => "impersonates :user\nexpose(:user)\nFile.which('unzip')\n'Title'.to_slug.normalize\n",
        "app/assets/stylesheets/site.scss" => "a { b { color: red } }\n",
        "_config.yml" => "theme: minima\nplugins:\n  - jekyll-feed\n  # - jekyll-gist\n",
        "config.rb" => "activate :blog do |blog|\nend\nactivate(:favicon_maker)\n# activate :syntax\nset :markdown_engine, :redcarpet\n",
        "app/views/crops/index.csv.shaper" => "csv.headers :name\n",
        "app/uploads/reader.rb" => "file.read.detect_encoding!\n",
        "config/storage.yml" => "microsoft:\n  service: AzureBlob\n",
        "config/docker/database.yml" => "production:\n  adapter: mysql2\n",
        "config/initializers/devise.rb" => "config.omniauth :facebook, ENV['ID']\nprovider(:google_oauth2)\n# provider :github\n",
        "config/initializers/session_store.rb" => "config.session_store(\n  :redis_session_store,\n  key: 1\n)\n",
        "test/user_test.rb" => "Socket.stubs(:gethostname)\n'é'.to_ascii\n",
        "app/models/crop.rb" => "has_one_time_password\ntranslates :name\nPlanting.median(:lifespan)\nsafely { sync }\nrespond_with(@crops)\n",
        "app/models/product.rb" => "paginates_per 5\namoeba { enable }\nstate_machine :state do\nend\npositioned on: :list\ndevise :two_factor_authenticatable, :argon2,\n  :zxcvbnable\n",
        "app/controllers/products_controller.rb" => "gon.items = Product.ransack(params[:q]).result\nProduct.import(rows)\nrequest.env['omniauth.auth']\n",
        "app/views/products/edit.html.erb" => "<%= semantic_form_for(@product) { } %>\n<%= div_for(@product) { } %>\n",
        "config/routes.rb" => "localized do\nend\n",
        "config/initializers/geocoder.rb" => "Geocoder.configure(ip_lookup: :ip2location_lite)\n",
        "config/initializers/assets.rb" => "ExecJS.runtime = ExecJS::Runtimes::MiniRacer\n",
        "spec/models/product_spec.rb" => "its(:name) { is_expected.to eq 1 }\nexpect(a).to have(3).items\nwith_them { }\nlet(:a) { mock_model(User) }\n",
        "spec/support/database.rb" => %(connect(adapter: "sqlite3")\nconnect("adapter" => 'mysql')\nconnect(adapter: name, host: "trilogy")\n),
        "test/dummy/config/database.yml" => "test:\n  adapter: tiny_tds\n",
        "guides/Rakefile" => %(task(:lint) { sh "bundle exec mdl" }\n),
        "examples/Gemfile" => %(sh "bundle exec rouge"\n),
        "config/puma.rb" => "plugin :statsd\n# plugin :heroku\n",
        "app/services/mailbox.rb" => "imap.authenticate('XOAUTH2', user, token)\nputs 'sent'.green\nEM.run { poll }\n",
        "spec/features/login_spec.rb" => "describe 'Login', type: :feature do\nend\n",
        "spec/support/vcr.rb" => "VCR.configure do |config|\n  config.hook_into :webmock\nend\n# config.mock_with :flexmock\nconfig.mock_framework = :rr\n",
        "test/application_system_test_case.rb" => "driven_by :cuprite, screen_size: [1200, 800]\n",
        "config/newrelic.yml" => "common:\n  app_name: shop\n",
        "app/assets/javascripts/list.jst.eco" => "<%= @name %>\n",
        "app/assets/javascripts/uploader.es6" => "class Uploader {}\n",
        "lib/tasks/ci.rake" => %(sh "bundle exec erb-format app"\nsystem("bundle", "exec", "turbo_tests")\n# bundle exec unused_tool\n),
        "app/views/users/edit.html.erb" => "<%= f.error_messages %>\n",
        "config/initializers/pdf.rb" => "WickedPdf.configure { |config| config.enable_local_file_access = true }\n",
        "bin/delayed_job" => "Delayed::Command.new(ARGV).daemonize\n",
        ".circleci/config.yml" => "run: rspecq --build 1 spec\n",
        ".rspec_parallel" => "--format RspecJunitFormatter --out tmp/rspec.xml\n--format RSpec::Github::Formatter\n"
      ) do |dir|
        snapshot = described_class.new(build_config(dir)).scan
        used = %w[
          paranoia pretender decent_exposure ptools babosa sass-rails eco babel-transpiler erb-format turbo_tests dynamic_form
          wkhtmltopdf-binary daemons rspec_junit_formatter rspecq csv_shaper charlock_holmes azure-blob newrelic_rpm
          redcarpet puma-plugin-statsd gmail_xoauth capybara mysql2 mocha unidecoder omniauth-facebook omniauth-google-oauth2
          redis-session-store active_median active_model_otp json_translate safely_block responders
          kaminari sqlite3 mysql tiny_tds mdl
          amoeba state_machines-activerecord positioning devise-two-factor gon ransack activerecord-import formtastic
          record_tag_helper route_translator rspec-its rspec-collection_matchers rspec-parameterized rspec-activemodel-mocks
          minima jekyll-feed middleman-blog middleman-favicon-maker mini_racer omniauth colorize eventmachine
          devise-argon2 devise_zxcvbn webmock cuprite rspec-github rr ip2location_ruby
        ]

        expect(used.reject { |name| snapshot.mentioned?(name) }).to eq([])
        expect(%w[devise-encryptable flexmock coffee-rails unused_tool mini_magick jekyll-gist middleman-syntax puma-plugin-heroku omniauth-github trilogy rouge].select { |name| snapshot.mentioned?(name) }).to eq([])
      end
    end

    it "recognizes schedulers by the files that they read" do
      mentioned = lambda do |files|
        with_project({ "Gemfile" => "" }.merge(files)) do |dir|
          snapshot = described_class.new(build_config(dir)).scan
          %w[sidekiq-cron sidekiq-scheduler whenever].select { |name| snapshot.mentioned?(name) }
        end
      end

      expect(mentioned.call("config/schedule.rb" => "every 1.day do\nend\n")).to eq(["whenever"])
      expect(mentioned.call("config/schedule.yml" => "sync:\n  cron: '* * * * *'\n")).to eq(["sidekiq-cron"])
      expect(mentioned.call("config/sidekiq.yml" => ":scheduler:\n  :schedule:\n    a:\n      cron: '* * * * *'\n")).to eq(["sidekiq-scheduler"])
      expect(mentioned.call("config/sidekiq.yml" => ":queues:\n  - default\n")).to be_empty
    end

    it "recognizes tools and their plugins by the files that they read" do
      with_project(
        "Gemfile" => "", "_config.yml" => "title: a\npaginate: 5\n", "ios/Podfile" => "target 'App'\n", "Berksfile" => "metadata\n",
        "features/admin/login.feature" => "Feature: a\n", "manifests/init.pp" => "class a {}\n", "config.rb" => "page '/a.html', layout: false\n",
        ".kitchen.yml" => "driver:\n  name: dokken\n# name: vagrant\n", "docs/index.adoc" => "= A\n",
        "fastlane/Fastfile" => "lane(:beta) do\n  slather\n  firebase_app_distribution(app: '1')\nend\n", "db.rb" => %(DB = Sequel.connect("sqlite://a.db")\n),
        "features/support/env.rb" => "Capybara.default_driver = :selenium_chrome\n",
        "Rakefile" => "task :default\n", ".yardopts" => "--markup markdown\n",
        ".mdlrc" => "", ".streerc" => "", ".github_changelog_generator" => "user=a\n", "lib/app/lexer.rex" => "class Lexer\n",
        "config.ru" => "run App\n", "Appraisals" => "", "app.rb" => "class App < Roda\n  plugin :rodauth do\n  end\n  # plugin :rodish\nend\n"
      ) do |dir|
        snapshot = described_class.new(build_config(dir)).scan
        used = %w[
          jekyll jekyll-paginate webrick cocoapods berkshelf cucumber puppet middleman test-kitchen kitchen-dokken asciidoctor
          fastlane slather fastlane-plugin-firebase_app_distribution sqlite3 selenium-webdriver rake yard puma rackup appraisal rodauth
          mdl syntax_tree github_changelog_generator rexical redcarpet
        ]

        expect(used.reject { |name| snapshot.mentioned?(name) }).to eq([])
        expect(%w[danger reek rufo metadata-json-lint kitchen-vagrant whenever falcon rodish].select { |name| snapshot.mentioned?(name) }).to eq([])
      end
    end

    it "looks for the aliases of the given gems and for their own names" do
      with_project("Gemfile" => "", "lib/client.rb" => "connect(driver: :hiredis)\nfile.detect_encoding\n") do |dir|
        snapshot = ->(*names) { described_class.new(build_config(dir), gem_names: names).scan }

        expect(snapshot.call("hiredis-client").mentioned?("hiredis-client")).to be(true)
        expect(snapshot.call("hiredis").mentioned?("hiredis")).to be(true)
        expect(snapshot.call("rack").mentions).not_to include("hiredis", "detect_encoding")
      end
    end

    it "does not take the name of a gem in the Gemfile for its alias" do
      with_project("Gemfile" => %(gem "ruby-vips"\ngem "uglifier"\n), "a.rb" => "vips_count = uglifier_count\n") do |dir|
        scan = -> { described_class.new(build_config(dir), gem_names: %w[ruby-vips uglifier]).scan }

        expect(scan.call.mentioned?("ruby-vips")).to be(false)
        expect(scan.call.mentioned?("uglifier")).to be(false)
        File.write(File.join(dir, "a.rb"), "config.variant_processor = :vips\nconfig.assets.js_compressor = :uglifier\n")
        expect(scan.call.mentioned?("ruby-vips")).to be(true)
        expect(scan.call.mentioned?("uglifier")).to be(true)
      end
    end

    it "recognizes YARD plugins by their short names" do
      with_project("Gemfile" => "", ".yardopts" => "--markup markdown\n--plugin junk\n", "Rakefile" => "options << '--plugin tomdoc'\n") do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(%w[yard-junk yard-tomdoc yard-sorbet].select { |name| snapshot.mentioned?(name) }).to eq(%w[yard-junk yard-tomdoc])
      end
    end

    it "recognizes launchy by the Capybara helper that opens it" do
      with_project("Gemfile" => "", "spec/a_spec.rb" => "save_and_open_page\n") do |dir|
        expect(described_class.new(build_config(dir)).scan.mentioned?("launchy")).to be(true)
      end
    end

    it "recognizes rake-compiler by the task for extensions in Rust that needs it" do
      with_project("Gemfile" => "", "Rakefile" => %(require "rb_sys/extensiontask"\nRbSys::ExtensionTask.new("a", GEMSPEC)\n)) do |dir|
        expect(described_class.new(build_config(dir)).scan.mentioned?("rake-compiler")).to be(true)
      end
    end

    it "recognizes JDBC adapters by the adapter or a URL, but not by a file name" do
      names = %w[activerecord-jdbcsqlite3-adapter jdbc-sqlite3 sqlite3]
      mentioned = lambda do |code|
        with_project("Gemfile" => "", "spec/helper.rb" => code) do |dir|
          snapshot = described_class.new(build_config(dir), gem_names: names).scan
          names.select { |name| snapshot.mentioned?(name) }
        end
      end

      expect(mentioned.call(%(establish_connection(adapter: "sqlite3")\n))).to eq(names)
      expect(mentioned.call(%(Sequel.connect("sqlite://db/app.db")\n))).to eq(names)
      expect(mentioned.call(%(Sequel.sqlite("db/app.db")\n))).to eq(names)
      expect(mentioned.call(%(path = "db/app.sqlite3"\n))).to eq([])
    end

    it "recognizes the driver by the URL of the database" do
      names = %w[mysql2 pg sqlite3 tiny_tds trilogy]
      mentioned = lambda do |path, content|
        with_project("Gemfile" => "", path => content) do |dir|
          snapshot = described_class.new(build_config(dir), gem_names: names).scan
          names.select { |name| snapshot.mentioned?(name) }
        end
      end

      expect(mentioned.call("app.rb", %(Sequel.connect(ENV.fetch("DATABASE_URL", "postgres://localhost/app"))\n))).to eq(["pg"])
      expect(mentioned.call("app.rb", "Sequel.connect(adapter: :postgres)\n")).to eq(["pg"])
      expect(mentioned.call("app.rb", "Sequel.postgres('app')\nSequel.tinytds('app')\n")).to eq(%w[pg tiny_tds])
      expect(mentioned.call(".env.example", "DATABASE_URL=mysql2://localhost/app\n")).to eq(["mysql2"])
      expect(mentioned.call(".env", "# DATABASE_URL=postgres://localhost/app\nDATABASE_URL=sqlite://app.db\n")).to eq(["sqlite3"])
      expect(mentioned.call("compose.yml", "      DATABASE_URL: postgis://db/app\n")).to eq(["pg"])
      expect(mentioned.call(".github/workflows/ci.yml", "      DATABASE_URL: tinytds://db/app\n")).to eq(["tiny_tds"])
      expect(mentioned.call(".env", "DATABASE_HOST=postgres.example.com\nMYSQL2=1\n")).to eq([])
    end

    it "recognizes calls that carry the name of the gem" do
      with_project("Gemfile" => "", "app/models/user.rb" => "class User\n  attr_encrypted :token\n  # acts_as_list\n  nested_form_for self\nend\n") do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(%w[attr_encrypted attr-encrypted nested_form].map { |name| snapshot.called?(name) }).to all(be(true))
        expect(%w[acts_as_list user nested nested_for].map { |name| snapshot.called?(name) }).to all(be(false))
      end
    end

    it "recognizes gems by symbols in settings and by the extensions of Faraday" do
      with_project(
        "Gemfile" => "",
        "config/environments/production.rb" => "config.active_job.queue_adapter = :sneakers\nconfig.action_mailer.delivery_method = :mailjet_api\n",
        "config/database.yml" => "a:\n  adapter: postgis\n",
        "lib/api.rb" => "f.request :retry, max: 2\nf.response(:follow_redirects)\nf.request :digest, 'a'\nf.adapter :net_http_persistent\nf.adapter(:httpclient)\n" \
                        "# f.adapter :patron\nFaraday.default_adapter = :typhoeus\nSavon.client(adapter: :excon)\nMultiJson.engine = :yajl\n",
        "lib/order.rb" => "order.payment_method = :stripe\norder.engine == :curb\n"
      ) do |dir|
        snapshot = described_class.new(build_config(dir)).scan
        used = %w[
          sneakers mailjet activerecord-postgis-adapter faraday-retry faraday-follow_redirects faraday-digestauth
          faraday-net_http_persistent faraday-typhoeus excon yajl-ruby net-http-persistent httpclient
        ]
        others = %w[faraday-patron stripe curb retry activerecord-sqlserver-adapter]

        expect((used + others).select { |name| snapshot.mentioned?(name) }).to eq(used)
      end
    end

    it "finds commands wherever hosts, hooks, and scripts run them, but not in texts" do
      places = %w[
        fly.toml render.yaml azure-pipelines.yml app.json Vagrantfile .husky/pre-commit .kamal/hooks/pre-deploy .devcontainer/devcontainer.json
        .buildkite/pipeline.yml .github/actions/setup/action.yml scripts/release scripts/db/reset.sh docker-entrypoint docker/web/entrypoint.sh deploy/start.sh
      ]
      others = %w[README.md notes.txt docker/data/dump.sql other/scripts/run]
      commands = (places + others).each_with_index.to_h { |name, index| [name, "bundle exec tool-#{index} start\n# bundle exec old-#{index}\nnamed-#{index}\n"] }
      with_project("Gemfile" => "", **commands) do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect((places + others).select.with_index { |_name, index| snapshot.mentioned?("tool-#{index}") }).to eq(places)
        expect(places.select.with_index { |_name, index| snapshot.mentioned?("old-#{index}") || snapshot.mentioned?("named-#{index}") }).to eq([])
      end
    end

    it "reads the commands in package.json and Makefile, but not the names of npm packages" do
      with_project(
        "Gemfile" => "",
        "package.json" => %({"scripts": {"lint": "bundle exec erblint app"}, "dependencies": {"bootstrap": "^5", "i18n-js": "^4"}}\n),
        "Makefile" => "docs:\n\tbundle exec yard-lint\n\techo rack\n"
      ) do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        expect(%w[erblint i18n-js yard-lint bootstrap rack].select { |name| snapshot.mentioned?(name) }).to eq(%w[erblint i18n-js yard-lint])
      end
    end

    it "recognizes calls in templates" do
      with_project(
        "Gemfile" => "",
        "a.html.erb" => "<p><%= active_link_to 'a', '/' %><%- nested_form_for(@a) do %></p> render_async\n",
        "b.html.haml" => "%li= gravatar_image_tag 'a'\n", "c.html.slim" => "== country_select :a\n"
      ) do |dir|
        snapshot = described_class.new(build_config(dir)).scan

        names = %w[active_link_to nested_form gravatar_image_tag country_select render_async]
        expect(names.select { |name| snapshot.called?(name) }).to eq(names - %w[render_async])
      end
    end

    it "does not count gemxray's own config as a mention" do
      with_project("Gemfile" => "", ".gemxray.yml" => "whitelist:\n  - puma\n") do |dir|
        expect(described_class.new(build_config(dir)).scan.mentioned?("puma")).to be(false)
      end
    end

    it "skips directories that do not exist" do
      with_project(
        "Gemfile" => 'source "https://rubygems.org"'
      ) do |dir|
        config = build_config(dir)

        expect { described_class.new(config).scan }.not_to raise_error
      end
    end
  end

  describe GemXray::CodeScanner::Snapshot do
    let(:snapshot) do
      described_class.new(
        requires: Set.new(["json", "yaml", "json/parser"]),
        constants: Set.new(["JSON", "YAML", "ActiveRecord"]),
        dependency_names: Set.new(["rake"]),
        files: ["/tmp/foo.rb"]
      )
    end

    describe "#require_used?" do
      it "returns true for exact match" do
        expect(snapshot.require_used?("json")).to be true
      end

      it "returns true for prefix match (subpath)" do
        expect(snapshot.require_used?("json")).to be true
      end

      it "returns false for non-matching candidate" do
        expect(snapshot.require_used?("csv")).to be false
      end

      it "accepts array of candidates" do
        expect(snapshot.require_used?(["csv", "json"])).to be true
      end
    end

    describe "#constant_used?" do
      it "returns true when constant is in set" do
        expect(snapshot.constant_used?(Set.new(["JSON"]))).to be true
      end

      it "matches a namespace through one of its members" do
        nested = described_class.new(requires: Set.new, constants: Set.new(["Mail::Message"]),
                                     dependency_names: Set.new, files: [])

        expect(nested.constant_used?(["Mail"])).to be true
        expect(nested.constant_used?(["Message"])).to be false
      end

      it "ignores acronym casing" do
        acronym = described_class.new(requires: Set.new, constants: Set.new(["HTTParty"]),
                                      dependency_names: Set.new, files: [])

        expect(acronym.constant_used?(["Httparty"])).to be true
      end

      it "returns false when constant is not in set" do
        expect(snapshot.constant_used?(Set.new(["Sidekiq"]))).to be false
      end
    end

    describe "#dependency_used?" do
      it "returns true for known dependency" do
        expect(snapshot.dependency_used?("rake")).to be true
      end

      it "returns false for unknown dependency" do
        expect(snapshot.dependency_used?("unknown")).to be false
      end
    end
  end
end
