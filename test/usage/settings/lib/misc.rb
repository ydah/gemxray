module Misc
  MultiJson.use :oj
  MultiJson.engine = :yajl
  MultiXml.parser = :ox
  DB.extension :activerecord_connection
  DB = Sequel.connect('a')
  HTTPI.adapter = :typhoeus
  HTTPI.adapter = :curb
  Savon.client(adapter: :excon)
  Roo::Spreadsheet.open('a.xls')
end
