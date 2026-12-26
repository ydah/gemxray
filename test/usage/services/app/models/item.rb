class Item < ApplicationRecord
  include AlgoliaSearch
  include MeiliSearch::Rails
  include Elasticsearch::Model
  include Statesman::Adapters::ActiveRecordQueries
  include AttrJson::Record
  has_neighbors :embedding
  has_neighbor :embedding
  translates :title
  jsonb_accessor :data, title: :string
  acts_as_commentable
  acts_as_commontable
  has_merit
  pay_customer
  kredis_list :names
  validates :email, 'valid_email_2/email': true
  validates_db_uniqueness_of :name
  state_machine :state, initial: :a do
    event(:go) { transition a: :b }
  end
  trigger.after(:insert) { "SELECT 1" }
end
