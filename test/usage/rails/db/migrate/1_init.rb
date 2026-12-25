class Init < ActiveRecord::Migration[8.0]
  def a = safety_assured { 1 }
  def b = create_view(:x)
  def c = create_function(:x)
end
