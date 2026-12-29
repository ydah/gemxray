# frozen_string_literal: true

require "etc"
require "ripper"
require "set"

module GemXray
  class CodeScanner
    RUBY_EXTENSIONS = %w[
      .rb .rake .thor .gemspec .ru .jbuilder .jb .builder .arb .axlsx .prawn .rabl .ruby .cap .god .eye .pill
    ].to_set.freeze
    SCAN_EXTENSIONS = (RUBY_EXTENSIONS | %w[.erb .haml .slim .erubi .herb .inky .mjml .rhtml]).freeze
    # A Gemfile below the top belongs to another bundle, so it is not on this list.
    RUBY_FILE_NAMES = %w[
      Appfile Capfile Dangerfile Fastfile Guardfile Matchfile Podfile Rakefile Schemafile Steepfile Thorfile
    ].freeze
    # Hidden directories are left out as well. The second list only applies to the top of the project.
    PRUNED_DIRECTORIES = %w[node_modules vendor tmp].freeze
    # Here, "vendor" is a part of the application, such as a namespace for its suppliers.
    OWN_CODE_PATTERN = %r{(?:\A|/)(?:app|lib)/(?:.*/)?(?:vendor|tmp)\z}.freeze
    INSTALLED_GEMS_PATTERN = %r{/vendor/bundle/|/ruby/\d+\.\d+\.\d+/(?:bundler/)?gems/}.freeze
    PRUNED_ROOT_DIRECTORIES = %w[coverage log public storage].freeze
    # These hold the scripts of CI services. Other hidden directories, such as .bundle, hold the code of others.
    CI_DIRECTORIES = %w[.buildkite .ci .circleci .github .gitlab .semaphore].freeze
    # Settings and fixtures with Ruby in "<%= %>". Translations are left out, because they are large and have none.
    ERB_FILES = ["{,*/}config/**/*.{yml,yaml,json,toml}", "{,*/}{spec,test}/fixtures/**/*.{yml,yaml}"].freeze
    ERB_PATTERN = /<%(?!#)(.*?)%>/m.freeze
    # A class as the value of a setting: "parser: RRule::Rule". A single word may just as well be a title.
    CLASS_VALUE_PATTERN = %r{[:=\[,-] *(?:!ruby/\S+ +)?["']?([A-Z]\w*(?:::[A-Z]\w*)+)(?:\.\w+)?["']?[ \t]*(?:[,\{\}\]\#\r]|$)}.freeze
    # Starting a process only pays off when there is enough to read.
    MIN_FILES_PER_PROCESS = 500
    MAX_PROCESSES = 8
    # Files where a gem is configured or launched by name instead of being required.
    MENTION_FILES = %w[
      .*.yml .*.yaml .rspec .rspec_parallel .yardopts .pryrc .irbrc .simplecov lefthook.yml *.sh Procfile* Capfile Guardfile
      bin/* script/* config/*.rb config/*.yml config/*.yml.* config/*.yaml config/*/database.yml */config/database.yml */*/config/database.yml .github/workflows/*.yml .github/workflows/*.yaml .circleci/*.yml
      _config*.yml _config*.yaml config.rb
    ].push(GemfileParser::IMAGE_FILES).freeze
    # Files that these gems read on their own, with a setting that only they know if other gems read the file as well.
    # The commands "rackup" and "rails server" pick puma before all other servers.
    GEM_FILES = {
      "appraisal" => ["Appraisals", //],
      "asciidoctor" => ["{,*/}*.{adoc,asciidoc}", //],
      "berkshelf" => ["Berksfile", //],
      "cocoapods" => ["{,*/}Podfile", //],
      "cucumber" => ["{,*/}features/**/*.feature", //],
      "danger" => ["Dangerfile", //],
      "fastlane" => ["{,*/}{,.}fastlane/{App,Fast}file", //],
      "github-pages" => ["_config.{yml,yaml,toml}", //],
      "github_changelog_generator" => [".github_changelog_generator", //],
      "jekyll" => ["_config.{yml,yaml,toml}", //],
      "jekyll-paginate" => ["_config.{yml,yaml}", /^paginate:/],
      "mdl" => [".mdlrc", //],
      "metadata-json-lint" => ["metadata.json", //],
      "middleman" => ["config.rb", /^\s*(?:activate|page)\b|^\s*configure :build\b/],
      "puma" => ["config.ru", //],
      "puppet" => ["manifests/**/*.pp", //],
      "rackup" => ["config.ru", //],
      "rake" => ["{R,r}akefile", //],
      "redcarpet" => [".yardopts", /markdown/],
      "reek" => [".reek.yml", //],
      "rexical" => ["{lib,app}/**/*.rex", //],
      "rspec-github" => ["{.rspec,.rspec_parallel,.github/workflows/*.{yml,yaml}}", /RSpec::Github/],
      "rufo" => [".rufo", //],
      "sidekiq-cron" => ["config/schedule.yml", //],
      "sidekiq-scheduler" => ["config/sidekiq.yml", /^\s*:?schedule:/],
      "syntax_tree" => [".streerc", //],
      "test-kitchen" => ["{,.}kitchen.yml", //],
      "wdm" => ["_config.{yml,yaml,toml}", //],
      "webrick" => ["_config.{yml,yaml,toml}", //],
      "whenever" => ["config/schedule.rb", //],
      "yard" => [".yardopts", //]
    }.freeze
    # Files that name plugins without the prefix of the gem, such as "dokken" for kitchen-dokken.
    PLUGIN_FILES = {
      "fastlane-plugin-" => "{,*/}{,.}fastlane/Fastfile*",
      "kitchen-" => "{,.}kitchen{,.*}.yml"
    }.freeze
    # Only the commands in these files count. An npm package in package.json often has the name of a gem.
    # Directories such as docker may also hold the data of a database.
    COMMAND_FILES = [
      *%w[{package,app,vercel}.json Makefile makefile GNUmakefile Justfile justfile Jenkinsfile Earthfile Vagrantfile *.mk *.{yml,yaml,toml} .env*],
      *%w[.husky/* .githooks/* .kamal/hooks/* .devcontainer/**/*.{json,sh} scripts/* {,docker/**/,.docker/**/,.dockerdev/**/}*entrypoint*],
      "{#{CI_DIRECTORIES.join(',')}}/**/*.{yml,yaml,sh}", "{ci,deploy,docker,.docker,.dockerdev,scripts}/**/*.sh"
    ].freeze
    MENTION_PATTERN = /[A-Za-z0-9][A-Za-z0-9_-]*/.freeze
    # Gems that applications enable through another library's DSL or adapter name.
    MENTION_ALIASES = {
      "active_median" => %w[median],
      "active_model_otp" => %w[has_one_time_password],
      "activerecord-jdbcmysql-adapter" => %w[mysql2],
      "activerecord-jdbcpostgresql-adapter" => %w[postgresql],
      "activerecord-jdbcsqlite3-adapter" => %w[sqlite3],
      "activerecord-import" => %w[.import on_duplicate_key_ignore on_duplicate_key_update],
      "acts-as-taggable-on" => %w[acts_as_ordered_taggable acts_as_ordered_taggable_on acts_as_taggable acts_as_taggable_on acts_as_tagger],
      "ahoy_matey" => %w[ahoy visitable],
      "amoeba" => %w[amoeba amoeba_dup],
      "anycable-rails" => %w[any_cable],
      "audited" => %w[associated_audits audited has_associated_audits],
      "aws-sdk-s3" => %w[S3],
      "axe-core-rspec" => %w[be_axe_clean],
      "axlsx_rails" => %w[axlsx],
      "azure-blob" => %w[AzureBlob],
      "azure-storage-blob" => %w[AzureStorage],
      "babosa" => %w[to_slug],
      "bcrypt" => %w[has_secure_password BCrypt],
      "breadcrumbs_on_rails" => %w[add_breadcrumb render_breadcrumbs],
      "capybara" => ["driven_by", "RSpec.feature", "type: :feature", "type: :system"],
      "capybara-playwright-driver" => %w[:playwright],
      "carrierwave" => %w[mount_uploader mount_uploaders],
      "caxlsx_rails" => %w[axlsx],
      "charlock_holmes" => %w[detect_encoding],
      "chartkick" => %w[area_chart bar_chart column_chart geo_chart line_chart pie_chart scatter_chart timeline],
      "cocoon" => %w[link_to_add_association link_to_remove_association],
      "colorize" => %w[.blue .bold .colorize .cyan .green .light_blue .light_green .light_red .red .yellow],
      "daemons" => %w[daemonize],
      "dalli" => %w[mem_cache_store],
      "decent_exposure" => %w[expose],
      # The names of the modules in "devise :database_authenticatable, :argon2".
      "devise-argon2" => %w[:argon2],
      "devise-async" => %w[:async],
      "devise-encryptable" => %w[:encryptable],
      "devise-pwned_password" => %w[:pwned_password],
      "devise-token_authenticatable" => %w[:token_authenticatable],
      "devise-two-factor" => %w[two_factor_authenticatable two_factor_backupable],
      "devise_ldap_authenticatable" => %w[ldap_authenticatable],
      "devise_uid" => %w[:uid],
      "devise_zxcvbn" => %w[:zxcvbnable],
      "doorkeeper" => %w[doorkeeper_authorize doorkeeper_token use_doorkeeper],
      "draper" => %w[decorate decorate_collection decorates_assigned],
      "dynamic_form" => %w[error_message_on error_messages_for f.error_messages],
      "eventmachine" => %w[EM. EM::],
      "faraday-digestauth" => %w[faraday-digest],
      "fog-aws" => %w[fog_credentials fog_provider],
      "font-awesome-rails" => %w[fa_icon fa_stacked_icon],
      "font-awesome-sass" => %w[icon],
      "formtastic" => %w[semantic_fields_for semantic_form_for],
      "geocoder" => %w[geocoded_by request.location request.safe_location reverse_geocoded_by],
      "globalize" => %w[translates],
      "gmail_xoauth" => %w[XOAUTH XOAUTH2],
      "goldiloader" => %w[goldiload],
      "gon" => %w[gon],
      "google-cloud-storage" => %w[GCS],
      "gretel" => %w[breadcrumb breadcrumbs crumb],
      "groupdate" => %w[group_by_day group_by_week group_by_month group_by_period group_by_hour_of_day],
      "haml" => %w[haml_template],
      "haml-rails" => %w[haml haml_template],
      "hamlit" => %w[haml haml_template],
      "hamlit-rails" => %w[haml haml_template],
      "hiredis-client" => %w[hiredis],
      "image_processing" => %w[has_one_attached has_many_attached has_rich_text],
      "jdbc-sqlite3" => %w[sqlite3],
      "jquery-rails" => %w[assert_select_jquery],
      "json_translate" => %w[translates],
      "ip2location_ruby" => %w[ip2location_lite],
      "kaminari" => [".page ", ".page(", *%w[link_to_next_page next_page page_entries_info paginate paginates_per total_pages without_count]],
      "launchy" => %w[save_and_open_email save_and_open_page save_and_open_screenshot],
      "local_time" => %w[local_date local_relative_time local_time local_time_ago],
      "magiclabs-userstamp" => %w[model_stamper stampable],
      "mailjet" => %w[mailjet_api],
      "maxminddb" => %w[geoip2],
      "mini_magick" => %w[CarrierWave::MiniMagick has_one_attached has_many_attached has_rich_text],
      "mini_racer" => %w[Runtimes::MiniRacer],
      "mjml-rails" => %w[mjml],
      "mocha" => %w[.stubs],
      "money-rails" => %w[add_monetize monetize remove_monetize to_money],
      "newrelic_rpm" => %w[newrelic],
      "oj" => ["MultiJson.use :oj", "MultiJson.use(:oj"],
      "omniauth" => %w[omniauth.auth omniauthable],
      "paper_trail" => %w[has_paper_trail set_paper_trail_whodunnit],
      "paranoia" => %w[acts_as_paranoid],
      "pg" => %w[postgresql postgis],
      "positioning" => %w[positioned],
      "prawn-rails" => %w[prawn],
      "prawn-svg" => ["svg IO.read", "svg File.read", "pdf.svg"],
      "pretender" => %w[impersonates],
      "protective" => %w[protect_if],
      "ptools" => %w[File.which],
      "rake-compiler" => %w[RbSys::ExtensionTask],
      "rabl-rails" => %w[rabl],
      "ransack" => %w[ransack search_form_for sort_link],
      "recaptcha" => %w[invisible_recaptcha_tags recaptcha_tags recaptcha_v3 verify_recaptcha],
      "record_tag_helper" => %w[content_tag_for div_for],
      "redis" => %w[redis_cache_store],
      "redis-rails" => %w[redis_store],
      "responders" => %w[respond_with],
      "rolify" => %w[add_role has_role resourcify rolify with_role],
      "route_translator" => ["localized do"],
      "rspec-activemodel-mocks" => %w[mock_model stub_model],
      "rspec-collection_matchers" => ["to have(", "to have_at_least(", "to have_at_most("],
      "rspec-expectations" => ["expect("],
      "rspec-its" => ["its("],
      "rspec-parameterized" => %w[with_them],
      "rspec_junit_formatter" => %w[RspecJunitFormatter],
      "rmagick" => %w[CarrierWave::RMagick],
      "ruby-vips" => %w[vips CarrierWave::Vips has_one_attached has_many_attached has_rich_text],
      "safely_block" => %w[safely],
      "sass-rails" => %w[:sass],
      "sassc-rails" => %w[:sass],
      "searchkick" => %w[searchkick],
      "selenium-webdriver" => %w[driven_by Capybara::Selenium :selenium :selenium_chrome :selenium_chrome_headless :selenium_headless],
      "slim" => %w[slim_template],
      "slim-rails" => %w[slim slim_template],
      "state_machines-activerecord" => %w[state_machine],
      "uglifier" => %w[uglifier],
      "unidecoder" => %w[to_ascii],
      "validates_timeliness" => %w[timeliness],
      "webmock" => %w[stub_request],
      "wicked_pdf" => %w[pdf: :pdf wicked_pdf],
      "will_paginate" => %w[paginate will_paginate],
      "wkhtmltoimage-binary" => %w[IMGKit],
      "wkhtmltopdf-binary" => %w[PDFKit WickedPdf],
      "wkhtmltopdf-binary-edge" => %w[PDFKit WickedPdf],
      "wkhtmltopdf-heroku" => %w[PDFKit WickedPdf],
      "yajl-ruby" => %w[yajl]
    }.freeze
    # Checking for each text first is faster than one pattern with all of them, because few files contain any.
    # Only the name of an adapter tells that these are used, because the words also occur in names such as "db/app.sqlite3".
    ADAPTER_ALIASES = %w[mysql2 sqlite3].freeze
    ALIAS_PATTERNS = (MENTION_ALIASES.values.flatten.uniq - ADAPTER_ALIASES).to_h do |name|
      [name, /#{'\b' if name.match?(/\A\w/)}#{Regexp.escape(name)}#{'\b' if name.match?(/\w\z/)}/]
    end.freeze
    # Gems that compile the files with these extensions.
    ASSET_GEMS = {
      ".coffee" => %w[coffee-rails coffee-script],
      ".eco" => %w[eco],
      ".ejs" => %w[ejs],
      ".es6" => %w[babel-transpiler sprockets-es6],
      ".sass" => %w[sass-rails sassc-rails],
      ".scss" => %w[sass-rails sassc-rails],
      ".shaper" => %w[csv_shaper]
    }.freeze
    # "activate :blog" is for middleman-blog, "provider :github" is for omniauth-github, and "hook_into :webmock" is for webmock.
    EXTENSION_PREFIXES = {
      "activate" => "middleman-", "driven_by" => "", "hook_into" => "", "mock_with" => "", "omniauth" => "omniauth-",
      "plugin" => "puma-plugin-", "provider" => "omniauth-", "session_store" => ""
    }.freeze
    EXTENSION_PATTERN = /\b(#{EXTENSION_PREFIXES.keys.join('|')})[\s(]+:(\w+)/.freeze
    # "connection.request :retry" is for faraday-retry.
    FARADAY_PATTERN = /\.(?:request|response|use|(?:default_)?adapter)(?: *= *| *\( *| +):(\w+)/.freeze
    # Older versions of Faraday load the library itself: "connection.adapter :excon".
    FARADAY_ADAPTER_PATTERN = /\.adapter[ (]+:(\w+)/.freeze
    # config.active_job.queue_adapter = :sneakers
    SETTING_PATTERN = /\.\w*(?:adapter|backend|compressor|delivery_method|driver|engine|framework|parser|store) *= *:(\w+)/.freeze
    # establish_connection(adapter: "sqlite3"), Savon.client(adapter: :excon)
    ADAPTER_PATTERN = /\badapter["']?(?::|\s*=>)\s*(?:["'](\w+)["']|:(\w+))/.freeze
    # DATABASE_URL=postgres://localhost/app
    DATABASE_URL_PATTERN = %r{\b(mysql2?|postg(?:res(?:ql)?|is)|sqlite3?|tinytds|trilogy)://}.freeze
    # Sequel.sqlite("app.db")
    SEQUEL_PATTERN = /\bSequel\.(mysql2?|postgres|sqlite|tinytds|trilogy)\b/.freeze
    DATABASE_DRIVERS = {
      "mysql" => "mysql2", "postgis" => "pg", "postgres" => "pg", "postgresql" => "pg", "sqlite" => "sqlite3", "tinytds" => "tiny_tds"
    }.freeze
    BUNDLE_EXEC_PATTERN = /\bbundle["', ]+exec["', ]+([\w-]+)/.freeze
    # YARD loads yard-junk for "--plugin junk".
    YARD_PLUGIN_PATTERN = /--plugin[ =]([\w-]+)/.freeze
    # Anchored on the newline because "^" is about twice as slow on large trees.
    COMMENT_LINE_PATTERN = /\n[ \t]*+#(?!\{)[^\n]*/.freeze
    # "# Made by #{Prawn::VERSION}" is either disabled code or a line of a longer string.
    COMMENT_OR_STRING_PATTERN = /\n[ \t]*+#(?!\{)(?:[^\n#]|#(?!\{))*+#\{/.freeze
    # Neither in a comment nor in "#{RUBY_VERSION}".
    RUBY_VERSION_PATTERN = /^[^\#\n]*\bRUBY_VERSION\b/.freeze
    REQUIRE_PATTERN = /
      (?:
        \brequire\s*\(?\s*["']([^"']+)["']
      |
        send\(\s*:require\s*,\s*["']([^"']+)["']
      )
    /x.freeze
    # "%w[jwt json].each { |name| require name }", also with the names elsewhere in the file or with "each(&method(:require))".
    # Only words on both sides tell that "we require a value" is not code, because taking code for text would remove a gem in use.
    VARIABLE_REQUIRE_PATTERN = /
      (?:
        (?<![.\w:"'\#])(?<![\w\#][ ]) |
        (?<=then[ ]|do[ ]|begin[ ]|else[ ]|and[ ]|or[ ]|not[ ]|return[ ]|yield[ ]|if[ ]|unless[ ]|while[ ]|until[ ]|ensure[ ]|rescue[ ]|\bKernel\.|\bself\.)
      )
      require[ \t(]+(?:[@A-Za-z_\[:%\\]|"\#\{) |
      (?<=\w[ ])require[ \t(]+(?:[@A-Za-z_][\w.:]*+(?![ ]+(?!(?:if|unless|rescue|end|and|or|while|until|do)\b)[a-z])|"\#\{) |
      \(:require[,)]
    /x.freeze
    NAME_PATTERN = %r{%[wi][\[(\{<|]([^\])\}>|]*)[\])\}>|]|["']([a-z][\w/.-]*)["']|(?<![\w:]):(?!require\b)([a-z]\w*)|\b([a-z]\w*):(?!:)}.freeze
    # A line such as "jwt json". Most sentences have other characters as well.
    LIST_OF_NAMES_PATTERN = %r{\A[\w/.,;|\s-]+\z}.freeze
    LOAD_PATTERN = /\b(?:autoload[\s(]+[:"']\w+["']?\s*,\s*|load[ (]+)["']([^"'\n]+)["']/.freeze
    # autoload :CSV, "csv"
    AUTOLOAD_PATTERN = /\bautoload[ \t(]+:\w+\s*,\s*["']([^"'\n]+)["']/.freeze
    # "ruby -rjwt app.rb", Gem.loaded_specs["jwt"], and Gem::Specification.find_by_name("jwt")
    # Other commands have an option "-r" as well. They end where another command can start.
    COMMAND_REQUIRE_PATTERN = %r{(?<![\w-])(?:cp|scp|rsync|rm|grep|egrep|rg|zip|diff|chmod|chown)[ \t](?:(?!\bruby\b|\$\()[^\n;|&"'`])*|[\s"'=]-r[ "',]*([a-z][\w/-]*)}.freeze
    # The program that Ruby code runs: system("sass a.scss"), IO.popen(["sass", path]), and spawn({ "A" => "1" }, "sass").
    PROGRAM_PATTERN = /\b(?:system|exec|spawn|sh|run|capture2e?|capture3|popen(?:2e?|3)?)[ (]+(?:\{[^}\n]*\},[ ]*)?\[?["']([a-z][\w.-]*)/.freeze
    SHELL_PATTERN = /(?:`|%x[({\[])([a-z][\w.-]*)/.freeze
    GEM_LOOKUP_PATTERN = /\b(?:loaded_specs(?:\[|&?\.\w+\??[ (]+)|find_by_name[ (]+|rubygems\.find_name[ (]+)["']([\w.-]+)["']/.freeze
    CONSTANT_PATTERN = /\b(?:[A-Z][A-Za-z0-9_]*)(?:::[A-Z][A-Za-z0-9_]*)*\b/.freeze
    # Calls at the start of a line, such as class-level declarations, calls with a receiver, and calls in templates,
    # such as "<%= active_link_to" and "%li= active_link_to".
    METHOD_PATTERN = /(?:\n[ \t]*+|\.|(?:=|<%-?)[ \t]*+)([a-z][a-z0-9]*+_\w+)/.freeze
    # The names of RSpec matchers: "expect(page).to have_tag(:p)".
    MATCHER_PATTERN = /\b(?:to|not_to|to_not|should|should_not)[ (]+([a-z][a-z0-9]*+_\w+)/.freeze
    # RSpec, rspec-rails, and Capybara have these. Other gems define methods with the same names, such as "redirect_to".
    STANDARD_MATCHERS = %w[
      be_a be_a_kind_of be_a_new be_an be_an_instance_of be_between be_falsey be_falsy be_instance_of be_kind_of be_new_record be_nil
      be_routable be_truthy be_valid be_within contain_exactly end_with enqueue_email enqueue_job enqueue_mail have_all_of_selectors
      have_ancestor have_any_of_selectors have_attributes have_been_enqueued have_been_performed have_broadcasted_to have_button
      have_checked_field have_css have_current_path have_element have_enqueued_email have_enqueued_job have_enqueued_mail have_field
      have_http_status have_link have_none_of_selectors have_performed_job have_received have_rendered have_select have_selector
      have_sibling have_style have_table have_text have_content have_title have_unchecked_field have_xpath match_array match_regex
      match_selector match_style perform_job raise_error raise_exception receive_message_chain receive_messages redirect_to
      render_template respond_to route_to send_email start_with throw_symbol yield_control yield_successive_args yield_with_args
      yield_with_no_args
    ].freeze
    # A call with the lines that follow a trailing comma.
    VALIDATES_PATTERN = /\n[ \t]*+validates!?\b((?:[^\n]*,[ \t]*\n)*[^\n]*)/.freeze
    # The name of a validator in a module has quotes, as in "valid_email_2/email": true.
    OPTION_PATTERN = %r{\b([a-z][\w/]*)["']?(?::(?!:)|\s*=>)}.freeze
    GEMSPEC_DEPENDENCY_PATTERN = /\badd_(?:runtime_|development_)?dependency\s*\(?\s*["']([\w.-]+)["']/.freeze

    # Paths relative to the project. A directory such as app/features belongs to the application.
    TEST_PATTERN = %r{\A(?!(?:.*/)?(?:app|lib)/)(?:.*/)?(?:spec|test|features)/}.freeze

    # These scripts may run without the bundle, and do not tell what the application is made of.
    def self.for_ci?(path, project_root)
      CI_DIRECTORIES.intersect?(path.delete_prefix("#{project_root}/").split("/"))
    end

    def self.tokens(path)
      tokens_in(File.read(path, encoding: "utf-8").scrub)
    end

    # Ruby cannot run a file with an unknown encoding in its magic comment, so there is nothing to find in it.
    def self.tokens_in(content)
      Ripper.lex(content)
    rescue ArgumentError
      []
    end

    class Snapshot
      attr_reader :requires, :constants, :dependency_names, :mentions, :method_names, :matchers, :files, :unreadable, :constants_by_file,
                  :methods_by_file

      def initialize(requires:, constants:, dependency_names:, files:, mentions: Set.new, method_names: Set.new,
                     matchers: Set.new, require_locations: [], unreadable: [], constants_by_file: {}, methods_by_file: {}, outside_tests: nil, programs: Set.new)
        @requires = requires
        @constants = constants
        @dependency_names = dependency_names
        @mentions = mentions
        @method_names = method_names
        @matchers = matchers
        @files = files
        @unreadable = unreadable
        @constants_by_file = constants_by_file
        @methods_by_file = methods_by_file
        @outside_tests = outside_tests
        @programs = programs
        @require_locations = require_locations
        @require_index = expand_prefixes(requires, "/").to_set
        @constant_index = constant_index
        @mention_index = mentions.to_set { |name| mention_key(name) }
        @sorted_method_names = method_names.sort
      end

      # The same without the files of the tests.
      def outside_tests
        @outside_tests&.call
      end

      def require_used?(candidates)
        Array(candidates).any? { |candidate| @require_index.include?(candidate) }
      end

      # Finds the first require of a library, as [feature, path], unless the project has a file of that name itself.
      # The block decides about a feature below one of the libraries, which may belong to another gem.
      # +only+ limits the files.
      def required_feature(libraries, only: nil)
        @require_locations.find do |feature, path|
          (libraries.include?(feature) || (feature.start_with?(*libraries.map { |library| "#{library}/" }) && yield(feature))) &&
            (only.nil? || only.call(path)) && files.none? { |file| file.end_with?("/#{feature}.rb") } && executed?(feature, path)
        end
      end

      def constant_used?(candidates)
        candidates.any? { |candidate| @constant_index.include?(constant_key(candidate)) }
      end

      def mentioned?(gem_name)
        # "adapter: postgis" is for activerecord-postgis-adapter.
        [gem_name, *gem_name[/\Aactiverecord-(.+)-adapter\z/, 1], *MENTION_ALIASES[gem_name]].any? { |name| @mention_index.include?(mention_key(name)) }
      end

      # Calls such as "attr_encrypted :token" and "nested_form_for" carry the name of their gem.
      def called?(gem_name)
        name = gem_name.tr("-", "_")
        return true if method_names.include?(name)

        # Names of a single word, such as "form", are part of many methods.
        prefix = "#{name}_"
        name.include?("_") && @sorted_method_names.bsearch { |method_name| method_name >= prefix }.to_s.start_with?(prefix)
      end

      # Not for the name of a gem, because "git" is a program that does not come from the gem git.
      def runs?(executable)
        mentioned?(executable) || @programs.include?(executable)
      end

      def dependency_used?(gem_name)
        dependency_names.include?(gem_name)
      end

      private

      # Source code inside a string, such as a test fixture, is not run. Templates cannot be tokenized as Ruby.
      def executed?(feature, path)
        return true unless File.extname(path) == ".rb"

        tokens = CodeScanner.tokens(path).reject { |token| token[1] == :on_sp }
        tokens.each_with_index.any? do |(_position, type, text), index|
          length = { "require" => 3, "autoload" => 6 }[text] if type == :on_ident
          length && tokens[index + 1, length].any? { |token| token[1..2] == [:on_tstring_content, feature] }
        end
      end

      # "Mail::Message" also proves that "Mail" is used.
      def expand_prefixes(names, separator)
        names.flat_map do |name|
          segments = name.split(separator)
          segments.each_index.map { |index| segments[0..index].join(separator) }
        end
      end

      # The keys of "Mail::Message" are "mail" and "mailmessage". There are thousands of constants, so this is a single step.
      def constant_index
        constants.each_with_object(Set.new) do |name, index|
          key = +""
          name.split("::") { |segment| index << (key << constant_key(segment)).dup }
        end
      end

      # Gem names do not reveal acronym casing, so "httparty" has to match HTTParty.
      def constant_key(name)
        name.delete("_:").downcase
      end

      def mention_key(name)
        name.tr("_", "-").downcase
      end
    end

    # Looks only for the aliases of +gem_names+ when they are given, because that takes a large part of the time.
    def initialize(config, gem_names: MENTION_ALIASES.keys)
      @config = config
      @alias_patterns = ALIAS_PATTERNS.slice(*gem_names, *MENTION_ALIASES.values_at(*gem_names).flatten)
      # One file for each extension is enough.
      @asset_files = {}
      @unreadable = []
      @followed = Set.new
    end

    def scan
      files = scan_files
      payloads = scan_in_processes(files)
      constants = constants_in_erb
      mentions = [*mention_files.flat_map { |path| scan_mentions(path) }, *root_glob(COMMAND_FILES).flat_map { |path| scan_commands(path) },
                  *asset_gems, *gems_with_files, *plugins_in_files]
      outside_tests = lambda do
        snapshot_of(payloads.reject { |payload| test?(payload.fetch(:path)) }, files.reject { |path| test?(path) }, constants, mentions)
      end
      snapshot_of(payloads, files, constants, mentions, outside_tests: outside_tests)
    end

    private

    attr_reader :config

    def test?(path)
      path.start_with?("#{config.project_root}/") && path.delete_prefix("#{config.project_root}/").match?(TEST_PATTERN)
    end

    def snapshot_of(payloads, files, constants, mentions, **others)
      Snapshot.new(
        requires: collect(payloads, :requires) | collect(payloads, :listed_requires),
        constants: collect(payloads, :constants).merge(constants),
        dependency_names: collect(payloads, :dependency_names),
        mentions: collect(payloads, :mentions).merge(mentions),
        method_names: collect(payloads, :method_names),
        matchers: collect(payloads, :matchers),
        programs: collect(payloads, :programs),
        files: files,
        require_locations: require_locations(payloads),
        constants_by_file: payloads.to_h { |payload| [payload.fetch(:path), payload.fetch(:constants)] },
        methods_by_file: payloads.to_h { |payload| [payload.fetch(:path), payload.fetch(:method_names)] },
        # A link to a file that does not exist hides nothing.
        unreadable: @unreadable + (files - payloads.map { |payload| payload.fetch(:path) }).select { |path| File.file?(path) },
        **others
      )
    end

    def collect(payloads, key)
      payloads.each_with_object(Set.new) { |payload, values| values.merge(payload.fetch(key)) }
    end

    # Files that rescue LoadError or ask for the version of Ruby cope with a library that is not there,
    # and the templates of generators are for other files.
    def require_locations(payloads)
      payloads.reject { |payload| payload.fetch(:standalone) }.flat_map do |payload|
        payload.fetch(:requires).map { |feature| [feature, payload.fetch(:path)] }
      end
    end

    def scan_files
      extra = config.scan_dirs.map { |dir| File.expand_path(dir, config.project_root) }
      ([config.project_root, *extra].flat_map { |dir| source_files_in(dir) } + root_glob("Gemfile")).uniq
    end

    def scan_in_processes(files)
      count = [Etc.nprocessors, MAX_PROCESSES, files.length / MIN_FILES_PER_PROCESS].min
      return scan_all(files) if count < 2 || !Process.respond_to?(:fork)

      files.each_slice((files.length / count.to_f).ceil).map { |slice| [slice, *fork_scan(slice)] }.flat_map do |slice, reader, pid|
        result = reader.read
        _pid, status = Process.wait2(pid)
        status.success? ? Marshal.load(result) : scan_all(slice)
      ensure
        reader.close
      end
    end

    def fork_scan(files)
      reader, writer = IO.pipe(binmode: true)
      pid = fork do
        done = false
        reader.close
        writer.write(Marshal.dump(scan_all(files)))
        writer.close
        done = true
      ensure
        # Leaves out at_exit handlers, which belong to the parent.
        exit!(done)
      end
      writer.close
      [reader, pid]
    end

    def scan_all(files)
      files.filter_map { |path| scan_file(path) }
    end

    # The extension is checked first because it saves asking the file system about most entries.
    def source_files_in(directory)
      # Without this permission, the names of the files are known, but not their contents.
      @unreadable << directory unless File.executable?(directory)
      Dir.children(directory).sort.flat_map do |name|
        path = "#{directory}/#{name}"
        extension = File.directory?(path) ? "" : File.extname(name)
        next [path] if SCAN_EXTENSIONS.include?(extension)

        if ASSET_GEMS.key?(extension)
          @asset_files[extension] ||= path
          next []
        end
        pruned?(path) ? [] : source_files_at(path)
      end
    rescue SystemCallError
      @unreadable << directory
      []
    end

    def source_files_at(path)
      return ruby_script?(path) ? [path] : [] unless File.directory?(path)

      return source_files_in(path) unless File.symlink?(path)

      target = "#{File.realpath(path)}/"
      root = "#{File.realpath(config.project_root)}/"
      @unreadable << path unless target.start_with?(root)
      follow?(target, root) ? source_files_in(path) : []
    end

    # Most directories of the project are read where they belong. Others, such as those in vendor, only count when code links to them.
    def follow?(target, root)
      return false if !target.start_with?(root) || target == root || "/#{target.delete_prefix(root)}".match?(INSTALLED_GEMS_PATTERN)

      left_out = Pathname(target.delete_prefix(root)).ascend.any? { |part| pruned?("#{config.project_root}/#{part.to_s.chomp('/')}") }
      left_out && @followed.add?(target)
    end

    # Commands in directories such as bin and script often have no extension.
    def ruby_script?(path)
      return File.file?(path) if RUBY_FILE_NAMES.include?(File.basename(path))

      File.extname(path).empty? && File.file?(path) && File.open(path, "rb") { |file| file.gets("\n", 100) }.to_s.match?(/\A#!.*ruby/)
    rescue SystemCallError
      false
    end

    def pruned?(path)
      name = File.basename(path)
      (name.start_with?(".") && !CI_DIRECTORIES.include?(name)) || installed_gem?(path) ||
        (PRUNED_DIRECTORIES.include?(name) && !path.delete_prefix("#{config.project_root}/").match?(OWN_CODE_PATTERN)) ||
        (PRUNED_ROOT_DIRECTORIES.include?(name) && File.dirname(path) == config.project_root)
    end

    # The project itself can lie in such a directory, together with other directories to scan.
    def installed_gem?(path)
      root = "#{config.project_root}/"
      return "/#{path.delete_prefix(root)}/".match?(INSTALLED_GEMS_PATTERN) if path.start_with?(root)

      "#{path}/".match?(INSTALLED_GEMS_PATTERN) && !root.match?(INSTALLED_GEMS_PATTERN)
    end

    # gemxray's own config names gems to ignore them, which is not a sign of usage.
    def mention_files
      own_configs = [*Config::CONFIG_PATHS, File.basename(config.config_path)]
      root_glob(MENTION_FILES).reject { |path| own_configs.include?(File.basename(path)) }
    end

    def asset_gems
      ASSET_GEMS.values_at(*@asset_files.keys).flatten
    end

    def gems_with_files
      GEM_FILES.select { |_name, (path, setting)| root_glob(path).any? { |file| read_source(file).to_s.match?(setting) } }.keys
    end

    def constants_in_erb
      root_glob(ERB_FILES).reject { |path| path.include?("/config/locales/") }.flat_map do |path|
        content = read_source(path).to_s
        content.scan(ERB_PATTERN).flat_map { |(code)| code.scan(CONSTANT_PATTERN) } + content.scan(CLASS_VALUE_PATTERN).flatten
      end
    end

    def plugins_in_files
      PLUGIN_FILES.flat_map do |prefix, pattern|
        root_glob(pattern).flat_map { |path| scan_mentions(path) }.flat_map { |name| [name, "#{prefix}#{name}"] }
      end
    end

    def root_glob(patterns)
      Dir.glob(patterns, base: config.project_root)
         .map { |path| File.join(config.project_root, path) }
         .select { |path| File.file?(path) }
    end

    def scan_file(path)
      content = read_source(path)
      return unless content

      standalone = standalone?(content, path)
      content = strip_comment_lines(content) if ruby_file?(path)
      {
        path: path,
        standalone: standalone,
        method_names: content.scan(METHOD_PATTERN).flatten.uniq,
        matchers: ruby_file?(path) ? content.scan(MATCHER_PATTERN).flatten.uniq - STANDARD_MATCHERS : [],
        programs: ruby_file?(path) ? programs_in(content) : [],
        requires: extract_requires(content),
        listed_requires: path == config.gemfile_path ? [] : listed_requires_in(content),
        # Most files share their constants, and Marshal writes the same object only once.
        constants: content.scan(CONSTANT_PATTERN).uniq.map(&:-@) + validators_in(content),
        dependency_names: content.scan(GEMSPEC_DEPENDENCY_PATTERN).flatten,
        mentions: mentions_in(content, path)
      }
    end

    def standalone?(content, path)
      content.include?("LoadError") || (content.include?("RUBY_VERSION") && content.match?(RUBY_VERSION_PATTERN)) ||
        path.delete_prefix(config.project_root).match?(%r{/generators/.*/templates/}) || self.class.for_ci?(path, config.project_root)
    end

    def mentions_in(content, path)
      [
        *(aliases_in(content) unless path == config.gemfile_path),
        *extensions_in(content), *faraday_extensions_in(content), *adapters_in(content), *settings_in(content),
        *yard_plugins_in(content), *commands_in(content), *lookups_in(content), File.extname(path).delete_prefix(".")
      ]
    end

    # Searching for a plain word first is much faster than the pattern.
    def lookups_in(content)
      %w[loaded_specs find_by_name rubygems.find_name].any? { |call| content.include?(call) } ? content.scan(GEM_LOOKUP_PATTERN).flatten : []
    end

    # Rails turns "validates :contact, email: true" into EmailValidator.
    def validators_in(content)
      return [] unless content.include?("validates")

      content.scan(VALIDATES_PATTERN).flatten.flat_map { |arguments| arguments.scan(OPTION_PATTERN).flatten }.uniq
             .map { |name| "#{name.gsub('/', '::')}Validator" }
    end

    def extensions_in(content)
      return [] unless EXTENSION_PREFIXES.each_key.any? { |call| content.include?(call) }

      # "plugin :rodauth" loads a file for Roda, which is part of the gem of that name.
      content.scan(EXTENSION_PATTERN).flat_map { |call, name| ["#{EXTENSION_PREFIXES.fetch(call)}#{name}", *(name if call == "plugin")] }
    end

    def yard_plugins_in(content)
      content.scan(YARD_PLUGIN_PATTERN).map { |(name)| "yard-#{name}" }
    end

    def settings_in(content)
      content.include?("= :") ? content.scan(SETTING_PATTERN).flatten : []
    end

    def faraday_extensions_in(content)
      content.scan(FARADAY_PATTERN).map { |(name)| "faraday-#{name}" }
    end

    # The first checks are much faster, and few files contain these words.
    def adapters_in(content)
      names = [
        *(content.scan(ADAPTER_PATTERN).flatten.compact + content.scan(FARADAY_ADAPTER_PATTERN).flatten if content.include?("adapter")),
        *(content.scan(DATABASE_URL_PATTERN).flatten if content.include?("://")),
        *(content.scan(SEQUEL_PATTERN).flatten if content.include?("Sequel."))
      ]
      names + DATABASE_DRIVERS.values_at(*names).compact
    end

    def aliases_in(content)
      @alias_patterns.filter_map { |name, pattern| name if content.include?(name) && content.match?(pattern) }
    end

    def scan_mentions(path)
      content = read_source(path)
      return [] unless content

      name = File.basename(path).delete_prefix(".")
      strip_comment_lines(content).scan(MENTION_PATTERN).uniq + yard_plugins_in(content) + commands_in(content) + adapters_in(content) << File.basename(name, ".*")
    end

    # The npm package i18n-js works with the files that the gem of the same name exports.
    def scan_commands(path)
      content = strip_comment_lines(read_source(path).to_s)
      commands_in(content) + adapters_in(content) + content.scan(/"(i18n-js)"\s*:/).flatten
    end

    def commands_in(content)
      (content.include?("bundle") ? content.scan(BUNDLE_EXEC_PATTERN).flatten : []) + (content.include?("-r") ? required_by_commands(content) : [])
    end

    def programs_in(content)
      in_shell = content.include?("`") || content.include?("%x") ? content.scan(SHELL_PATTERN) : []
      (content.scan(PROGRAM_PATTERN) + in_shell).flatten.uniq
    end

    # "-rnet/ftp/list" is for net-ftp-list, and "-rbundler/setup" is for bundler.
    def required_by_commands(content)
      content.scan(COMMAND_REQUIRE_PATTERN).flatten.compact.flat_map { |feature| [feature.tr("/", "-"), feature[/[^\/]+/]] }
    end

    def strip_comment_lines(content)
      text = "\n#{content}"
      return text.gsub(COMMENT_LINE_PATTERN, "\n") unless content.include?('#{') && text.match?(COMMENT_OR_STRING_PATTERN)

      comments = Ripper.lex(content).filter_map { |(line, _column), type| line if type == :on_comment }.to_set
      kept = content.lines.each.with_index(1).map { |line, number| comments.include?(number) && line.match?(/\A[ \t]*#/) ? "\n" : line }
      "\n#{kept.join}"
    rescue ArgumentError
      # "# coding: is set below" in a file that is not Ruby
      text.gsub(COMMENT_LINE_PATTERN, "\n")
    end

    def ruby_file?(path)
      extension = File.extname(path)
      extension.empty? || RUBY_EXTENSIONS.include?(extension)
    end

    def read_source(path)
      File.read(path, encoding: "utf-8").scrub
    rescue SystemCallError
      nil
    end

    def listed_requires_in(content)
      loaded = content.match?(/load[ (]/) ? content.scan(LOAD_PATTERN).flatten.map { |path| path.delete_suffix(".rb") } : []
      return loaded unless content.include?("require") && content.match?(VARIABLE_REQUIRE_PATTERN)

      loaded + names_in(content) + names_in_literals(content)
    end

    def names_in(content)
      content.scan(NAME_PATTERN).flatten.compact.flat_map(&:split)
    end

    # The pattern alone takes the quote in "it's" and the bracket in "%w[" for the start of a list, and misses the names after it.
    def names_in_literals(content)
      previous = nil
      self.class.tokens_in(content).flat_map do |_position, type, text|
        symbol = previous == :on_symbeg
        previous = type
        next [text.chomp(":")] - ["require"] if symbol || type == :on_label
        next [] unless type == :on_tstring_content

        text.lines.flat_map { |line| line.match?(LIST_OF_NAMES_PATTERN) ? line.scan(/[^\s,;|]+/) : names_in(line) }
      end
    end

    def extract_requires(content)
      content.scan(REQUIRE_PATTERN).map { |left, right| left || right }.compact + content.scan(AUTOLOAD_PATTERN).flatten
    end
  end
end
