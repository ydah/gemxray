class Api
  def a = Http.new { |f|
  f.request :retry, max: 2
  f.request :multipart
  f.response :follow_redirects
  f.use :cookie_jar
  f.request :gzip
  f.use :http_cache, store: 1
  f.adapter :typhoeus
  f.adapter :excon
  f.adapter :httpclient
  f.adapter :patron
  f.adapter :net_http_persistent
  f.adapter :em_http
  f.adapter :rack
  f.response :mashify
  f.response :parse_dates
  f.request :digest, 'a', 'b'
  f.response :encoding
  f.response :detailed_logger
  }
end
