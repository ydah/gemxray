require "test_helper"

class UserTest < ActiveSupport::TestCase
  a.expects(:b).returns(1)
  should('work') { assert true }
  User.stub_any_instance(:a, 1) { }
  User.stub_const(:A, 1) { }
  mock(a).b { 1 }
  describe('a') { it('b') { } }
  before(:all) { }
  assert_dom_equal 'a', 'b'
  assert_json('{}') { has :a }
  stubs { a.b }.with { 1 }
  around { |t| t.call }
  let!(:a) { 1 }
  focus
end
