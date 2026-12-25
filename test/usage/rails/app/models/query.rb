class Query
  def a = Item.ransack(params[:q]).result
  def b = Item.bulk_insert(values: [])
  def c = Item.import(rows)
  def d = Item.group_by_day(:created_at).count
  def e = Item.top(:kind)
  def f = 3.business_days.from_now
  def g = Item.paginate(page: 1)
  def h = ChronicDuration.parse('4 min')
  def i = Item.pluck_to_hash(:id)
  def j = Item.order_as_specified(id: [1])
  def k = Item.where(a: 1).union(Item.where(b: 1))
  def l = Item.with_advisory_lock('x') { 1 }
  def m = 42.to_words
  def n = 'a b'.to_url
  def o = 'a'.to_slug.normalize.to_s
  def p1 = ap(self)
  def q = tp(Item.all)
end
