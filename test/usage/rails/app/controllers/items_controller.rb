class ItemsController < ApplicationController
  include Pagy::Backend
  load_and_authorize_resource
  invisible_captcha only: [:create]
  def x = verify_recaptcha
  has_scope :by_kind
  inherit_resources
  expose :item
  def y = (gon.a = 1)
  def z = http_accept_language.compatible_language_from(%w[en])
  def m = set_meta_tags(title: 'a')
  add_breadcrumb 'Home', '/'
  def t = ahoy.track('x')
  def u = field_test(:color)
  def s = render(pdf: 'file')
  respond_to :json
  def d = authorize(@item)
  def b = browser.chrome?
  include Wicked::Wizard
  def e = render(xlsx: 'a')
  def f = DeviceDetector.new(ua)
  def g = ab_test('x', 'a', 'b')
  def h = zip_kit_stream { |z| z }
  def i = use_secure_headers_override(:x)
end
