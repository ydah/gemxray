class Item < ApplicationRecord
  has_ancestry
  extend FriendlyId
  acts_as_paranoid
  monetize :price_cents
  rolify
  authenticates_with_sorcery!
  include Clearance::User
  acts_as_authentic
  include Discard::Model
  has_closure_tree
  acts_as_list scope: :list
  counter_culture :category
  blind_index :email
  has_encrypted :email
  attr_encrypted :ssn, key: ENV['K']
  validates :phone, phone: true
  validates_date :born_on
  validates :site, url: true
  validates :mail, email: true
  validates :on, date: { after: :today }
  positioned on: :list
  audited
  extend Mobility
  has_neighbors :embedding
  validates :file, attached: true, content_type: :png
  include AASM
  mount_uploader :avatar, AvatarUploader
  has_one_attached(:pic) { |a| a.variant :t, resize_to_limit: [1, 1] }
  has_secure_password
  acts_as_taggable_on :tags
  has_paper_trail
  geocoded_by :address
  searchkick
  devise :database_authenticatable
  measured_length :height
  include ImageUploader::Attachment(:image)
  belongs_to_active_hash :kind
  attribute :config, Settings.to_type
  extend Enumerize
  enumerize :sex, in: %i[a b]
  store_attribute :s, :a, :integer
  paginates_per 5
  include PgSearch::Model
  state_machine :state, initial: :a do
  end
  amoeba { enable }
  nilify_blanks
  auto_strip_attributes :name
  strip_attributes
  acts_as_tenant :account
  acts_as_votable
  include PublicActivity::Model
  groupify :group
  include Hashid::Rails
  obfuscate_id spin: 1
  field :app_name, default: 'x'
  ranks :row_order
  devise :two_factor_authenticatable
end
