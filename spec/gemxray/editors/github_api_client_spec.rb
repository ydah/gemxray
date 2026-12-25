# frozen_string_literal: true

require "socket"

RSpec.describe GemXray::Editors::GithubApiClient do
  # Answers each request with the next response and records what was sent.
  def with_api(*responses)
    server = TCPServer.new("127.0.0.1", 0)
    requests = []
    thread = Thread.new do
      responses.each do |status, body|
        socket = server.accept
        head = socket.gets("\r\n\r\n")
        requests << [head[/\APOST (\S+)/, 1], head[/^authorization: (.*)\r/i, 1], JSON.parse(socket.read(head[/^content-length: (\d+)/i, 1].to_i))]
        socket.write("HTTP/1.1 #{status}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
        socket.close
      end
      server.close
    end
    stub_const("#{described_class}::API_BASE", URI("http://127.0.0.1:#{server.addr[1]}"))
    yield requests
  ensure
    thread&.kill
    server.close unless server.closed?
  end

  before { allow(Net::HTTP).to receive(:start).and_call_original }

  let(:client) { described_class.new(token: "secret", repository: "owner/repo") }
  let(:created) { ["201 Created", JSON.generate(number: 7, html_url: "https://example.test/pr/7")] }

  def create(labels: ["cleanup"], reviewers: ["someone"])
    client.create_pull_request(base: "main", head: "branch", title: "Title", body: "Body", labels: labels, reviewers: reviewers)
  end

  it "creates the pull request with labels and reviewers" do
    with_api(created, ["200 OK", "[]"], ["201 Created", "{}"]) do |requests|
      expect(create).to eq("https://example.test/pr/7")
      expect(requests).to eq(
        [["/repos/owner/repo/pulls", "Bearer secret", { "title" => "Title", "head" => "branch", "base" => "main", "body" => "Body" }],
         ["/repos/owner/repo/issues/7/labels", "Bearer secret", { "labels" => ["cleanup"] }],
         ["/repos/owner/repo/pulls/7/requested_reviewers", "Bearer secret", { "reviewers" => ["someone"] }]]
      )
      expect(client.warnings).to be_empty
    end
  end

  it "only warns when the pull request exists but cannot get its reviewers" do
    with_api(created, ["422 Unprocessable Entity", "not a collaborator"]) do
      expect(create(labels: [])).to eq("https://example.test/pr/7")
      expect(client.warnings).to contain_exactly(/no reviewers: .*422 not a collaborator/)
    end
  end

  it "reports a refused or unreachable API as an error" do
    with_api(["403 Forbidden", "no access"]) { expect { create }.to raise_error(GemXray::Error, /403 no access/) }

    stub_const("#{described_class}::API_BASE", URI("http://127.0.0.1:1"))
    expect { create }.to raise_error(GemXray::Error, /GitHub API request failed/)
  end
end
