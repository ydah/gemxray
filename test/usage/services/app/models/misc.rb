class Misc
  extend Dry::Initializer
  include Dry::Monads[:result]
  param :a
  def a = Creek::Book.new("a.xlsx")
  def b = Spreadsheet.open("a.xls")
  def c = CSVSafe.generate { |csv| csv << [1] }
  def d = SmarterCSV.process("a.csv")
  def e = Informers.pipeline("embedding")
  def f = Pgvector.encode([1])
  def g = Carmen::Country.coded("US")
  def h = Prawn::Document.new { table([["a"]]) }
  def i = ap(self)
  def j = StackProf.run(mode: :cpu) { 1 }
  def k = MemoryProfiler.report { 1 }
end
class Contract < Dry::Validation::Contract
  params { required(:a).filled }
end
class PlaceOrder
  include Interactor
end
class Compute < ActiveInteraction::Base
  integer :x
end
class Calc
  extend LightService::Organizer
end
class Create < Trailblazer::Operation
  step :model
end
class CommentNotifier < Noticed::Event
end
