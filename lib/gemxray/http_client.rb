# frozen_string_literal: true

require "digest/sha2"
require "fileutils"
require "json"
require "net/http"
require "uri"

module GemXray
  # Shared by every analyzer so that connections, responses, and failures are handled in one place.
  class HttpClient
    MAX_REDIRECTS = 5
    MAX_ATTEMPTS = 2
    # An overloaded server needs a moment, but nobody should wait long for one that is down.
    RETRY_DELAY = 0.5
    # So many failures in a row mean that a server cannot be reached at all.
    MAX_UNANSWERED = 5
    TIMEOUT = 10
    GITHUB_API_HOST = "api.github.com"
    RATE_LIMITED = "rate limit exceeded"
    GITHUB_RATE_LIMIT = [GITHUB_API_HOST, RATE_LIMITED].freeze
    CACHEABLE_CODES = [200, 404].freeze
    # This host has static files only and answers 403 for the ones that do not exist.
    INDEX_HOST = "index.rubygems.org"
    # https://guides.rubygems.org/rubygems-org-rate-limits/ allows 10 requests per second.
    MIN_INTERVALS = { "rubygems.org" => 0.11 }.freeze

    Response = Struct.new(:code, :body, :error, :etag, keyword_init: true) do
      def success?
        (200..299).cover?(code)
      end

      def not_found?
        code == 404
      end

      def json
        JSON.parse(body) if success?
      rescue JSON::ParserError
        nil
      end
    end

    # Net::HTTP itself only considers http_proxy, even for HTTPS.
    def self.start(uri, **options, &block)
      proxy = uri.find_proxy
      credentials = [proxy&.user, proxy&.password].map { |value| value && URI.decode_www_form_component(value) }
      Net::HTTP.start(uri.host, uri.port, proxy ? proxy.host : :ENV, proxy&.port, *credentials,
                      use_ssl: uri.scheme == "https", **options, &block)
    end

    # Whether a server accepts connections. What it thinks of a certificate or a proxy does not matter.
    def self.answers?(uri)
      start(uri, open_timeout: TIMEOUT) { true }
    rescue OpenSSL::SSL::SSLError, Net::ProtocolError
      true
    rescue SystemCallError, SocketError, IOError, Timeout::Error
      false
    end

    def initialize(cache_dir: Cache.directory("http"), cache_ttl: 0)
      @cache_dir = cache_dir
      @cache_ttl = cache_ttl
      @mutex = Mutex.new
      @entries = {}
      @connections = Hash.new { |hash, key| hash[key] = [] }
      @next_slots = {}
      @failures = Hash.new(0)
      @blocked_hosts = {}
      @unanswered = Hash.new(0)
      @reachable = {}
      @reachable_lock = Mutex.new
    end

    # To be asked before RubyGems downloads something. It waits for a minute when a server does not answer, several times
    # for every gem, and cannot be interrupted on Ruby 4.0. Its proxy can also be in ~/.gemrc.
    def reachable?(uri)
      return true if !uri.scheme.start_with?("http") || Gem.configuration[:http_proxy]

      @reachable_lock.synchronize { @reachable.fetch(uri.host) { |host| @reachable[host] = self.class.answers?(uri) } }
    end

    def get(url, token: nil)
      entry = @mutex.synchronize { @entries[url] ||= { lock: Mutex.new, response: nil } }
      entry[:lock].synchronize do
        entry[:response] ||= read_cache(url) || fetch(url, token).tap { |response| write_cache(url, response) }
      end
    end

    # Like get, but replaces what the cache has.
    def refresh(url)
      entry = @mutex.synchronize { @entries[url] ||= { lock: Mutex.new, response: nil } }
      entry[:lock].synchronize { entry[:response] = fetch(url, nil).tap { |response| write_cache(url, response) } }
    end

    # Past the cache, for callers that keep what they made of the response. With the ETag of an earlier response, the code
    # is 304 when nothing changed since then.
    def download(url, etag: nil)
      fetch(url, nil, etag)
    end

    # Requests that produced no usable answer, as { [host, reason] => count }.
    def failures
      @mutex.synchronize { @failures.dup }
    end

    def failure_messages
      failures.map do |(host, reason), count|
        hint = "; set GITHUB_TOKEN to raise the limit" if [host, reason] == GITHUB_RATE_LIMIT
        "results may be incomplete, failed lookups on #{host}: #{count} (#{reason}#{hint})"
      end
    end

    def close
      @mutex.synchronize do
        @connections.each_value { |pool| pool.each { |connection| connection.finish if connection.started? } }
        @connections.clear
      end
    end

    private

    attr_reader :cache_dir, :cache_ttl

    def fetch(url, token, etag = nil)
      uri = URI(url)
      MAX_REDIRECTS.times do
        response = request(uri, token, etag)
        return response if response.is_a?(Response)

        uri = URI.join(uri, response)
      end
      failure(uri.host, "too many redirects")
    rescue URI::Error => e
      failure(url, e.message)
    end

    # Returns a Response, or the target URL of a redirect.
    def request(uri, token, etag)
      blocked = @mutex.synchronize { @blocked_hosts[uri.host] }
      return failure(uri.host, blocked) if blocked

      raw = perform(uri, token, etag)
      @mutex.synchronize { @unanswered.delete(uri.host) }
      location = raw["location"]
      return location if raw.code.start_with?("3") && location

      interpret(uri.host, raw)
    rescue SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError => e
      @mutex.synchronize { @blocked_hosts[uri.host] ||= e.message if (@unanswered[uri.host] += 1) >= MAX_UNANSWERED }
      failure(uri.host, e.message)
    end

    def interpret(host, raw)
      code = raw.code.to_i
      code = 404 if code == 403 && host == INDEX_HOST
      return Response.new(code: code, body: raw.body, etag: raw["etag"]) if (200..299).cover?(code) || [304, 404].include?(code)
      return failure(host, "HTTP #{code}", code: code) unless rate_limited?(raw)

      # Every further request would be refused too, so stop asking.
      @mutex.synchronize { @blocked_hosts[host] = RATE_LIMITED }
      failure(host, RATE_LIMITED, code: code)
    end

    def rate_limited?(raw)
      raw.code == "429" || (raw.code == "403" && (raw["x-ratelimit-remaining"] == "0" || raw["retry-after"]))
    end

    def failure(host, reason, code: nil)
      @mutex.synchronize { @failures[[host, reason]] += 1 }
      Response.new(code: code, error: reason)
    end

    def perform(uri, token, etag)
      attempts = 0
      loop do
        attempts += 1
        throttle(uri.host)
        response = with_connection(uri) { |connection| connection.request(build_request(uri, token, etag)) }
        return response unless response.is_a?(Net::HTTPServerError) && attempts < MAX_ATTEMPTS

        sleep(RETRY_DELAY)
      rescue Net::OpenTimeout
        raise
      rescue SystemCallError, IOError, Timeout::Error
        raise if attempts >= MAX_ATTEMPTS

        sleep(RETRY_DELAY)
      end
    end

    def build_request(uri, token, etag)
      Net::HTTP::Get.new(uri).tap do |request|
        request["User-Agent"] = "gemxray/#{VERSION}"
        request["If-None-Match"] = etag if etag
        next unless uri.host == GITHUB_API_HOST

        request["Accept"] = "application/vnd.github+json"
        request["Authorization"] = "Bearer #{token}" unless token.to_s.empty?
      end
    end

    # A connection that raised is dropped instead of being returned to the pool.
    def with_connection(uri)
      key = [uri.host, uri.port, uri.scheme]
      connection = @mutex.synchronize { @connections[key].pop } || connect(uri)
      result = yield connection
      @mutex.synchronize { @connections[key].push(connection) }
      result
    end

    def connect(uri)
      self.class.start(uri, open_timeout: TIMEOUT, read_timeout: TIMEOUT)
    end

    def throttle(host)
      interval = MIN_INTERVALS[host]
      return unless interval

      delay = @mutex.synchronize do
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        slot = [@next_slots.fetch(host, now), now].max
        @next_slots[host] = slot + interval
        slot - now
      end
      sleep(delay) if delay.positive?
    end

    def read_cache(url)
      path = cache_path(url)
      return unless cache_ttl.positive? && File.exist?(path) && Time.now - File.mtime(path) < cache_ttl

      payload = JSON.parse(File.read(path, encoding: "utf-8"))
      body = payload.fetch("body")
      Response.new(code: payload.fetch("code"), body: payload["binary"] ? body.unpack1("m0") : body)
    rescue SystemCallError, JSON::ParserError, KeyError, ArgumentError
      nil
    end

    # Written through a temporary file so that a concurrent run never reads half a response.
    def write_cache(url, response)
      return unless cache_ttl.positive? && CACHEABLE_CODES.include?(response.code)

      body = response.body.dup.force_encoding("utf-8")
      content = body.valid_encoding? ? { body: body } : { body: [body].pack("m0"), binary: true }

      FileUtils.mkdir_p(cache_dir)
      path = cache_path(url)
      temporary = "#{path}.#{Process.pid}.#{Thread.current.object_id}"
      File.write(temporary, JSON.generate(code: response.code, **content))
      File.rename(temporary, path)
    rescue SystemCallError
      nil
    end

    def cache_path(url)
      File.join(cache_dir, "#{Digest::SHA256.hexdigest(url)}.json")
    end
  end
end
