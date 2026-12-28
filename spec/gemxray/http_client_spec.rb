# frozen_string_literal: true

require "socket"

RSpec.describe GemXray::HttpClient do
  # A real server, so that connection handling is exercised instead of mocked.
  def with_server(routes)
    server = TCPServer.new("127.0.0.1", 0)
    requests = Queue.new
    connections = Queue.new
    thread = Thread.new do
      loop do
        socket = server.accept
        connections << true
        Thread.new { serve(socket, routes, requests) }
      end
    end
    yield "http://127.0.0.1:#{server.addr[1]}", requests, connections
  ensure
    thread&.kill
    server&.close
  end

  def serve(socket, routes, requests)
    while (line = socket.gets)
      path = line.split[1]
      headers = {}
      while (header = socket.gets.chomp) != ""
        name, value = header.split(": ", 2)
        headers[name.downcase] = value
      end
      requests << [path, headers]
      code, body, extra = routes.fetch(path, [404, ""])
      lines = ["HTTP/1.1 #{code} X", "Content-Length: #{body.bytesize}", *extra]
      socket.write("#{lines.join("\r\n")}\r\n\r\n#{body}")
    end
  rescue SystemCallError, IOError
    nil
  end

  before { allow(Net::HTTP).to receive(:start).and_call_original }

  let(:client) { described_class.new }

  after { client.close }

  it "requests each URL once and reuses the connection" do
    with_server("/a" => [200, '{"x":1}'], "/b" => [200, "b"]) do |base, requests, connections|
      expect(client.get("#{base}/a").json).to eq("x" => 1)
      client.get("#{base}/a")
      expect(client.get("#{base}/b").body).to eq("b")

      expect(requests.size).to eq(2)
      expect(connections.size).to eq(1)
    end
  end

  it "connects through the proxy of the environment" do
    names = %w[http_proxy https_proxy no_proxy HTTP_PROXY HTTPS_PROXY NO_PROXY]
    saved = names.to_h { |name| [name, ENV.delete(name)] }
    with_server({}) do |base, requests|
      { "https_proxy" => "one.test", "http_proxy" => "two.test" }.each do |name, host|
        # Windows does not distinguish between upper and lower case here.
        names.each { |other| ENV.delete(other) }
        ENV[name] = base.sub("//", "//me:p%40ss@")
        described_class.new.get("https://#{host}/a")

        path, headers = requests.pop(true)
        expect([path, headers["proxy-authorization"]]).to eq(["#{host}:443", "Basic #{['me:p@ss'].pack('m0')}"])
        requests.clear
      end
    end
  ensure
    ENV.update(saved)
  end

  it "makes concurrent callers of one URL share a single request" do
    with_server("/a" => [200, "a"]) do |base, requests|
      bodies = Array.new(5) { Thread.new { client.get("#{base}/a").body } }.map(&:value)

      expect(bodies).to eq(["a"] * 5)
      expect(requests.size).to eq(1)
    end
  end

  it "follows redirects" do
    with_server("/old" => [301, "", ["Location: /new"]], "/new" => [200, "moved"]) do |base|
      expect(client.get("#{base}/old").body).to eq("moved")
    end
  end

  it "gives up on redirect loops" do
    with_server("/loop" => [302, "", ["Location: /loop"]]) do |base|
      expect(client.get("#{base}/loop").error).to eq("too many redirects")
    end
  end

  it "treats 404 as an answer rather than a failure" do
    with_server({}) do |base|
      expect(client.get("#{base}/none")).to be_not_found
      expect(client.failures).to be_empty
    end
  end

  it "stops contacting a host after it reports rate limiting" do
    limited = [403, "", ["X-RateLimit-Remaining: 0"]]
    with_server("/a" => limited, "/b" => limited) do |base, requests|
      expect(client.get("#{base}/a").error).to eq("rate limit exceeded")
      expect(client.get("#{base}/b").error).to eq("rate limit exceeded")

      expect(requests.size).to eq(1)
      expect(client.failures).to eq(["127.0.0.1", "rate limit exceeded"] => 2)
    end
  end

  it "stops contacting GitHub when it asks to slow down" do
    with_server("/a" => [403, "", ["Retry-After: 60"]], "/b" => [200, "ok"]) do |base, requests|
      expect(client.get("#{base}/a").error).to eq("rate limit exceeded")
      expect(client.get("#{base}/b").error).to eq("rate limit exceeded")
      expect(requests.size).to eq(1)
    end
  end

  it "keeps contacting a host that only refuses one address" do
    with_server("/a" => [403, "", ["X-RateLimit-Remaining: 10"]], "/b" => [200, "ok"]) do |base|
      expect(client.get("#{base}/a").error).to eq("HTTP 403")
      expect(client.get("#{base}/b").body).to eq("ok")
    end
  end

  it "tries once more after an error of the server, but not after other refusals" do
    routes = { "/down" => [503, ""], "/refused" => [400, ""] }
    recovering = [[502, ""], [200, "ok"]]
    allow(routes).to receive(:fetch).and_call_original
    allow(routes).to receive(:fetch).with("/unsteady", anything) { recovering.shift }
    with_server(routes) do |base, requests|
      expect(client.get("#{base}/unsteady").body).to eq("ok")
      expect(client.failures).to be_empty
      expect(client.get("#{base}/down").error).to eq("HTTP 503")
      expect(client.get("#{base}/refused").error).to eq("HTTP 400")

      expect(Array.new(requests.size) { requests.pop.first }.tally).to eq("/unsteady" => 2, "/down" => 2, "/refused" => 1)
      expect(client.failures).to eq(["127.0.0.1", "HTTP 503"] => 1, ["127.0.0.1", "HTTP 400"] => 1)
    end
  end

  it "does not send the GitHub token to other hosts" do
    with_server("/a" => [200, ""]) do |base, requests|
      client.get("#{base}/a", token: "secret")

      expect(requests.pop.last).not_to have_key("authorization")
    end
  end

  it "sends the token to GitHub if there is one" do
    stub_const("GemXray::HttpClient::GITHUB_API_HOST", "127.0.0.1")
    with_server({}) do |base, requests|
      client.get("#{base}/a", token: "secret")
      client.get("#{base}/b", token: "")
      client.get("#{base}/c")

      expect(Array.new(3) { requests.pop.last["authorization"] }).to eq(["Bearer secret", nil, nil])
    end
  end

  it "keeps to the limit of RubyGems.org" do
    stub_const("GemXray::HttpClient::MIN_INTERVALS", { "127.0.0.1" => 1000 })
    delays = []
    allow(client).to receive(:sleep) { |delay| delays << delay }
    with_server({}) { |base| 3.times { |index| client.get("#{base}/#{index}") } }

    expect(delays).to match([be_within(100).of(1000), be_within(100).of(2000)])
  end

  it "records connection errors" do
    port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }

    expect(client.get("http://127.0.0.1:#{port}/").error).to match(/refused/i)
    expect(client.failures.values).to eq([1])
  end

  it "gives up on a host that keeps refusing connections" do
    port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
    stub_const("GemXray::HttpClient::RETRY_DELAY", 0)
    attempts = 0
    allow(Net::HTTP).to receive(:start).and_wrap_original { |original, *arguments, **options| (attempts += 1) && original.call(*arguments, **options) }

    errors = Array.new(20) { |index| client.get("http://127.0.0.1:#{port}/#{index}").error }
    expect(errors).to all(match(/refused/i))
    expect(attempts).to eq(10)
    expect(client.failures.values.sum).to eq(20)
  end

  it "does not wait twice for a host that does not accept connections" do
    attempts = 0
    allow(Net::HTTP).to receive(:start) { (attempts += 1) && raise(Net::OpenTimeout, "execution expired") }

    expect(client.get("http://127.0.0.1/").error).to eq("execution expired")
    expect(attempts).to eq(1)
  end

  it "asks a host once whether it accepts connections" do
    allow(described_class).to receive(:answers?).and_call_original
    port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
    expect(client.reachable?(URI("http://127.0.0.1:#{port}/"))).to be(false)
    expect(client.reachable?(URI("file:///gems"))).to be(true)

    with_server("/" => [200, ""]) do |base|
      client = described_class.new
      expect(Array.new(2) { client.reachable?(URI(base)) }).to all(be(true))
      expect(described_class).to have_received(:answers?).twice
    end
  end

  it "takes a problem with the certificate for an answer" do
    allow(described_class).to receive(:answers?).and_call_original
    allow(Net::HTTP).to receive(:start).and_raise(OpenSSL::SSL::SSLError)

    expect(client.reachable?(URI("https://example.test/"))).to be(true)
  end

  it "takes 403 from the index of RubyGems.org for a missing file" do
    stub_const("GemXray::HttpClient::INDEX_HOST", "127.0.0.1")
    with_server("/missing" => [403, ""]) do |base|
      client = described_class.new

      expect(client.get("#{base}/missing")).to be_not_found
      expect(client.failures).to be_empty
    end
  end

  it "keeps binary responses in the disk cache" do
    body = "\xFF\x00\x80".b
    with_server("/binary" => [200, body]) do |base, requests|
      Dir.mktmpdir do |dir|
        bodies = Array.new(2) { described_class.new(cache_dir: dir, cache_ttl: 60).get("#{base}/binary").body.b }

        expect(bodies).to eq([body, body])
        expect(requests.size).to eq(1)
      end
    end
  end

  it "downloads past the cache, and tells when nothing changed" do
    with_server("/a" => [200, "a", "ETag: \"1\""], "/b" => [304, ""]) do |base, requests|
      Dir.mktmpdir do |dir|
        client = described_class.new(cache_dir: dir, cache_ttl: 60)

        expect(client.download("#{base}/a").to_h).to include(code: 200, body: "a", etag: "\"1\"")
        expect(client.download("#{base}/b", etag: "\"1\"").code).to eq(304)
        expect(Array.new(2) { requests.pop.last["if-none-match"] }).to eq([nil, "\"1\""])
        expect(client.failures).to be_empty
        expect(Dir.children(dir)).to be_empty
      end
    end
  end

  it "replaces the response in the cache on request" do
    routes = { "/a" => [200, "old"] }
    Dir.mktmpdir do |dir|
      with_server(routes) do |base, requests|
        client = -> { described_class.new(cache_dir: dir, cache_ttl: 60) }
        client.call.get("#{base}/a")
        routes["/a"] = [200, "new"]

        expect(client.call.get("#{base}/a").body).to eq("old")
        refreshed = client.call
        expect([refreshed.refresh("#{base}/a").body, refreshed.get("#{base}/a").body, client.call.get("#{base}/a").body]).to eq(%w[new new new])
        expect(requests.size).to eq(2)
      end
    end
  end

  it "keeps neither errors nor anything without a cache" do
    with_server("/a" => [403, "no"], "/b" => [200, "b"], "/c" => [404, ""]) do |base|
      Dir.mktmpdir do |dir|
        kept = lambda do |path, cache_ttl|
          described_class.new(cache_dir: dir, cache_ttl: cache_ttl).get("#{base}#{path}")
          Dir.children(dir).size
        end

        expect([kept.call("/a", 60), kept.call("/b", 0), kept.call("/b", 60), kept.call("/c", 60)]).to eq([0, 0, 1, 2])
      end
    end
  end

  it "mentions the token only for the limit of GitHub" do
    limit = "rate limit exceeded"
    allow(client).to receive(:failures).and_return({ ["api.github.com", limit] => 2, ["rubygems.org", limit] => 1, ["api.github.com", "HTTP 500"] => 1 })

    expect(client.failure_messages.map { |message| message.include?("set GITHUB_TOKEN") }).to eq([true, false, false])
  end

  it "serves fresh responses from the disk cache" do
    Dir.mktmpdir do |dir|
      with_server("/a" => [200, "é"]) do |base, requests|
        2.times do
          expect(described_class.new(cache_dir: File.join(dir, "cache/http"), cache_ttl: 60).get("#{base}/a").body.b).to eq("é".b)
        end
        described_class.new(cache_dir: File.join(dir, "cache/http"), cache_ttl: 0).get("#{base}/a")

        expect(requests.size).to eq(2)
      end
    end
  end
end
