require "rails_helper"

describe User do
  its(:name) { is_expected.to eq 'a' }
  it { expect(a).to have(3).items }
  it { expect(a).to include_json(id: 1) }
  it { expect(a).to match_json_schema('user') }
  it { expect(a).to match_json_schema(:x) }
  it { expect(a).to be_json_eql('1') }
  it { is_expected.to permit_action(:show) }
  it { expect { a }.to make_database_queries(count: 1) }
  it { expect { a }.to perform_constant_number_of_queries }
  it { expect { a }.to perform_under(6).ms }
  it { expect(A).to have_enqueued_sidekiq_job(1) }
  it { is_expected.to validate_presence_of(:name) }
  it { expect(assigns(:a)).to eq 1 }
  it { expect(mail).to deliver_to('a@example.com') }
  it { open_email('a@example.com') }
  let_it_be(:user) { 1 }
  where(:a, :b) { [[1, 2]] }; with_them { it { a } }
  it { expect { a }.to send_message(b, :c) }
  it { expect(a).to have_tag('p') }
  with_model(:Post) { table { } }
  destination File.expand_path('tmp')
  resource('Orders') { get('/orders') { example_request('x') } }
  path('/a') { get('x') { produces 'application/json' } }
  it { expect(a).to be_equivalent_to('<a/>') }
  it('a', retry: 3) { }
  before { stub_request(:get, 'https://example.com') }
  it { expect(page).to be_axe_clean }
  it { get '/'; expect(last_response).to be_ok }
  it { expect { a }.to broadcast(:x) }
  it { @home.load }
  it { expect { a }.to be_authorized_to(:x) }
  it('a', versioning: true) { }
  it { expect(a).to transition_from(:a).to(:b).on_event(:c) }
  it { is_expected.to validate_store_model }
  it { is_expected.to have_a_field(:id).of_type('ID!') }
  it { is_expected.to accept_values_for(:a, 1) }
  it { mock_model(User) }
  describe('GET /users') { it { is_expected.to eq 200 } }
  let(:a) { Fabricate(:user) }
  let(:a) { User.make! }
  it { wait_for(a).to eq 1 }
  it { is_expected.to be_a_uuid }
  it { is_expected.to have_states(:a) }
  it { is_expected.to monetize(:price) }
  it { assert_response_schema_confirm(200) }
end
