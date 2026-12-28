# frozen_string_literal: true

require "rubygems/package"
require "socket"
require "stringio"
require "zlib"

RSpec.describe GemXray::GithubSource do
  let(:revision) { "a" * 40 }

  before { allow(Net::HTTP).to receive(:start).and_call_original }

  def archive(files)
    tar = StringIO.new
    Gem::Package::TarWriter.new(tar) do |writer|
      files.each { |path, content| writer.add_file_simple("repository-abc/#{path}", 0o644, content.bytesize) { |io| io.write(content) } }
    end
    Zlib.gzip(tar.string)
  end

  # Answers every request with the same response and records the requested paths.
  def serve(status, body)
    server = TCPServer.new("127.0.0.1", 0)
    paths = []
    thread = Thread.new do
      loop do
        client = server.accept
        paths << client.gets.split[1]
        nil until client.gets.to_s.strip.empty?
        client.write("HTTP/1.1 #{status}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n")
        client.write(body)
      rescue SystemCallError
        nil
      ensure
        client&.close
      end
    end
    Dir.mktmpdir("github") { |dir| yield described_class.new(cache_dir: File.join(dir, "cache"), base_url: "http://127.0.0.1:#{server.addr[1]}"), paths, dir }
  ensure
    thread&.kill
    server&.close
  end

  it "accepts another name of the only gemspec and keeps the license" do
    files = { "some_gem.gemspec" => "", "MIT-LICENSE.txt" => "text", "lib/some/gem.rb" => "" }
    serve("200 OK", archive(files)) do |source, _paths, _dir|
      package = source.package("some-gem", "example/some-gem", revision)

      expect(File.basename(package.gemspec_path)).to eq("some_gem.gemspec")
      expect(Dir.children(package.full_gem_path)).to contain_exactly("some_gem.gemspec", "MIT-LICENSE.txt", "lib")
    end
  end

  it "reads an archive that arrives in many parts" do
    content = Random.new(1).bytes(300_000)
    serve("200 OK", archive("one.gemspec" => "", "lib/one.rb" => content)) do |source, _paths, _dir|
      package = source.package("one", "example/one", revision)

      expect(File.binread(File.join(package.full_gem_path, "lib/one.rb"))).to eq(content)
    end
  end

  it "finds each gem of a repository in a single download and does not run its gemspec" do
    files = {
      "one.gemspec" => "raise 'evaluated'", "lib/one.rb" => "module One\nend\n", "exe/one-cli" => "", "bin/console" => "", "README.md" => "",
      "parts/two/two.gemspec" => "", "parts/two/lib/two/core.rb" => "module Two\nend\n", "../../escaped/lib/evil.rb" => "",
      "lib/..\\..\\..\\evil.rb" => ""
    }
    serve("200 OK", archive(files)) do |source, paths, dir|
      one, two, missing = %w[one two three].map { |name| source.package(name, "example/repository", revision) }

      expect(File.read(File.join(one.full_gem_path, "lib/one.rb"))).to include("module One")
      expect(one.executables).to eq(["one-cli"])
      expect(File).to exist(File.join(two.full_gem_path, "lib/two/core.rb"))
      expect(missing).to be_nil
      expect(paths).to eq(["/example/repository/tar.gz/#{revision}"])
      expect(Dir.glob("**/{*evil.rb,README.md}", File::FNM_DOTMATCH, base: dir)).to eq([])
    end
  end

  it "gives up on an archive that is too large and does not try it again" do
    stub_const("#{described_class}::MAX_SIZE", 10)
    serve("200 OK", archive("one.gemspec" => "", "lib/one.rb" => "")) do |source, paths|
      expect(Array.new(2) { source.package("one", "example/repository", revision) }).to eq([nil, nil])
      expect(paths.length).to eq(1)
    end
  end

  it "has no answer for a private repository or an unusual revision" do
    serve("404 Not Found", "") do |source, paths|
      expect(source.package("one", "example/private", revision)).to be_nil
      expect(source.package("one", "example/private", "../main")).to be_nil
      expect(paths.length).to eq(1)
    end
  end
end
